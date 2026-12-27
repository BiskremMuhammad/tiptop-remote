//! The signed device list from `packages/protocol/ACCOUNT.md`. No network, no storage: just the rules.
//!
//! Nothing here signs with a device's keys, because those live in its hardware. Functions return the bytes
//! to sign, and the caller brings back the signature:
//!
//! ```ignore
//! let body = log.write(&Change::Add { record }, now);
//! let entry = Entry { signature: hardware.sign(&entry_message(&body))?, signer: viewer_key, body };
//! log.append(entry.clone())?; // checks it, as every other device and the server will
//! ```

mod apple;
mod bytes;
mod flat;
mod join;
mod log;
mod name;
mod record;
mod recovery;
mod signin;

pub use apple::{AppleSignIn, AppleWay, NotOurs, pickup_code};
pub use bytes::{Id, NotAnId, base64_bytes};
pub use join::{join_code, join_commit};
pub use log::{
    AccountLog, Change, Device, Entry, MAX_BODY, MAX_DEVICES, Refusal, entry_message, write_recover,
};
pub use name::clean_name;
pub use record::{BadRecord, Platform, Record};
pub use recovery::{RecoveryCode, RecoveryKey};
pub use signin::{delete_message, signin_message, take_off_message, token_message};

use p256::ecdsa::{self, VerifyingKey, signature::Verifier};
use sha2::{Digest, Sha256};

/// A P-256 public key, X9.63 uncompressed.
pub type Key = [u8; 65];
/// ECDSA over SHA-256, raw `r|s`.
pub type Signature = [u8; 64];
pub type Hash = [u8; 32];
pub type Nonce = [u8; 32];

pub fn sha256(parts: &[&[u8]]) -> Hash {
    let mut hash = Sha256::new();
    for part in parts {
        hash.update(part);
    }
    hash.finalize().into()
}

/// Whether these bytes are a point on the curve, in the one form we accept.
pub fn is_key(key: &Key) -> bool {
    parse_key(key).is_some()
}

/// Whether `key` made `signature` over `message`.
pub fn verify(key: &Key, message: &[u8], signature: &Signature) -> bool {
    let (Some(key), Ok(signature)) = (parse_key(key), ecdsa::Signature::from_slice(signature))
    else {
        return false;
    };
    key.verify(message, &signature).is_ok()
}

fn parse_key(key: &Key) -> Option<VerifyingKey> {
    // 4 is the uncompressed form. The parser would also take others.
    if key[0] != 4 {
        return None;
    }
    VerifyingKey::from_sec1_bytes(key).ok()
}
