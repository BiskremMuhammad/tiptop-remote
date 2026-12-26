//! The address that Apple or Google confirmed, so that both lead one person to the same account.
//!
//! Only a fingerprint of it is ever kept. Neither the address nor the key may get into a log or an error.
use hmac::{Hmac, KeyInit, Mac};
use serde::Deserialize;
use serde_json::Value;
use sha2::Sha256;
use tiptop_account::Hash;

/// What an ID token says about the address. Any value is taken, because an odd one must not make the sign-in fail.
#[derive(Deserialize)]
pub struct Claims {
    #[serde(default)]
    email: Value,
    #[serde(default)]
    email_verified: Value,
    #[serde(default)]
    is_private_email: Value,
}

impl Claims {
    /// The one way to write this mailbox, if it is confirmed and can never belong to somebody else later.
    /// Google promises that only for addresses at gmail.com.
    pub fn address(&self, provider: &str) -> Option<String> {
        let is = |value: &Value, wanted: bool| match value {
            Value::Bool(value) => *value == wanted,
            // Apple sends some of these as text.
            Value::String(value) => provider == "apple" && *value == wanted.to_string(),
            _ => false,
        };
        let is_private = !self.is_private_email.is_null() && !is(&self.is_private_email, false);
        if !is(&self.email_verified, true) || is_private {
            return None;
        }
        let address = self.email.as_str()?;
        if !address.bytes().all(|byte| byte.is_ascii_graphic()) {
            return None;
        }
        let address = address.to_ascii_lowercase();
        // For Google, all forms with dots are the same mailbox.
        let name = address.strip_suffix("@gmail.com")?.replace('.', "");
        let is_name = !name.is_empty() && !name.contains('@');
        is_name.then(|| format!("{name}@gmail.com"))
    }
}

/// Without it nobody can find out from a stolen database which addresses are in it.
#[derive(Clone)]
pub struct AddressKey(pub [u8; 32]);

impl AddressKey {
    pub fn fingerprint(&self, address: &str) -> Hash {
        self.seal(&["tiptop address v1|", address])
    }

    /// Kept in the database, to notice when the server has another key than before.
    pub fn check_value(&self) -> Hash {
        self.seal(&["tiptop address key v1"])
    }

    fn seal(&self, parts: &[&str]) -> Hash {
        let mut mac = Hmac::<Sha256>::new_from_slice(&self.0).expect("any length of key works");
        parts.iter().for_each(|part| mac.update(part.as_bytes()));
        mac.finalize().into_bytes().into()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    // Names this short can't exist at Gmail, so these are nobody's addresses.

    fn address(provider: &str, claims: Value) -> Option<String> {
        let claims: Claims = serde_json::from_value(claims).unwrap();
        claims.address(provider)
    }

    #[test]
    fn only_a_confirmed_address_counts() {
        let with = |provider, verified: Value| {
            address(
                provider,
                json!({ "email": "sam@gmail.com", "email_verified": verified }),
            )
        };
        let sam = Some("sam@gmail.com".to_owned());
        for provider in ["apple", "google"] {
            assert_eq!(with(provider, json!(true)), sam);
            for no in [
                json!(false),
                json!("false"),
                json!("True"),
                json!(1),
                json!(null),
                json!(["true"]),
                json!({ "true": true }),
            ] {
                assert_eq!(with(provider, no.clone()), None, "{provider}: {no}");
            }
            assert_eq!(address(provider, json!({ "email": "sam@gmail.com" })), None);
            assert_eq!(address(provider, json!({ "email_verified": true })), None);
            assert_eq!(address(provider, json!({})), None);
        }
        assert_eq!(with("apple", json!("true")), sam);
        assert_eq!(with("google", json!("true")), None);
    }

    #[test]
    fn apples_private_addresses_dont_count() {
        let with = |email: &str, private: Value| {
            address(
                "apple",
                json!({ "email": email, "email_verified": "true", "is_private_email": private }),
            )
        };
        for no in [json!(false), json!("false"), json!(null)] {
            assert!(with("sam@gmail.com", no).is_some());
        }
        for yes in [json!(true), json!("true"), json!(1), json!("")] {
            assert_eq!(with("sam@gmail.com", yes), None);
        }
        for email in ["a1@privaterelay.appleid.com", "a1@private.icloud.com"] {
            assert_eq!(with(email, json!(false)), None);
        }
    }

    #[test]
    fn only_gmail_counts_and_one_mailbox_has_one_form() {
        let with = |email: Value| {
            let claims = json!({ "email": email, "email_verified": true, "hd": "example.com" });
            let [google, apple] =
                ["google", "apple"].map(|provider| address(provider, claims.clone()));
            assert_eq!(google, apple);
            google
        };
        for (email, same) in [
            ("sam@gmail.com", "sam@gmail.com"),
            ("Sam@GMail.com", "sam@gmail.com"),
            ("S.a..m@gmail.com", "sam@gmail.com"),
            ("sam+tiptop@gmail.com", "sam+tiptop@gmail.com"),
        ] {
            assert_eq!(with(json!(email)).as_deref(), Some(same));
        }
        for email in [
            "sam@example.com",
            "sam@googlemail.com",
            "sam@gmail.com.example.com",
            "sam@mail.gmail.com",
            "sam@notgmail.com",
            "sam@example.com@gmail.com",
            "sam@@gmail.com",
            "sam@gmail.com@gmail.com",
            "@gmail.com",
            "...@gmail.com",
            "gmail.com",
            "",
            " sam@gmail.com",
            "sam@gmail.com ",
            "sam doe@gmail.com",
            "sam\n@gmail.com",
            "sam\0@gmail.com",
            // An a and a dot that only look like ours, and a k that becomes a plain one in lower case.
            "s\u{430}m@gmail.com",
            "sam@gmail\u{ff0e}com",
            "\u{212a}im@gmail.com",
        ] {
            assert_eq!(with(json!(email)), None, "{email:?}");
        }
        for email in [json!(null), json!(7), json!(["sam@gmail.com"])] {
            assert_eq!(with(email), None);
        }
    }

    #[test]
    fn a_fingerprint_needs_the_key() {
        let (one, other) = (AddressKey([1; 32]), AddressKey([2; 32]));
        let sam = one.fingerprint("sam@gmail.com");
        assert_eq!(sam, one.fingerprint("sam@gmail.com"));
        assert_ne!(sam, one.fingerprint("kim@gmail.com"));
        assert_ne!(sam, other.fingerprint("sam@gmail.com"));
        assert_ne!(one.check_value(), other.check_value());
    }
}
