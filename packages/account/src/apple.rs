//! Signing in with Apple in a browser, as the app sees it. "Signing in with Apple in a browser" in `ACCOUNT.md` describes the way.
use crate::sha256;
use std::fmt::Write;

/// How the browser finds the way back to this app.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AppleWay {
    Android,
    /// The app listens on this port of `127.0.0.1`.
    Windows(u16),
    Linux(u16),
}

/// One sign-in on Apple's page.
pub struct AppleSignIn {
    /// Comes back through the browser, and shows that the answer belongs to this sign-in and not to one that somebody else started.
    random: [u8; 32],
    /// Never goes through the browser. Without it nobody gets anything for the pickup code.
    secret: [u8; 32],
}

/// It isn't the answer to this sign-in.
#[derive(Debug, PartialEq, Eq, thiserror::Error)]
#[error("not the answer to this sign-in")]
pub struct NotOurs;

impl AppleSignIn {
    /// Both must be fresh and random.
    pub fn new(random: [u8; 32], secret: [u8; 32]) -> Self {
        AppleSignIn { random, secret }
    }

    pub fn secret(&self) -> &[u8; 32] {
        &self.secret
    }

    /// What `state` says in every answer to this sign-in.
    pub fn state(&self) -> String {
        hex(&self.random)
    }

    /// Apple's page. `server` is such as `https://api.example.com`, and `nonce` the base64 text the ID token must contain.
    pub fn page(&self, way: AppleWay, services_id: &str, server: &str, nonce: &str) -> String {
        let app = match way {
            AppleWay::Android => "android".into(),
            AppleWay::Windows(port) => format!("windows.{port}"),
            AppleWay::Linux(port) => format!("linux.{port}"),
        };
        let state = format!("{app}.{}.{}", self.state(), hex(&sha256(&[&self.secret])));
        let back = format!("{server}/v1/apple/return");
        let mut page = "https://appleid.apple.com/auth/authorize?response_type=code%20id_token&response_mode=form_post&scope=name%20email".to_owned();
        for (name, value) in [
            ("client_id", services_id),
            ("redirect_uri", &back),
            ("nonce", nonce),
            ("state", &state),
        ] {
            page += &format!("&{name}={}", escaped(value));
        }
        page
    }

    /// The pickup code in the address that led back to the app. `None` when the person said no.
    pub fn code(&self, address: &str) -> Result<Option<String>, NotOurs> {
        pickup_code(address, &self.state())
    }
}

/// The same for an app that only knows the `state`. Whatever isn't ours it ignores, and goes on waiting: anyone can send such an address.
pub fn pickup_code(address: &str, ours: &str) -> Result<Option<String>, NotOurs> {
    let (_, query) = address.split_once('?').ok_or(NotOurs)?;
    let (mut code, mut state) = (None, None);
    for pair in query.split('&') {
        let (name, value) = pair.split_once('=').ok_or(NotOurs)?;
        let place = match name {
            "code" => &mut code,
            "state" => &mut state,
            _ => continue,
        };
        if place.replace(value).is_some() {
            return Err(NotOurs);
        }
    }
    if state != Some(ours) {
        return Err(NotOurs);
    }
    let is_code = |code: &str| {
        code.len() == 64 && (code.bytes()).all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
    };
    match code {
        Some(code) if !is_code(code) => Err(NotOurs),
        code => Ok(code.map(Into::into)),
    }
}

fn hex(bytes: &[u8; 32]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

/// Strictly: a + in the nonce would arrive as a space, and the sign-in would fail now and then.
fn escaped(text: &str) -> String {
    let mut escaped = String::new();
    for byte in text.bytes() {
        if byte.is_ascii_alphanumeric() || b"-._~".contains(&byte) {
            escaped.push(byte.into());
        } else {
            let _ = write!(escaped, "%{byte:02X}");
        }
    }
    escaped
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn everything_arrives_as_it_was_and_the_secret_stays_here() {
        let ours = AppleSignIn::new([0xAB; 32], [7; 32]);
        let page = ours.page(
            AppleWay::Windows(49152),
            "com.example.web",
            "https://api.example.com",
            "+/+=",
        );
        assert!(page.starts_with("https://appleid.apple.com/auth/authorize?response_type=code%20id_token&response_mode=form_post&scope=name%20email&client_id=com.example.web&"));
        assert!(page.contains(
            "&redirect_uri=https%3A%2F%2Fapi.example.com%2Fv1%2Fapple%2Freturn&nonce=%2B%2F%2B%3D&"
        ));
        let state = format!(
            "windows.49152.{}.{}",
            "ab".repeat(32),
            hex(&sha256(&[&[7; 32]]))
        );
        assert!(page.ends_with(&format!("&state={state}")));
        assert!(!page.contains(&hex(&[7; 32])));
        let page = |way| ours.page(way, "c", "s", "n");
        assert!(page(AppleWay::Linux(1024)).contains("&state=linux.1024.abab"));
        assert!(page(AppleWay::Android).contains("&state=android.abab"));
    }

    #[test]
    fn only_the_answer_to_this_sign_in_counts() {
        let ours = AppleSignIn::new([0xAB; 32], [7; 32]);
        let (state, code) = ("ab".repeat(32), "0f".repeat(32));
        let read = |address: String| ours.code(&address);
        for before in [
            "/",
            "http://127.0.0.1:1024/",
            "https://api.example.com/v1/apple/app",
        ] {
            assert_eq!(
                read(format!("{before}?code={code}&state={state}")),
                Ok(Some(code.clone()))
            );
            assert_eq!(read(format!("{before}?state={state}")), Ok(None), "a no");
        }
        for wrong in [
            String::new(),
            format!("code={code}&state={state}"),
            format!("/?code={code}"),
            format!("/?code={code}&state={}", "cd".repeat(32)),
            format!("/?code={code}&state={state}&state={state}"),
            format!("/?code={code}&code={code}&state={state}"),
            format!("/?code=&state={state}"),
            format!("/?code={}&state={state}", &code[2..]),
            format!("/?code={}&state={state}", code.to_uppercase()),
        ] {
            assert_eq!(read(wrong.clone()), Err(NotOurs), "{wrong}");
        }
    }
}
