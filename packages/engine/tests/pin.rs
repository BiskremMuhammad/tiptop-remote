//! The same cases as `PINTests` in Swift, over real TCP.

mod support;

use std::{
    sync::{Arc, Mutex, atomic::Ordering},
    time::Duration,
};

use support::*;
use tiptop_engine::{message::*, *};
use tokio::net::{TcpListener, TcpStream};

const WAIT: Duration = Duration::from_secs(30);

/// Two devices that know each other, and whose biometric prompt was dismissed.
struct Pair {
    host_key: Arc<SoftwareKey>,
    /// With which the host opens others.
    host_viewer: Arc<SoftwareKey>,
    viewer_key: Arc<SoftwareKey>,
    device_key: Arc<SoftwareKey>,
    devices: Arc<PeerStore>,
    hosts: Arc<PeerStore>,
    /// Whom the viewer's own list has.
    known: Arc<PeerStore>,
}

impl Pair {
    fn new() -> Self {
        let pair = Self {
            host_key: SoftwareKey::new(),
            host_viewer: SoftwareKey::new(),
            viewer_key: SoftwareKey::new(),
            device_key: SoftwareKey::new(),
            devices: no_devices(),
            hosts: no_devices(),
            known: no_devices(),
        };
        pair.is_paired();
        pair.hosts
            .trust(&pair.host_key.public(), "Air".into(), None, None)
            .unwrap();
        pair
    }

    fn is_paired(&self) {
        let (key, device_key) = (self.viewer_key.public(), self.device_key.public());
        self.devices
            .trust(&key, "Pro".into(), Some(device_key), None)
            .unwrap();
    }

    /// Both are on the account, and so are `others`.
    fn is_listed(&mut self, others: &[&SoftwareKey]) {
        let others: Vec<_> = others.iter().map(|key| (*key, &*self.host_key)).collect();
        let viewer = [(&*self.viewer_key, &*self.device_key)];
        let host = [(&*self.host_viewer, &*self.host_key)];
        self.devices = listed(&[&viewer, others.as_slice()].concat());
        self.known = listed(&[&host, others.as_slice()].concat());
    }

    /// Errors of host and viewer, `None` when it opened.
    async fn open(
        &self,
        host: &Arc<PinStore>,
        person: &Arc<Person>,
    ) -> (Option<Error>, Option<Error>) {
        self.open_as(
            host,
            &same_as(host),
            dismissed(&self.viewer_key),
            self.device_key.clone(),
            person,
        )
        .await
    }

    async fn open_with_biometric(
        &self,
        host: &Arc<PinStore>,
        viewer: &Arc<PinStore>,
    ) -> (Option<Error>, Option<Error>) {
        let person = Person::typing(&[]);
        let result = self
            .open_as(
                host,
                viewer,
                self.viewer_key.clone(),
                self.device_key.clone(),
                &person,
            )
            .await;
        assert!(person.questions().is_empty());
        result
    }

    async fn open_as(
        &self,
        host: &Arc<PinStore>,
        viewer: &Arc<PinStore>,
        key: Arc<dyn SigningKey>,
        device_key: Arc<dyn SigningKey>,
        person: &Arc<Person>,
    ) -> (Option<Error>, Option<Error>) {
        let host = HostAuthenticator {
            viewer_key: self.host_viewer.clone(),
            key: self.host_key.clone(),
            name: "Air".into(),
            look: None,
            system: None,
            devices: self.devices.clone(),
            pin: host.clone(),
            prompts: Owner::new(PairingAnswer::Closed, Duration::ZERO),
            visits: None,
            timeout: WAIT,
        };
        let viewer = ViewerAuthenticator {
            key,
            device_key,
            name: "Pro".into(),
            hosts: self.hosts.clone(),
            devices: self.known.clone(),
            pin: viewer.clone(),
            prompts: person.clone(),
            timeout: WAIT,
        };
        let (near, far) = tcp_pair().await;
        let picked = Picked::Known(self.host_key.public());
        let (host, viewer) =
            tokio::join!(host.authenticate(far), viewer.authenticate(near, &picked));
        (host.err(), viewer.err())
    }
}

async fn tcp_pair() -> (TcpStream, TcpStream) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let (near, far) = tokio::join!(
        TcpStream::connect(listener.local_addr().unwrap()),
        listener.accept()
    );
    (near.unwrap(), far.unwrap().0)
}

/// After any biometric open, both sides hold the same record.
fn same_as(other: &PinStore) -> Arc<PinStore> {
    other.record().map_or_else(no_pin, pins)
}

fn denied(reason: DenialReason) -> Option<Error> {
    Some(Error::Denied { reason })
}

const OPENED: (Option<Error>, Option<Error>) = (None, None);

#[tokio::test]
async fn the_right_pin_opens_after_the_biometric_is_dismissed() {
    let person = Person::typing(&["246810"]);
    assert_eq!(
        Pair::new()
            .open(&pins(quick_record("246810", 0.0)), &person)
            .await,
        OPENED
    );
    assert_eq!(person.questions(), [PinQuestion::First]);
}

#[tokio::test]
async fn the_pin_is_never_asked_when_the_biometric_works() {
    let pin = pins(quick_record("246810", 0.0));
    assert_eq!(
        Pair::new().open_with_biometric(&pin, &same_as(&pin)).await,
        OPENED
    );
}

#[tokio::test]
async fn every_open_asks_for_the_pin_again() {
    let (pair, pin) = (Pair::new(), pins(quick_record("246810", 0.0)));
    for _ in 0..3 {
        let person = Person::typing(&["246810"]);
        assert_eq!(pair.open(&pin, &person).await, OPENED);
        assert_eq!(person.questions().len(), 1);
    }
}

#[tokio::test]
async fn a_wrong_pin_can_be_retried_and_counts_down() {
    let person = Person::typing(&["111111", "222222", "246810"]);
    assert_eq!(
        Pair::new()
            .open(&pins(quick_record("246810", 0.0)), &person)
            .await,
        OPENED
    );
    assert_eq!(
        person.questions(),
        [
            PinQuestion::First,
            PinQuestion::Wrong { left: 4 },
            PinQuestion::Wrong { left: 3 }
        ]
    );
}

#[tokio::test]
async fn five_wrong_pins_turn_it_off_until_the_biometric() {
    let (pair, pin) = (Pair::new(), pins(quick_record("246810", 0.0)));
    // Spread over connections: reconnecting must not give more guesses.
    pair.open(&pin, &Person::typing(&["000001", "000002"]))
        .await;
    let last = pair
        .open(
            &pin,
            &Person::typing(&["000003", "000004", "000005", "246810"]),
        )
        .await;
    assert_eq!(
        last,
        (
            denied(DenialReason::PinLocked),
            denied(DenialReason::PinLocked)
        )
    );
    let person = Person::typing(&["246810"]);
    assert_eq!(
        pair.open(&pin, &person).await.1,
        denied(DenialReason::PinLocked)
    );
    assert!(person.questions().is_empty());
    assert_eq!(pair.open_with_biometric(&pin, &same_as(&pin)).await, OPENED);
    assert_eq!(pair.open(&pin, &Person::typing(&["246810"])).await, OPENED);
}

#[tokio::test]
async fn the_person_can_go_back_to_the_biometric() {
    let (pair, pin) = (Pair::new(), pins(quick_record("246810", 0.0)));
    // The first prompt is dismissed, the second one is not.
    let (key, first) = (pair.viewer_key.clone(), Mutex::new(true));
    let key = Arc::new(FakeKey(key.public(), move |message: Vec<u8>| {
        if std::mem::take(&mut *first.lock().unwrap()) {
            Err(PlatformError::Cancelled)
        } else {
            Ok(key.signature(&message))
        }
    }));
    let person = Person::new(
        None,
        [
            PinAnswer::Pin {
                digits: "111111".into(),
            },
            PinAnswer::Biometric,
        ],
    );
    assert_eq!(
        pair.open_as(&pin, &same_as(&pin), key, pair.device_key.clone(), &person)
            .await,
        OPENED
    );
    assert_eq!(
        person.questions(),
        [PinQuestion::First, PinQuestion::Wrong { left: 4 }]
    );
    // The biometric forgave the wrong try.
    assert_eq!(
        pin.check(&[0; 64], b"").unwrap(),
        Verdict::Wrong { left: 4 }
    );
}

#[test]
fn wrong_tries_survive_a_restart() {
    let storage = stored(Some(quick_record("246810", 0.0)));
    let store = PinStore::open(storage.clone()).unwrap();
    for left in [4, 3, 2, 1] {
        assert_eq!(store.check(&[0; 32], b"").unwrap(), Verdict::Wrong { left });
    }
    let reopened = PinStore::open(storage.clone()).unwrap();
    assert_eq!(reopened.check(&[0; 32], b"").unwrap(), Verdict::Locked);
    assert!(reopened.is_locked());
    storage.save("pin".into(), b"damaged".to_vec()).unwrap();
    assert!(PinStore::open(storage).is_err());
}

struct Full(Arc<Memory>, std::sync::atomic::AtomicBool);
impl Full {
    /// Has room until its switch is on.
    fn with(record: &PinRecord) -> Arc<Self> {
        Arc::new(Self(stored(Some(record.clone())), false.into()))
    }
}
impl Storage for Full {
    fn load(&self, name: String) -> Result<Option<Vec<u8>>, PlatformError> {
        self.0.load(name)
    }
    fn save(&self, name: String, bytes: Vec<u8>) -> Result<(), PlatformError> {
        if self.1.load(Ordering::SeqCst) {
            Err(PlatformError::Failed {
                why: "disk full".into(),
            })
        } else {
            self.0.save(name, bytes)
        }
    }
    fn remove(&self, name: String) -> Result<(), PlatformError> {
        self.0.remove(name)
    }
}

/// Quitting or a full disk can't win extra guesses: no count, no check.
#[test]
fn a_try_that_cannot_be_counted_is_not_checked() {
    let record = quick_record("246810", 0.0);
    let storage = Full::with(&record);
    let store = PinStore::open(storage.clone()).unwrap();
    storage.1.store(true, Ordering::SeqCst);
    assert!(
        store
            .check(&record.proof("246810", b"open").unwrap(), b"open")
            .is_err()
    );
}

#[tokio::test]
async fn the_pin_alone_is_not_enough() {
    let (pair, pin) = (Pair::new(), pins(quick_record("246810", 0.0)));
    // A copied public key, the right PIN, but not the trusted device.
    let person = Person::typing(&["246810"]);
    let copied = pair
        .open_as(
            &pin,
            &same_as(&pin),
            dismissed(&pair.viewer_key),
            SoftwareKey::new(),
            &person,
        )
        .await;
    assert_eq!(copied.0, denied(DenialReason::BadSignature));
    pair.devices.remove(&pair.viewer_key.public()).unwrap();
    assert_eq!(
        pair.open(&pin, &person).await.0,
        denied(DenialReason::UnknownDevice)
    );
    assert!(!pin.is_locked() && person.questions().is_empty());
}

#[tokio::test]
async fn without_a_pin_there_is_no_pin_door() {
    let pair = Pair::new();
    let viewer = pins(quick_record("246810", 0.0));
    let result = pair
        .open_as(
            &no_pin(),
            &viewer,
            dismissed(&pair.viewer_key),
            pair.device_key.clone(),
            &Person::typing(&["246810"]),
        )
        .await;
    assert_eq!(result.1, denied(DenialReason::PinNotSet));
}

// Who may have signed a PIN that a device takes over

#[tokio::test]
async fn a_biometric_open_spreads_the_newest_pin_both_ways() {
    let (mut pair, third) = (Pair::new(), SoftwareKey::new());
    pair.is_listed(&[&third]);
    // Also one that neither of the two signed.
    let everyone = [&pair.host_viewer, &pair.viewer_key, &third];
    for signer in everyone {
        for (newest_is_here, has_old) in
            [(true, true), (true, false), (false, true), (false, false)]
        {
            let new = pins(record_by(signer, "222222", 0.0));
            let old = match has_old {
                true => pins(record_by(&third, "111111", 60.0)),
                false => no_pin(),
            };
            let newest = new.record();
            let (host, viewer) = if newest_is_here {
                (&new, &old)
            } else {
                (&old, &new)
            };
            assert_eq!(pair.open_with_biometric(host, viewer).await, OPENED);
            assert!(old.record() == newest && new.record() == newest);
            let person = Person::typing(&["222222"]);
            assert_eq!(pair.open(host, &person).await, OPENED);
        }
    }
}

/// Nobody set a PIN, and a device that was taken over makes one up.
#[tokio::test]
async fn a_pin_without_a_biometric_on_the_list_gets_nowhere() {
    let (mut pair, third) = (Pair::new(), SoftwareKey::new());
    pair.is_listed(&[&third]);
    let stranger = SoftwareKey::new();
    // It says that the viewer key signed.
    let mut pretended = record_by(&stranger, "666666", 0.0);
    pretended.go_ahead.signer = pair.viewer_key.public();
    let made_up = [
        record_by(&stranger, "666666", 0.0),
        record_by(&pair.host_key, "666666", 0.0),
        record_by(&pair.device_key, "666666", 0.0),
        pretended,
    ];
    /// Its own program holds whatever it wants.
    async fn give(pair: &Pair, record: &PinRecord, to_host: bool) -> Arc<PinStore> {
        let clean = no_pin();
        let (near, far) = tcp_pair().await;
        let host_key = pair.host_key.public();
        if to_host {
            let host = HostAuthenticator {
                key: pair.host_key.clone(),
                viewer_key: pair.host_viewer.clone(),
                name: "Air".into(),
                look: None,
                system: None,
                devices: pair.devices.clone(),
                pin: clean.clone(),
                prompts: Owner::new(PairingAnswer::Closed, Duration::ZERO),
                visits: None,
                timeout: WAIT,
            };
            let bad = async {
                let mut channel = Channel::connect(near).await.unwrap();
                channel.receiver.receive().await.unwrap();
                let unlock = Unlock {
                    key: pair.viewer_key.public(),
                    signature: (pair.viewer_key).signature(&proof::unlock(&channel, &host_key)),
                    device_key: Some(pair.device_key.public()),
                    pin: Some(record.clone()),
                };
                (channel.sender)
                    .send_json(MessageType::Unlock, &unlock)
                    .unwrap();
                channel.receiver.receive().await.unwrap().0
            };
            let (host, answer) = tokio::join!(host.authenticate(far), bad);
            assert_eq!((host.err(), answer), (None, MessageType::Accepted));
        } else {
            let viewer = ViewerAuthenticator {
                key: pair.viewer_key.clone(),
                device_key: pair.device_key.clone(),
                name: "Pro".into(),
                hosts: pair.hosts.clone(),
                devices: pair.known.clone(),
                pin: clean.clone(),
                prompts: Person::typing(&[]),
                timeout: WAIT,
            };
            let bad = async {
                let mut channel = Channel::accept(far).await.unwrap();
                let auth = HostAuth {
                    name: "Air".into(),
                    key: host_key.clone(),
                    signature: pair.host_key.signature(&proof::host(&channel)),
                    look: None,
                    wallpaper: None,
                    system: None,
                };
                (channel.sender)
                    .send_json(MessageType::HostAuth, &auth)
                    .unwrap();
                channel.receiver.receive().await.unwrap();
                let pin = Some(record.clone());
                (channel.sender)
                    .send_json(MessageType::Accepted, &Accepted { pin })
                    .unwrap();
                let _ = channel.receiver.receive().await;
            };
            let picked = Picked::Known(host_key.clone());
            let opening = async { viewer.authenticate(near, &picked).await.err() };
            assert_eq!(tokio::join!(opening, bad).0, None);
        }
        clean
    }
    for record in &made_up {
        // To a computer, and to a phone, which then opens a second computer.
        assert!(!give(&pair, record, true).await.is_set());
        let phone = give(&pair, record, false).await;
        assert!(!phone.is_set());
        let second = no_pin();
        assert_eq!(pair.open_with_biometric(&second, &phone).await, OPENED);
        assert!(!second.is_set());
        // By PIN there is no door.
        let (key, device_key) = (dismissed(&pair.viewer_key), pair.device_key.clone());
        let person = Person::typing(&["666666"]);
        let typed = pins(quick_record("666666", 0.0));
        let result = pair.open_as(&second, &typed, key, device_key, &person);
        assert_eq!(result.await.1, denied(DenialReason::PinNotSet));
    }
    // The same way in works for a real one.
    let real = record_by(&third, "246810", 0.0);
    for to_host in [true, false] {
        assert_eq!(
            give(&pair, &real, to_host).await.record(),
            Some(real.clone())
        );
    }
}

#[tokio::test]
async fn a_removed_signers_pin_stays_until_a_newer_one_comes() {
    let (mut pair, signer) = (Pair::new(), SoftwareKey::new());
    // It isn't on either list any more.
    pair.is_listed(&[]);
    let storage = stored(Some(record_by(&signer, "246810", 60.0)));
    let old = Arc::new(PinStore::open(storage).unwrap());
    assert_eq!(pair.open(&old, &Person::typing(&["246810"])).await, OPENED);
    for old_is_host in [true, false] {
        let new = no_pin();
        let (host, viewer) = if old_is_host {
            (&old, &new)
        } else {
            (&new, &old)
        };
        assert_eq!(pair.open_with_biometric(host, viewer).await, OPENED);
        assert!(old.is_set() && !new.is_set());
    }
    let newer = pins(record_by(&pair.viewer_key, "135790", 0.0));
    assert_eq!(pair.open_with_biometric(&old, &newer).await, OPENED);
    assert_eq!(old.record(), newer.record());
}

#[test]
fn only_a_newer_pin_that_isnt_from_the_future_is_taken_over() {
    let (signer, own) = (SoftwareKey::new(), SoftwareKey::new());
    let list = listed(&[(&signer, &signer)]);
    let store = pins(record_by(&signer, "246810", 60.0));
    let before = store.record();
    for seconds_ago in [61.0, 3600.0, -310.0, -86_400.0] {
        let other = record_by(&signer, "111111", seconds_ago);
        store.adopt(Some(other), &list, &*own, None).unwrap();
        assert_eq!(store.record(), before, "{seconds_ago}");
    }
    let ahead = record_by(&signer, "111111", -290.0);
    store
        .adopt(Some(ahead.clone()), &list, &*own, None)
        .unwrap();
    assert_eq!(store.record(), Some(ahead));
}

/// Its own record comes back from another device, when the file here was lost.
#[test]
fn a_device_knows_its_own_signature() {
    struct NoKeyYet;
    #[async_trait::async_trait]
    impl SigningKey for NoKeyYet {
        fn public_key(&self) -> Result<Vec<u8>, PlatformError> {
            panic!("this would make one, and ask");
        }
        fn existing_public_key(&self) -> Result<Option<Vec<u8>>, PlatformError> {
            Ok(None)
        }
        async fn sign(&self, _: Vec<u8>, _: SignReason) -> Result<Vec<u8>, PlatformError> {
            panic!("this would ask");
        }
    }
    let own = SoftwareKey::new();
    let record = record_by(&own, "246810", 0.0);
    let store = no_pin();
    let list = no_devices();
    store
        .adopt(Some(record.clone()), &list, &NoKeyYet, None)
        .unwrap();
    assert!(!store.is_set());
    store.adopt(Some(record), &list, &*own, None).unwrap();
    assert!(store.is_set());
}

#[tokio::test]
async fn by_hand_a_pin_goes_from_the_device_that_opens_to_the_computer() {
    let mut pair = Pair::new();
    let other = SoftwareKey::new();
    (pair.devices)
        .trust(&other.public(), "Other".into(), None, None)
        .unwrap();
    let mine = pins(record_by(&pair.viewer_key, "246810", 0.0));
    let computer = no_pin();
    assert_eq!(pair.open_with_biometric(&computer, &mine).await, OPENED);
    assert_eq!(computer.record(), mine.record());

    // The other way it never goes.
    let phone = no_pin();
    for signer in [&pair.host_viewer, &pair.host_key] {
        let computers = pins(record_by(signer, "246810", 0.0));
        assert_eq!(pair.open_with_biometric(&computers, &phone).await, OPENED);
        assert!(!phone.is_set());
    }

    // Nor one that another device paired by hand has signed.
    let (computer, brought) = (no_pin(), pins(record_by(&other, "246810", 0.0)));
    assert_eq!(pair.open_with_biometric(&computer, &brought).await, OPENED);
    assert!(!computer.is_set());

    // With one device from the account, none by hand counts.
    pair.devices = listed(&[(&other, &other)]);
    pair.is_paired();
    assert_eq!(pair.open_with_biometric(&computer, &mine).await, OPENED);
    assert!(!computer.is_set());
}

#[tokio::test]
async fn pairing_by_hand_brings_the_pin_of_the_new_device_only() {
    for on_host in [true, false] {
        let pair = Pair::new();
        pair.hosts.remove(&pair.host_key.public()).unwrap();
        pair.devices.remove(&pair.viewer_key.public()).unwrap();
        let none = no_pin();
        let (host_pin, viewer_pin) = if on_host {
            (
                pins(record_by(&pair.host_viewer, "246810", 0.0)),
                none.clone(),
            )
        } else {
            (
                none.clone(),
                pins(record_by(&pair.viewer_key, "246810", 0.0)),
            )
        };
        let host = HostAuthenticator {
            key: pair.host_key.clone(),
            viewer_key: pair.host_viewer.clone(),
            name: "Air".into(),
            look: None,
            system: None,
            devices: pair.devices.clone(),
            pin: host_pin,
            prompts: Owner::new(PairingAnswer::Allow, Duration::ZERO),
            visits: None,
            timeout: WAIT,
        };
        let viewer = ViewerAuthenticator {
            key: pair.viewer_key.clone(),
            device_key: pair.device_key.clone(),
            name: "Pro".into(),
            hosts: pair.hosts.clone(),
            devices: pair.known.clone(),
            pin: viewer_pin,
            prompts: Person::new(Some(true), []),
            timeout: WAIT,
        };
        let (near, far) = tcp_pair().await;
        let picked = Picked::New(id_of(&pair.host_key.public()));
        let (host, viewer) =
            tokio::join!(host.authenticate(far), viewer.authenticate(near, &picked));
        assert_eq!((host.err(), viewer.err()), OPENED);
        assert_eq!(none.is_set(), !on_host);
    }
}

#[tokio::test]
async fn the_same_pin_set_on_two_computers_meets_at_the_biometric() {
    let mut pair = Pair::new();
    pair.is_listed(&[]);
    let (host, viewer) = (no_pin(), no_pin());
    for (store, key) in [(&host, &pair.host_viewer), (&viewer, &pair.viewer_key)] {
        let change = store.change(&**key).await.unwrap();
        change.finish("246810").unwrap();
        assert_eq!(key.used(), 1, "one question");
    }
    let typing = || Person::typing(&["246810"]);
    let open = async |person: Arc<Person>| {
        let (key, device_key) = (dismissed(&pair.viewer_key), pair.device_key.clone());
        pair.open_as(&host, &viewer, key, device_key, &person).await
    };
    assert_eq!(open(typing()).await.1, Some(Error::PinDiffers));
    assert_eq!(pair.open_with_biometric(&host, &viewer).await, OPENED);
    assert_eq!(host.record(), viewer.record());
    assert_eq!(open(typing()).await, OPENED);
}

/// What an app from before the signatures makes of 246810. The same text is in `PINTests.swift`.
const OLDER: &str = r#"{"salt":"AAECAwQFBgcICQoLDA0ODw==","rounds":1000,"publicKey":"BMQEdPWEpgH4TP10aqdnVD/CQzbhUJU3bfE47EvToC/yXXHra4cvOmV+LLfFys/jRBVHe+Ji1AgnZ5+u85XWvt8=","changed":820000000.25}"#;

/// All that such an app reads.
#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct Older {
    salt: String,
    rounds: i64,
    public_key: String,
    changed: f64,
}

#[test]
fn what_is_no_whole_record_is_none() {
    use serde_json::{Value, json};
    let older: Value = serde_json::from_str(OLDER).unwrap();
    let whole = serde_json::to_value(quick_record("246810", 0.0)).unwrap();
    let with = |field: &str, value: Value| {
        let mut record = whole.clone();
        record[field] = value;
        record
    };
    let mut others = vec![older, json!(null), json!("PIN"), json!([1]), json!({})];
    for (field, value) in whole.as_object().unwrap() {
        let mut without = whole.clone();
        without.as_object_mut().unwrap().remove(field);
        others.push(without);
        others.extend([json!(null), json!({ "of": 2 }), json!("NaN")].map(|bad| with(field, bad)));
        assert!(!value.is_null());
    }
    for other in others {
        // From another device it doesn't end the connection.
        let said = json!({ "pin": other });
        let accepted: Accepted = serde_json::from_value(said).unwrap();
        assert_eq!(accepted.pin, None, "{other}");
        // From the disk, also with the lock of a phone app used up.
        for failures in [0, 5] {
            let storage = Arc::new(Memory::default());
            let state = json!({ "record": other, "failures": failures });
            let bytes = serde_json::to_vec(&state).unwrap();
            storage.save("pin".into(), bytes).unwrap();
            let store = PinStore::open(storage.clone()).unwrap();
            assert!(!store.is_set() && !store.is_locked());
            assert_eq!(store.is_the_pin("246810"), Verdict::Locked);
            assert_eq!(store.check(&[0; 64], b"").unwrap(), Verdict::Locked);
        }
    }
    // Whole, but not as it was signed.
    let mut changed = quick_record("246810", 0.0);
    changed.changed += 1.0;
    assert!(!pins(changed).is_set());
    let accepted: Accepted = serde_json::from_value(json!({ "pin": whole })).unwrap();
    assert_eq!(
        pins(accepted.pin.unwrap()).is_the_pin("246810"),
        Verdict::Right
    );
}

/// By biometric and by hand, whoever has a PIN. Only the PIN may be missing afterwards.
#[tokio::test]
async fn an_app_from_before_the_signatures_opens_and_is_opened() {
    #[derive(serde::Deserialize)]
    struct Said {
        pin: Option<Older>,
    }
    /// Its own words, with its own record in them.
    fn say(message: &impl serde::Serialize, has_pin: bool) -> serde_json::Value {
        let mut message = serde_json::to_value(message).unwrap();
        if has_pin {
            message["pin"] = serde_json::from_str(OLDER).unwrap();
        }
        message
    }
    let every = |bits: u8| (bits & 1 == 0, bits & 2 == 0, bits & 4 == 0);
    for (is_pairing, new_has, old_has) in (0..8).map(every) {
        let own = || {
            if new_has {
                pins(quick_record("111111", 1e8))
            } else {
                no_pin()
            }
        };

        // It opens this one.
        let mut pair = Pair::new();
        pair.is_listed(&[]);
        let pin = own();
        let before = pin.record();
        let host = HostAuthenticator {
            viewer_key: SoftwareKey::new(),
            key: pair.host_key.clone(),
            name: "Air".into(),
            look: None,
            system: None,
            devices: pair.devices.clone(),
            pin: pin.clone(),
            prompts: Owner::new(PairingAnswer::Allow, Duration::ZERO),
            visits: None,
            timeout: WAIT,
        };
        let (near, far) = tcp_pair().await;
        let (key, host_key) = (&pair.viewer_key, pair.host_key.public());
        let older = async {
            let mut channel = Channel::connect(near).await.unwrap();
            channel.receiver.receive().await.unwrap();
            let device_key = Some(pair.device_key.public());
            if is_pairing {
                let (name, key) = ("Pro".into(), key.public());
                let request = PairRequest { name, key };
                let sent = channel.sender.send_json(MessageType::PairRequest, &request);
                sent.unwrap();
                let signature = pair.viewer_key.signature(&proof::pair(&channel, &host_key));
                let confirm = PairConfirm {
                    signature,
                    device_key,
                    pin: None,
                };
                let confirm = say(&confirm, old_has);
                channel
                    .sender
                    .send_json(MessageType::PairConfirm, &confirm)
                    .unwrap();
            } else {
                let signature = key.signature(&proof::unlock(&channel, &host_key));
                let unlock = Unlock {
                    key: key.public(),
                    signature,
                    device_key,
                    pin: None,
                };
                let unlock = say(&unlock, old_has);
                channel
                    .sender
                    .send_json(MessageType::Unlock, &unlock)
                    .unwrap();
            }
            let (kind, payload) = channel.receiver.receive().await.unwrap();
            assert_eq!(kind, MessageType::Accepted);
            serde_json::from_slice::<Said>(&payload).unwrap()
        };
        let (host, said) = tokio::join!(host.authenticate(far), older);
        assert_eq!(host.err(), None);
        assert_eq!(said.pin.is_some(), new_has);
        assert_eq!(pin.record(), before);

        // This one opens it.
        let pin = own();
        let before = pin.record();
        if is_pairing {
            pair.hosts.remove(&host_key).unwrap();
        }
        let viewer = ViewerAuthenticator {
            key: pair.viewer_key.clone(),
            device_key: pair.device_key.clone(),
            name: "Pro".into(),
            hosts: pair.hosts.clone(),
            devices: no_devices(),
            pin: pin.clone(),
            prompts: Person::new(Some(true), []),
            timeout: WAIT,
        };
        let (near, far) = tcp_pair().await;
        let older = async {
            let mut channel = Channel::accept(far).await.unwrap();
            let auth = HostAuth {
                name: "Air".into(),
                key: host_key.clone(),
                signature: pair.host_key.signature(&proof::host(&channel)),
                look: None,
                wallpaper: None,
                system: None,
            };
            channel
                .sender
                .send_json(MessageType::HostAuth, &auth)
                .unwrap();
            if is_pairing {
                channel.receiver.receive().await.unwrap();
            }
            let (_, payload) = channel.receiver.receive().await.unwrap();
            let said: Said = serde_json::from_slice(&payload).unwrap();
            let accepted = say(&Accepted::default(), old_has);
            channel
                .sender
                .send_json(MessageType::Accepted, &accepted)
                .unwrap();
            // Until the other side has read it.
            let _ = channel.receiver.receive().await;
            said
        };
        let picked = match is_pairing {
            true => Picked::New(id_of(&host_key)),
            false => Picked::Known(host_key.clone()),
        };
        let opening = async { viewer.authenticate(near, &picked).await.err() };
        let (error, said) = tokio::join!(opening, older);
        assert_eq!(error, None);
        assert_eq!(said.pin.is_some(), new_has);
        assert_eq!(pin.record(), before);
    }
}

#[tokio::test]
async fn a_pin_open_never_spreads_a_pin() {
    let pair = Pair::new();
    let (old, new) = (
        pins(quick_record("111111", 60.0)),
        pins(quick_record("222222", 0.0)),
    );
    let (before, person) = (old.record(), Person::typing(&["222222"]));
    // The new PIN must not even be proved to a computer that only knows the old one.
    let result = pair
        .open_as(
            &old,
            &new,
            dismissed(&pair.viewer_key),
            pair.device_key.clone(),
            &person,
        )
        .await;
    assert_eq!(result.1, Some(Error::PinDiffers));
    assert!(old.record() == before && person.questions().is_empty());
}

#[test]
fn the_stored_record_cannot_stand_in_for_the_pin() {
    let record = quick_record("246810", 0.0);
    let store = pins(record.clone());
    assert_eq!(
        store
            .check(&record.proof("246811", b"open").unwrap(), b"open")
            .unwrap(),
        Verdict::Wrong { left: 4 }
    );
    assert_eq!(
        store
            .check(&record.proof("246810", b"other").unwrap(), b"open")
            .unwrap(),
        Verdict::Wrong { left: 3 }
    );
    assert_eq!(
        store
            .check(&record.proof("246810", b"open").unwrap(), b"open")
            .unwrap(),
        Verdict::Right
    );
}

/// A fake computer on the network answers "accepted" with its own PIN before anyone compared codes.
#[tokio::test]
async fn a_fake_computer_cannot_plant_a_pin() {
    let (pair, own, fake) = (Pair::new(), no_pin(), SoftwareKey::new());
    let viewer = ViewerAuthenticator {
        key: pair.viewer_key.clone(),
        device_key: pair.device_key.clone(),
        name: "Pro".into(),
        hosts: pair.hosts.clone(),
        devices: no_devices(),
        pin: own.clone(),
        prompts: Person::new(None, []),
        timeout: Duration::from_secs(5),
    };
    let (near, far) = tcp_pair().await;
    let attacker = async {
        let mut channel = Channel::accept(far).await.unwrap();
        let signature = fake.signature(&proof::host(&channel));
        let auth = HostAuth {
            name: "Air".into(),
            key: fake.public(),
            signature,
            look: None,
            wallpaper: None,
            system: None,
        };
        channel
            .sender
            .send_json(MessageType::HostAuth, &auth)
            .unwrap();
        channel.receiver.receive().await.unwrap();
        channel
            .sender
            .send_json(
                MessageType::Accepted,
                &Accepted {
                    pin: Some(quick_record("666666", 0.0)),
                },
            )
            .unwrap();
        let _ = channel.receiver.receive().await;
    };
    let picked = Picked::New(id_of(&fake.public()));
    let (viewer, ()) = tokio::join!(viewer.authenticate(near, &picked), attacker);
    assert!(matches!(viewer.err(), Some(Error::Broken { .. })));
    assert!(
        !own.is_set() && pair.hosts.peer(&fake.public()).is_none() && pair.viewer_key.used() == 0
    );
}

/// The owner may remove it from another device while someone types.
#[tokio::test]
async fn a_device_removed_while_it_types_stays_out() {
    struct Typing(Arc<PeerStore>, Vec<u8>);
    #[async_trait::async_trait]
    impl ViewerPrompts for Typing {
        async fn ask_pin(&self, _: String, _: PinQuestion) -> Result<PinAnswer, PlatformError> {
            self.0.remove(&self.1).unwrap();
            Ok(PinAnswer::Pin {
                digits: "246810".into(),
            })
        }
        async fn confirm_code(&self, _: String, _: String) -> Result<bool, PlatformError> {
            Ok(false)
        }
    }
    let pair = Pair::new();
    let pin = pins(quick_record("246810", 0.0));
    let host = HostAuthenticator {
        viewer_key: SoftwareKey::new(),
        key: pair.host_key.clone(),
        name: "Air".into(),
        look: None,
        system: None,
        devices: pair.devices.clone(),
        pin: pin.clone(),
        prompts: Owner::new(PairingAnswer::Closed, Duration::ZERO),
        visits: None,
        timeout: WAIT,
    };
    let viewer = ViewerAuthenticator {
        key: dismissed(&pair.viewer_key),
        device_key: pair.device_key.clone(),
        name: "Pro".into(),
        hosts: pair.hosts.clone(),
        devices: no_devices(),
        pin,
        prompts: Arc::new(Typing(pair.devices.clone(), pair.viewer_key.public())),
        timeout: WAIT,
    };
    let (near, far) = tcp_pair().await;
    let picked = Picked::Known(pair.host_key.public());
    let (host, viewer) = tokio::join!(host.authenticate(far), viewer.authenticate(near, &picked));
    let reason = DenialReason::UnknownDevice;
    assert_eq!(host.err(), Some(Error::Denied { reason }));
    assert_eq!(viewer.err(), Some(Error::Denied { reason }));
}

// The lock of the app on a phone, where no computer has to be near.

#[test]
fn on_the_phone_only_the_right_pin_is_right() {
    let store = pins(quick_record("246810", 0.0));
    assert_eq!(store.is_the_pin("246811"), Verdict::Wrong { left: 4 });
    assert_eq!(store.is_the_pin("246810"), Verdict::Right);
    assert_eq!(store.is_the_pin("000000"), Verdict::Wrong { left: 4 });
    assert_eq!(no_pin().is_the_pin("246810"), Verdict::Locked);
}

#[test]
fn five_wrong_pins_on_the_phone_turn_it_off_until_the_owner_was_there() {
    let storage = stored(Some(quick_record("246810", 0.0)));
    let store = PinStore::open(storage.clone()).unwrap();
    for left in [4, 3, 2, 1] {
        assert_eq!(store.is_the_pin("000000"), Verdict::Wrong { left });
    }
    // Quitting the app in between wins nothing.
    let reopened = PinStore::open(storage.clone()).unwrap();
    assert_eq!(reopened.is_the_pin("000000"), Verdict::Locked);
    assert_eq!(reopened.is_the_pin("246810"), Verdict::Locked);
    let again = PinStore::open(storage).unwrap();
    assert_eq!(again.is_the_pin("246810"), Verdict::Locked);
    again.forgive().unwrap();
    assert_eq!(again.is_the_pin("246810"), Verdict::Right);
}

/// Also when it is the right one.
#[test]
fn a_try_on_the_phone_that_cannot_be_counted_is_a_no() {
    let storage = Full::with(&quick_record("246810", 0.0));
    let store = PinStore::open(storage.clone()).unwrap();
    storage.1.store(true, Ordering::SeqCst);
    assert_eq!(store.is_the_pin("246810"), Verdict::Wrong { left: 5 });
    storage.1.store(false, Ordering::SeqCst);
    assert_eq!(store.is_the_pin("246810"), Verdict::Right);
}
