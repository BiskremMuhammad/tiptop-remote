use std::{
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use p256::ecdsa::{Signature, SigningKey as SecretKey, signature::Signer};
use serde::{Deserialize, Deserializer, Serialize};
use sha2::Sha256;
use tokio::{task::AbortHandle, time::Instant};
use zeroize::Zeroizing;

use crate::{
    b64,
    error::Error,
    keys::{SignReason, SigningKey, is_valid, proof},
    peers::{PeerStore, Storage, load, save},
};

const ALLOWED_ROUNDS: std::ops::RangeInclusive<i64> = 1000..=5_000_000;
/// 2001-01-01 in seconds since 1970. Swift counts dates in JSON from there.
const APPLE_EPOCH: f64 = 978_307_200.0;
/// How far another device's clock may run ahead.
const CLOCK_SLACK: f64 = 300.0;
/// From the biometric to the saved PIN, in seconds.
const TIME_TO_TYPE: f64 = 300.0;

/// What a device keeps instead of the PIN: the public half of a key made from it. It can check a PIN but can't stand in for
/// one. Six digits can still be guessed from it with enough computing, so it only travels between paired devices after a
/// biometric unlock, and is stored encrypted.
///
/// Signed by the device where the PIN was set: its viewer key signs a key for this one change, and that key signs the rest.
/// Only one that [`PinRecord::is_genuine`] counts.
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
    #[serde(flatten)]
    pub go_ahead: PinGoAhead,
    /// Over [`proof::pin_record`], by the key for this change.
    #[serde(with = "b64")]
    pub signature: Vec<u8>,
}

/// The owner's biometric said yes to one new PIN, before anybody typed it.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PinGoAhead {
    /// The viewer key of the device where the PIN was set.
    #[serde(with = "b64")]
    pub signer: Vec<u8>,
    /// Like `changed`.
    pub started: f64,
    /// The public half of the key for this change.
    #[serde(with = "b64")]
    pub change_key: Vec<u8>,
    /// Over [`proof::pin_change`], by `signer`.
    #[serde(with = "b64")]
    pub change_signature: Vec<u8>,
}

/// For serde. What isn't a whole record counts as none, and never ends a connection: apps from before the signatures send those.
pub(crate) fn read<'de, D: Deserializer<'de>>(from: D) -> Result<Option<PinRecord>, D::Error> {
    let said = serde_json::Value::deserialize(from)?;
    Ok(serde_json::from_value(said).ok())
}

/// Exactly six digits, 0 to 9.
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn pin_is_allowed(pin: &str) -> bool {
    pin.len() == 6 && pin.bytes().all(|byte| byte.is_ascii_digit())
}

impl PinRecord {
    pub const ROUNDS: i64 = 600_000;

    /// Slow. `changed` is what [`PinRecord::now`] says, and `key` the one that `go_ahead` is for.
    pub fn new(
        pin: &str,
        rounds: i64,
        changed: f64,
        go_ahead: PinGoAhead,
        key: &SecretKey,
    ) -> Result<Self, Error> {
        Ok(Stretched::new(pin, rounds)?.signed(changed, go_ahead, key))
    }

    /// Whether it has the right form, both signatures are good, and the PIN came in time after the biometric. It says nothing about who
    /// `signer` is.
    pub fn is_genuine(&self) -> bool {
        let PinGoAhead {
            signer,
            started,
            change_key,
            change_signature,
        } = &self.go_ahead;
        self.salt.len() == 16
            && ALLOWED_ROUNDS.contains(&self.rounds)
            && [&self.public_key, signer, change_key]
                .iter()
                .all(|key| key.len() == 65)
            && [started, &self.changed]
                .iter()
                .all(|time| time.is_finite() && **time > 0.0)
            && (*started..=started + TIME_TO_TYPE).contains(&self.changed)
            && is_valid(
                change_signature,
                &proof::pin_change(signer, change_key, *started),
                signer,
            )
            && is_valid(&self.signature, &proof::pin_record(self), change_key)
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

/// The part of a record that takes long to make.
struct Stretched {
    salt: Vec<u8>,
    rounds: i64,
    public_key: Vec<u8>,
}

impl Stretched {
    fn new(pin: &str, rounds: i64) -> Result<Self, Error> {
        let salt = random::<16>()?.to_vec();
        let public_key = public(&key(pin, &salt, rounds)?);
        Ok(Self {
            salt,
            rounds,
            public_key,
        })
    }

    fn signed(self, changed: f64, go_ahead: PinGoAhead, key: &SecretKey) -> PinRecord {
        let mut record = PinRecord {
            salt: self.salt,
            rounds: self.rounds,
            public_key: self.public_key,
            changed,
            go_ahead,
            signature: Vec::new(),
        };
        let signature: Signature = key.sign(&proof::pin_record(&record));
        record.signature = signature.to_bytes().to_vec();
        record
    }
}

fn random<const SIZE: usize>() -> Result<Zeroizing<[u8; SIZE]>, Error> {
    let mut bytes = Zeroizing::new([0; SIZE]);
    getrandom::fill(&mut *bytes).map_err(|error| Error::Platform {
        why: error.to_string(),
    })?;
    Ok(bytes)
}

fn public(key: &SecretKey) -> Vec<u8> {
    let point = key.verifying_key().to_sec1_point(false);
    point.as_bytes().to_vec()
}

/// The stretched PIN is the private key. (One salt in four billion gives no valid key; setting the PIN then fails and can be
/// repeated.)
fn key(pin: &str, salt: &[u8], rounds: i64) -> Result<SecretKey, Error> {
    SecretKey::from_slice(&*stretch(pin, salt, rounds)?)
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
    #[serde(
        default,
        deserialize_with = "read",
        skip_serializing_if = "Option::is_none"
    )]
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

    /// A stored record that isn't genuine counts as no PIN. Whether its signer is still on the list isn't asked.
    pub fn open(storage: Arc<dyn Storage>) -> Result<Self, Error> {
        let state = load::<State>(&*storage, Self::NAME)?
            .filter(|state| state.record.as_ref().is_some_and(PinRecord::is_genuine));
        Ok(Self {
            state: Mutex::new(state.unwrap_or_default()),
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

    /// Asks for the biometric, and then there are 5 minutes to type the new PIN and [`PinChange::finish`]. `key`: this device's viewer key.
    /// Needs the runtime.
    pub async fn change(self: &Arc<Self>, key: &dyn SigningKey) -> Result<PinChange, Error> {
        let until = Instant::now() + Duration::from_secs_f64(TIME_TO_TYPE);
        let old = self.record();
        let reason = match old {
            Some(_) => SignReason::ChangePin,
            None => SignReason::SetPin,
        };
        let started = after(old.as_ref(), PinRecord::now());
        let secret = SecretKey::from_slice(&*random::<32>()?)
            .map_err(|_| Error::broken("no key for this change"))?;
        let (signer, change_key) = (key.public_key()?, public(&secret));
        let message = proof::pin_change(&signer, &change_key, started);
        let secret = Arc::new(Mutex::new(Some(secret)));
        let change_signature = tokio::time::timeout_at(until, key.sign(message, reason))
            .await
            .map_err(|_| Error::TimedOut)??;
        let late = Arc::downgrade(&secret);
        let timer = tokio::spawn(async move {
            tokio::time::sleep_until(until).await;
            if let Some(secret) = late.upgrade() {
                wipe(&secret);
            }
        });
        Ok(PinChange {
            store: self.clone(),
            go_ahead: PinGoAhead {
                signer,
                started,
                change_key,
                change_signature,
            },
            secret,
            until,
            timer: timer.abort_handle(),
        })
    }

    /// The newest PIN wins. Only for a record from a trusted device that just passed the biometric. Who brings it doesn't matter, only who
    /// signed it: a device on the account's list, or this one. `devices`: the store with that list. `own`: this device's viewer key.
    /// `by_hand`: only on the computer that is being opened, the device that opens it, whose word counts while no device in `devices` is
    /// from the account. Anything else is ignored.
    pub fn adopt(
        &self,
        other: Option<PinRecord>,
        devices: &PeerStore,
        own: &dyn SigningKey,
        by_hand: Option<&[u8]>,
    ) -> Result<(), Error> {
        let Some(other) = other.filter(PinRecord::is_genuine) else {
            return Ok(());
        };
        if other.changed > PinRecord::now() + CLOCK_SLACK {
            return Ok(());
        }
        self.update(|state| {
            let signer = &other.go_ahead.signer;
            let is_newer = (state.record.as_ref()).is_none_or(|own| other.changed > own.changed);
            if is_newer
                && (devices.vouches_for_pin(signer, by_hand)
                    || matches!(own.existing_public_key(), Ok(Some(own)) if own == *signer))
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
        let checked = random::<32>().and_then(|fresh| {
            message.extend(*fresh);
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

/// Now, or later than the PIN that is replaced, even if another device's clock runs ahead.
fn after(old: Option<&PinRecord>, now: f64) -> f64 {
    old.map_or(now, |old| now.max(old.changed + 1.0))
}

/// The person said yes to a new PIN and is typing it. Good for one, within 5 minutes. Dropping it is the same as [`PinChange::cancel`].
#[cfg_attr(feature = "uniffi", derive(uniffi::Object))]
pub struct PinChange {
    store: Arc<PinStore>,
    go_ahead: PinGoAhead,
    /// Only here, and gone after the first use, on cancel, or when the time is up.
    secret: Arc<Mutex<Option<SecretKey>>>,
    until: Instant,
    timer: AbortHandle,
}

/// Overwrites the key where it is: taking it out would leave its bytes behind.
fn wipe(secret: &Mutex<Option<SecretKey>>) {
    *secret.lock().unwrap_or_else(PoisonError::into_inner) = None;
}

#[cfg_attr(feature = "uniffi", uniffi::export)]
impl PinChange {
    /// The person doesn't want a new PIN after all. Nothing is saved.
    pub fn cancel(&self) {
        wipe(&self.secret);
    }
}

impl PinChange {
    /// Slow. `TimedOut` when it is too late, or it was used or cancelled: nothing is saved then, and the person starts again.
    pub fn finish(&self, pin: &str) -> Result<(), Error> {
        self.finish_with(pin, PinRecord::ROUNDS, PinRecord::now)
    }

    fn finish_with(&self, pin: &str, rounds: i64, now: impl Fn() -> f64) -> Result<(), Error> {
        if !pin_is_allowed(pin) {
            return Err(Error::Platform {
                why: "a PIN is six digits".into(),
            });
        }
        // The slow part comes first, so that a cancel or the end of the time still counts during it.
        let stretched = Stretched::new(pin, rounds)?;
        let mut state = self.store.lock();
        let record = {
            let mut secret = self.secret.lock().unwrap_or_else(PoisonError::into_inner);
            let changed = after(state.record.as_ref(), now());
            let record = (secret.as_ref())
                .filter(|_| Instant::now() < self.until)
                .map(|secret| stretched.signed(changed, self.go_ahead.clone(), secret));
            *secret = None;
            record
        };
        let record = record
            .filter(PinRecord::is_genuine)
            .ok_or(Error::TimedOut)?;
        let next = State {
            record: Some(record),
            failures: 0,
        };
        save(&*self.store.storage, PinStore::NAME, &next)?;
        *state = next;
        Ok(())
    }
}

impl Drop for PinChange {
    fn drop(&mut self) {
        self.timer.abort();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::error::PlatformError;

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

    struct Finger {
        key: SecretKey,
        reasons: Mutex<Vec<SignReason>>,
        answer: fn() -> Result<(), PlatformError>,
    }

    impl Finger {
        fn new() -> Self {
            Self {
                key: SecretKey::from_slice(&[7; 32]).unwrap(),
                reasons: Mutex::default(),
                answer: || Ok(()),
            }
        }
    }

    #[async_trait::async_trait]
    impl SigningKey for Finger {
        fn public_key(&self) -> Result<Vec<u8>, PlatformError> {
            Ok(public(&self.key))
        }
        fn existing_public_key(&self) -> Result<Option<Vec<u8>>, PlatformError> {
            self.public_key().map(Some)
        }
        async fn sign(&self, bytes: Vec<u8>, why: SignReason) -> Result<Vec<u8>, PlatformError> {
            self.reasons.lock().unwrap().push(why);
            (self.answer)()?;
            let signature: Signature = self.key.sign(&bytes);
            Ok(signature.to_bytes().to_vec())
        }
    }

    #[derive(Default)]
    struct Disk {
        saved: Mutex<Option<Vec<u8>>>,
        is_full: std::sync::atomic::AtomicBool,
    }

    impl Storage for Disk {
        fn load(&self, _: String) -> Result<Option<Vec<u8>>, PlatformError> {
            Ok(self.saved.lock().unwrap().clone())
        }
        fn save(&self, _: String, bytes: Vec<u8>) -> Result<(), PlatformError> {
            if self.is_full.load(std::sync::atomic::Ordering::SeqCst) {
                return Err(PlatformError::Failed { why: "full".into() });
            }
            *self.saved.lock().unwrap() = Some(bytes);
            Ok(())
        }
        fn remove(&self, _: String) -> Result<(), PlatformError> {
            Ok(())
        }
    }

    fn store() -> (Arc<PinStore>, Arc<Disk>) {
        let disk = Arc::new(Disk::default());
        (Arc::new(PinStore::open(disk.clone()).unwrap()), disk)
    }

    fn has_key(change: &PinChange) -> bool {
        change.secret.lock().unwrap().is_some()
    }

    #[tokio::test]
    async fn a_pin_takes_one_biometric_and_its_key_is_gone_afterwards() {
        let ((store, disk), finger) = (store(), Finger::new());
        for pin in ["246810", "135790"] {
            let change = store.change(&finger).await.unwrap();
            assert!(change.finish("12345").is_err() && has_key(&change));
            change.finish_with(pin, 1000, PinRecord::now).unwrap();
            assert!(!has_key(&change));
            assert_eq!(store.is_the_pin(pin), Verdict::Right);
            // One go-ahead is for one PIN.
            let before = store.record();
            assert_eq!(change.finish("999999"), Err(Error::TimedOut));
            assert_eq!(store.record(), before);
            let again = PinStore::open(disk.clone()).unwrap();
            assert_eq!(again.record(), before);
        }
        let asked = finger.reasons.lock().unwrap().clone();
        assert_eq!(asked, [SignReason::SetPin, SignReason::ChangePin]);
    }

    #[tokio::test(start_paused = true)]
    async fn after_a_no_a_cancel_or_5_minutes_nothing_is_saved() {
        let ((store, disk), mut finger) = (store(), Finger::new());
        let cancelled = store.change(&finger).await.unwrap();
        cancelled.cancel();
        let late = store.change(&finger).await.unwrap();
        tokio::time::sleep(Duration::from_secs(299)).await;
        assert!(has_key(&late));
        tokio::time::sleep(Duration::from_secs(2)).await;
        for change in [&cancelled, &late] {
            assert!(!has_key(change));
            assert_eq!(change.finish("246810"), Err(Error::TimedOut));
        }
        // Letting go is the same.
        let dropped = store.change(&finger).await.unwrap();
        let secret = Arc::downgrade(&dropped.secret);
        drop(dropped);
        assert!(secret.upgrade().is_none());
        finger.answer = || Err(PlatformError::Cancelled);
        assert_eq!(store.change(&finger).await.err(), Some(Error::Cancelled));
        assert!(!store.is_set() && disk.saved.lock().unwrap().is_none());
    }

    #[tokio::test]
    async fn what_cant_be_saved_changes_nothing() {
        let ((store, disk), finger) = (store(), Finger::new());
        let change = store.change(&finger).await.unwrap();
        disk.is_full
            .store(true, std::sync::atomic::Ordering::SeqCst);
        assert!(change.finish("246810").is_err());
        assert!(!store.is_set() && !has_key(&change));
    }

    #[tokio::test]
    async fn the_calendar_has_to_fit_too() {
        let ((store, _), finger) = (store(), Finger::new());
        for (seconds, fits) in [(-1.0, false), (0.0, true), (300.0, true), (301.0, false)] {
            // Without the PIN from the last round, which would count as well.
            store.update(|state| *state = State::default()).unwrap();
            let change = store.change(&finger).await.unwrap();
            let now = change.go_ahead.started + seconds;
            let result = change.finish_with("246810", 1000, || now);
            assert_eq!(result.is_ok(), fits, "{seconds}");
            assert_eq!(store.is_set(), fits);
        }
        // Later than the one it replaces, even if that is from a clock that runs ahead.
        let ahead = store.change(&finger).await.unwrap();
        let later = PinRecord::now() + 200.0;
        ahead.finish_with("111111", 1000, || later).unwrap();
        let change = store.change(&finger).await.unwrap();
        change.finish_with("246810", 1000, PinRecord::now).unwrap();
        let record = store.record().unwrap();
        assert_eq!(record.go_ahead.started, later + 1.0);
        assert_eq!(record.changed, later + 1.0);
    }

    #[test]
    fn only_six_digits_are_allowed() {
        assert!(pin_is_allowed("012345"));
        for bad in ["", "12345", "1234567", "12345a", "١٢٣٤٥٦", "١٢٣"] {
            assert!(!pin_is_allowed(bad), "{bad}");
        }
    }
}
