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

    /// ECDSA over SHA-256 of `message`, raw `r|s`, 64 bytes. See `signature_from_der`.
    /// `Cancelled` when the person dismissed the prompt.
    async fn sign(&self, message: Vec<u8>, reason: SignReason) -> Result<Vec<u8>, PlatformError>;
}

/// What each signature means. Distinct labels stop a signature made for one purpose passing as another.
pub mod proof {
    use crate::channel::Channel;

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
