use std::{
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    time::{SystemTime, UNIX_EPOCH},
};

use p256::ecdsa::{Signature, SigningKey, signature::Signer};
use serde::{Deserialize, Serialize};
use sha2::Sha256;
use zeroize::Zeroizing;

use crate::{
    b64,
    error::Error,
    keys::is_valid,
    peers::{Storage, load, save},
};

const ALLOWED_ROUNDS: std::ops::RangeInclusive<i64> = 1000..=5_000_000;
/// 2001-01-01 in seconds since 1970. Swift counts dates in JSON from there.
const APPLE_EPOCH: f64 = 978_307_200.0;
/// How far another device's clock may run ahead.
const CLOCK_SLACK: f64 = 300.0;

/// What a device keeps instead of the PIN: the public half of a key made from it. It can check a PIN but can't stand in for
/// one. Six digits can still be guessed from it with enough computing, so it only travels between paired devices after a
/// biometric unlock, and is stored encrypted.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PinRecord {
    #[serde(with = "b64")]
    pub salt: Vec<u8>,
    pub rounds: i64,
    /// P-256, X9.63.
    #[serde(with = "b64")]
    pub public_key: Vec<u8>,
    /// Seconds since 2001-01-01 UTC, with a fraction.
    pub changed: f64,
}

/// Exactly six digits, 0 to 9.
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn pin_is_allowed(pin: &str) -> bool {
    pin.len() == 6 && pin.bytes().all(|byte| byte.is_ascii_digit())
}

impl PinRecord {
    pub const ROUNDS: i64 = 600_000;

    /// Slow. `changed` is what [`PinRecord::now`] says.
    pub fn new(pin: &str, changed: f64, rounds: i64) -> Result<Self, Error> {
        let mut salt = vec![0; 16];
        getrandom::fill(&mut salt).map_err(|error| Error::Platform {
            why: error.to_string(),
        })?;
        let public_key = key(pin, &salt, rounds)?
            .verifying_key()
            .to_sec1_point(false)
            .as_bytes()
            .to_vec();
        Ok(Self {
            salt,
            rounds,
            public_key,
            changed,
        })
    }

    pub fn now() -> f64 {
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0.0, |time| time.as_secs_f64())
            - APPLE_EPOCH
    }

    /// Slow. Always made with this device's own salt, never one the other side picked.
    pub fn proof(&self, pin: &str, message: &[u8]) -> Result<Vec<u8>, Error> {
        let signature: Signature = key(pin, &self.salt, self.rounds)?.sign(message);
        Ok(signature.to_bytes().to_vec())
    }
}

/// The stretched PIN is the private key. (One salt in four billion gives no valid key; setting the PIN then fails and can be
/// repeated.)
fn key(pin: &str, salt: &[u8], rounds: i64) -> Result<SigningKey, Error> {
    SigningKey::from_slice(&*stretch(pin, salt, rounds)?)
        .map_err(|_| Error::broken("no key for this PIN"))
}

/// Slow on purpose: a PIN has few possibilities. PBKDF2-HMAC-SHA256, 32 bytes.
fn stretch(pin: &str, salt: &[u8], rounds: i64) -> Result<Zeroizing<[u8; 32]>, Error> {
    if salt.len() != 16 || !ALLOWED_ROUNDS.contains(&rounds) {
        return Err(Error::broken("malformed PIN record"));
    }
    let mut out = Zeroizing::new([0; 32]);
    pbkdf2::pbkdf2_hmac::<Sha256>(pin.as_bytes(), salt, rounds as u32, &mut *out);
    Ok(out)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum Verdict {
    Right,
    Wrong {
        left: u32,
    },
    /// No PIN, or too many wrong ones.
    Locked,
}

#[derive(Clone, Default, Serialize, Deserialize)]
struct State {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    record: Option<PinRecord>,
    failures: u32,
}

/// The owner's one PIN, as this device knows it, and how many wrong tries it has seen.
pub struct PinStore {
    storage: Arc<dyn Storage>,
    state: Mutex<State>,
}

impl PinStore {
    pub const MAX_TRIES: u32 = 5;
    const NAME: &str = "pin";

    pub fn open(storage: Arc<dyn Storage>) -> Result<Self, Error> {
        Ok(Self {
            state: Mutex::new(load(&*storage, Self::NAME)?.unwrap_or_default()),
            storage,
        })
    }

    pub fn is_set(&self) -> bool {
        self.lock().record.is_some()
    }

    pub fn is_locked(&self) -> bool {
        self.lock().failures >= Self::MAX_TRIES
    }

    pub fn record(&self) -> Option<PinRecord> {
        self.lock().record.clone()
    }

    /// Slow. Ask for the biometric before calling this.
    pub fn set(&self, pin: &str) -> Result<(), Error> {
        if !pin_is_allowed(pin) {
            return Err(Error::Platform {
                why: "a PIN is six digits".into(),
            });
        }
        // Later than the PIN it replaces, even if another device's clock runs ahead.
        let after = self
            .record()
            .map_or(f64::NEG_INFINITY, |old| old.changed + 1.0);
        let record = PinRecord::new(pin, PinRecord::now().max(after), PinRecord::ROUNDS)?;
        self.update(|state| {
            *state = State {
                record: Some(record),
                failures: 0,
            }
        })
    }

    /// The newest PIN wins. Only for a record from a paired device that just passed the biometric.
    pub fn adopt(&self, other: Option<PinRecord>) -> Result<(), Error> {
        let Some(other) = other else { return Ok(()) };
        if other.salt.len() != 16
            || other.public_key.len() != 65
            || !ALLOWED_ROUNDS.contains(&other.rounds)
            || other.changed >= PinRecord::now() + CLOCK_SLACK
        {
            return Ok(());
        }
        self.update(|state| {
            if state
                .record
                .as_ref()
                .is_none_or(|own| other.changed > own.changed)
            {
                *state = State {
                    record: Some(other),
                    failures: 0,
                };
            }
        })
    }

    /// Whether this is the owner's PIN, for the lock of the app on a phone. No computer has to be near. Each try counts on
    /// disk before it is checked, like one from another device, and whatever goes wrong is a no. Slow.
    /// Only for a phone, which nobody can open from another device. A desktop would need a count of its own for this: here
    /// wrong tries at its own lock would also use up the PIN for opening it.
    pub fn is_the_pin(&self, pin: &str) -> Verdict {
        let Some(record) = self.record().filter(|_| !self.is_locked()) else {
            return Verdict::Locked;
        };
        // Fresh bytes that never leave this function: the proof is good for nothing else.
        let mut message = b"tiptop app lock v1".to_vec();
        let mut fresh = [0; 32];
        let checked = getrandom::fill(&mut fresh)
            .map_err(|error| Error::Platform {
                why: error.to_string(),
            })
            .and_then(|()| {
                message.extend(fresh);
                self.check(&record.proof(pin, &message)?, &message)
            });
        checked.unwrap_or_else(|_| Verdict::Wrong {
            left: Self::MAX_TRIES.saturating_sub(self.lock().failures),
        })
    }

    /// The biometric or the device's own passcode clears the wrong tries. Only call it right after one of them.
    pub fn forgive(&self) -> Result<(), Error> {
        if self.lock().failures == 0 {
            return Ok(());
        }
        self.update(|state| state.failures = 0)
    }

    /// Counts the try on disk before checking it, so quitting the app can't win extra guesses.
    pub fn check(&self, proof: &[u8], message: &[u8]) -> Result<Verdict, Error> {
        let mut counted = None;
        self.update(|state| {
            if let Some(record) = &state.record
                && state.failures < Self::MAX_TRIES
            {
                state.failures += 1;
                counted = Some((record.public_key.clone(), Self::MAX_TRIES - state.failures));
            }
        })?;
        let Some((public_key, left)) = counted else {
            return Ok(Verdict::Locked);
        };
        if is_valid(proof, message, &public_key) {
            self.forgive()?;
            return Ok(Verdict::Right);
        }
        Ok(if left == 0 {
            Verdict::Locked
        } else {
            Verdict::Wrong { left }
        })
    }

    fn update(&self, change: impl FnOnce(&mut State)) -> Result<(), Error> {
        let mut state = self.lock();
        let mut next = state.clone();
        change(&mut next);
        save(&*self.storage, Self::NAME, &next)?;
        *state = next;
        Ok(())
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stretching_matches_pythons_hashlib() {
        // The same answer as in PINTests.swift.
        let salt: Vec<u8> = (0..16).collect();
        let hex: String = stretch("246810", &salt, 1000)
            .unwrap()
            .iter()
            .map(|byte| format!("{byte:02x}"))
            .collect();
        assert_eq!(
            hex,
            "5f24ead33ae7a13106e8b40eee798dbef1c6ee6e35904e51c3b8dfd32a7d3f24"
        );
    }

    #[test]
    fn only_six_digits_are_allowed() {
        assert!(pin_is_allowed("012345"));
        for bad in ["", "12345", "1234567", "12345a", "١٢٣٤٥٦", "١٢٣"] {
            assert!(!pin_is_allowed(bad), "{bad}");
        }
    }
}
