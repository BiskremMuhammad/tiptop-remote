use crate::{Key, Signature};
use hkdf::Hkdf;
use p256::ecdsa::{self, SigningKey, signature::Signer};
use sha2::Sha256;
use std::fmt;
use zeroize::Zeroizing;

const ALPHABET: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";
const LENGTH: usize = 25;

/// For when every device is lost. Show it once; never store or send it.
#[derive(Clone, PartialEq, Eq)]
pub struct RecoveryCode(Zeroizing<String>);

impl RecoveryCode {
    /// `random` must come from the system's secure random numbers.
    pub fn new(random: &[u8; LENGTH]) -> Self {
        // 256 is a multiple of 32, so every character is equally likely.
        RecoveryCode(Zeroizing::new(
            random
                .iter()
                .map(|byte| ALPHABET[usize::from(byte % 32)] as char)
                .collect(),
        ))
    }

    /// Reads a typed code, ignoring case, spaces, dashes and look-alike letters.
    pub fn read(typed: &str) -> Option<Self> {
        let mut code = Zeroizing::new(String::with_capacity(LENGTH));
        for c in typed.chars().filter(|c| !c.is_whitespace() && *c != '-') {
            let c = match c.to_ascii_uppercase() {
                'O' => '0',
                'I' | 'L' => '1',
                c => c,
            };
            if code.len() == LENGTH || !ALPHABET.iter().any(|allowed| char::from(*allowed) == c) {
                return None;
            }
            code.push(c);
        }
        (code.len() == LENGTH).then_some(RecoveryCode(code))
    }

    /// Five groups of five.
    pub fn groups(&self) -> Vec<&str> {
        (0..LENGTH)
            .step_by(5)
            .map(|start| &self.0[start..start + 5])
            .collect()
    }

    pub fn key(&self) -> RecoveryKey {
        let hkdf = Hkdf::<Sha256>::new(None, self.0.as_bytes());
        for counter in 0..=u8::MAX {
            let mut bytes = Zeroizing::new([0; 32]);
            hkdf.expand_multi_info(&[b"tiptop recovery key v1", &[counter]], bytes.as_mut())
                .expect("32 bytes is a valid length");
            if let Ok(key) = SigningKey::from_slice(bytes.as_ref()) {
                return RecoveryKey(key);
            }
        }
        unreachable!("each try fails once in four billion")
    }
}

impl fmt::Debug for RecoveryCode {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str("RecoveryCode(hidden)")
    }
}

/// The one key that lives in memory. Make it from the code, use it once, drop it.
pub struct RecoveryKey(SigningKey);

impl RecoveryKey {
    pub fn public(&self) -> Key {
        let point = self.0.verifying_key().to_sec1_point(false);
        point
            .as_bytes()
            .try_into()
            .expect("an uncompressed point is 65 bytes")
    }

    pub fn sign(&self, message: &[u8]) -> Signature {
        let signature: ecdsa::Signature = self.0.sign(message);
        signature.to_bytes().into()
    }
}
