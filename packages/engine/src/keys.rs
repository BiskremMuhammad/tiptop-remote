use p256::{
    ecdsa::{Signature, VerifyingKey, signature::Verifier},
    pkcs8::DecodePublicKey,
};

use crate::error::PlatformError;

/// Shown in the system's prompt.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum SignReason {
    /// "Open Studio Mac"
    Open { device: String },
    /// "Pair with Studio Mac"
    Pair { device: String },
    /// "Start your account with this device"
    StartAccount,
    /// "Add Pixel to your account"
    AddDevice { device: String },
    /// "Remove Pixel from your account"
    RemoveDevice { device: String },
    /// "Make a new recovery code"
    NewRecoveryCode,
    /// "Add this device to your account"
    Join,
    /// "Make this your only device"
    Recover,
    /// "Delete your account"
    DeleteAccount,
    /// "Take Google off your account"
    TakeOffSignIn { provider: String },
    /// "Set your PIN"
    SetPin,
    /// "Change your PIN"
    ChangePin,
    /// Only asked of a device key. Nobody is shown anything.
    Unattended,
}

/// A P-256 key that lives in the platform's hardware. Signing happens there, and may ask the person first.
///
/// A **viewer key** must ask for the biometric, or the device's passcode, for every signature. No caching.
/// A **device key** signs unattended.
///
/// When Rust gives up waiting, it cancels `sign`; take the prompt off the screen then.
#[cfg_attr(feature = "uniffi", uniffi::export(foreign))]
#[async_trait::async_trait]
pub trait SigningKey: Send + Sync {
    /// X9.63 uncompressed, 65 bytes. See `public_key_from_spki`.
    fn public_key(&self) -> Result<Vec<u8>, PlatformError>;

    /// The same, but only if there is a key already. Never makes one and never asks anybody.
    fn existing_public_key(&self) -> Result<Option<Vec<u8>>, PlatformError>;

    /// ECDSA over SHA-256 of `message`, raw `r|s`, 64 bytes. See `signature_from_der`.
    /// `Cancelled` when the person dismissed the prompt.
    async fn sign(&self, message: Vec<u8>, reason: SignReason) -> Result<Vec<u8>, PlatformError>;
}

/// What each signature means. Distinct labels stop a signature made for one purpose passing as another.
pub mod proof {
    use crate::{channel::Channel, pin::PinRecord};

    pub fn host(channel: &Channel) -> Vec<u8> {
        message(b"tiptop host v1", channel, &[])
    }
    pub fn unlock(channel: &Channel, host: &[u8]) -> Vec<u8> {
        message(b"tiptop unlock v1", channel, host)
    }
    pub fn pair(channel: &Channel, host: &[u8]) -> Vec<u8> {
        message(b"tiptop pair v1", channel, host)
    }
    pub fn pin_request(channel: &Channel, host: &[u8]) -> Vec<u8> {
        message(b"tiptop pin request v1", channel, host)
    }
    pub fn pin(channel: &Channel, host: &[u8]) -> Vec<u8> {
        message(b"tiptop pin v1", channel, host)
    }
    /// For a visit, by the device key. Useless for anything else.
    pub fn wallpaper(channel: &Channel, host: &[u8]) -> Vec<u8> {
        message(b"tiptop wallpaper v1", channel, host)
    }

    /// The biometric's yes to one new PIN, by the viewer key.
    pub fn pin_change(signer: &[u8], change_key: &[u8], started: f64) -> Vec<u8> {
        let started = started.to_be_bytes();
        [b"tiptop pin change v1", signer, change_key, &started].concat()
    }
    /// The new PIN's record, by the key for that change. Every part has a fixed length: see [`PinRecord::is_genuine`].
    pub fn pin_record(record: &PinRecord) -> Vec<u8> {
        let go_ahead = &record.go_ahead;
        [
            b"tiptop pin record v1".as_slice(),
            &go_ahead.signer,
            &go_ahead.change_key,
            &go_ahead.started.to_be_bytes(),
            &record.salt,
            &record.rounds.to_be_bytes(),
            &record.public_key,
            &record.changed.to_be_bytes(),
        ]
        .concat()
    }

    fn message(label: &[u8], channel: &Channel, host: &[u8]) -> Vec<u8> {
        [label, channel.transcript(), host].concat()
    }
}

pub fn is_valid(signature: &[u8], message: &[u8], public_key: &[u8]) -> bool {
    // Only the uncompressed form is in the protocol. The library would take others too.
    if public_key.len() != 65 {
        return false;
    }
    let (Ok(key), Ok(signature)) = (
        VerifyingKey::from_sec1_bytes(public_key),
        Signature::from_slice(signature),
    ) else {
        return false;
    };
    key.verify(message, &signature).is_ok()
}

/// Android Keystore and OpenSSL sign in DER; the protocol wants raw `r|s`. `None` if it isn't a P-256 signature.
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn signature_from_der(der: Vec<u8>) -> Option<Vec<u8>> {
    Signature::from_der(&der)
        .ok()
        .map(|signature| signature.to_bytes().to_vec())
}

/// Java's `PublicKey.getEncoded()` is an X.509 SubjectPublicKeyInfo; the protocol wants X9.63. `None` if it isn't a P-256 key.
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn public_key_from_spki(der: Vec<u8>) -> Option<Vec<u8>> {
    VerifyingKey::from_public_key_der(&der)
        .ok()
        .map(|key| key.to_sec1_point(false).as_bytes().to_vec())
}

#[cfg(test)]
mod tests {
    use super::*;
    use p256::{
        ecdsa::{SigningKey, signature::Signer},
        pkcs8::EncodePublicKey,
    };

    fn signed() -> (SigningKey, Signature) {
        let key = SigningKey::from_slice(&[7; 32]).unwrap();
        let signature = key.sign(b"open");
        (key, signature)
    }

    #[test]
    fn what_java_and_openssl_write_becomes_what_the_protocol_wants() {
        let (key, signature) = signed();
        let public = public_key_from_spki(
            key.verifying_key()
                .to_public_key_der()
                .unwrap()
                .as_bytes()
                .to_vec(),
        )
        .unwrap();
        let raw = signature_from_der(signature.to_der().as_bytes().to_vec()).unwrap();
        assert_eq!((public.len(), public[0], raw.len()), (65, 4, 64));
        assert!(is_valid(&raw, b"open", &public) && !is_valid(&raw, b"other", &public));
        assert!(signature_from_der(raw).is_none() && public_key_from_spki(public).is_none());
    }

    /// Hardware doesn't care which of the two equivalent signatures it makes, and Apple's code takes both.
    #[test]
    fn both_forms_of_a_signature_are_valid() {
        let (key, signature) = signed();
        let twin = Signature::from_scalars(signature.r(), -signature.s()).unwrap();
        let public = key.verifying_key().to_sec1_point(false);
        assert_ne!(signature, twin);
        for signature in [signature, twin] {
            assert!(is_valid(&signature.to_bytes(), b"open", public.as_bytes()));
        }
    }

    #[test]
    fn only_uncompressed_keys_are_in_the_protocol() {
        let (key, signature) = signed();
        assert!(!is_valid(
            &signature.to_bytes(),
            b"open",
            key.verifying_key().to_sec1_point(true).as_bytes()
        ));
        assert!(
            !is_valid(&signature.to_bytes(), b"open", &[4; 65])
                && !is_valid(&[0; 64], b"open", &[])
        );
    }
}
