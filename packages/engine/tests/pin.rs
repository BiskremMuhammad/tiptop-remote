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
    viewer_key: Arc<SoftwareKey>,
    device_key: Arc<SoftwareKey>,
    devices: Arc<PeerStore>,
    hosts: Arc<PeerStore>,
}

impl Pair {
    fn new() -> Self {
        let pair = Self {
            host_key: SoftwareKey::new(),
            viewer_key: SoftwareKey::new(),
            device_key: SoftwareKey::new(),
            devices: no_devices(),
            hosts: no_devices(),
        };
        pair.devices
            .trust(
                &pair.viewer_key.public(),
                "Pro".into(),
                Some(pair.device_key.public()),
                None,
            )
            .unwrap();
        pair.hosts
            .trust(&pair.host_key.public(), "Air".into(), None, None)
            .unwrap();
        pair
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
    let store = no_pin();
    store.adopt(other.record()).unwrap();
    store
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
    let storage = Arc::new(Memory::default());
    let store = PinStore::open(storage.clone()).unwrap();
    store.adopt(Some(quick_record("246810", 0.0))).unwrap();
    for left in [4, 3, 2, 1] {
        assert_eq!(store.check(&[0; 32], b"").unwrap(), Verdict::Wrong { left });
    }
    let reopened = PinStore::open(storage.clone()).unwrap();
    assert_eq!(reopened.check(&[0; 32], b"").unwrap(), Verdict::Locked);
    assert!(reopened.is_locked());
    storage.save("pin".into(), b"damaged".to_vec()).unwrap();
    assert!(PinStore::open(storage).is_err());
}

struct Full(Memory, std::sync::atomic::AtomicBool);
impl Full {
    /// Has room until its switch is on.
    fn new() -> Arc<Self> {
        Arc::new(Self(Memory::default(), false.into()))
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
    let storage = Full::new();
    let (store, record) = (
        PinStore::open(storage.clone()).unwrap(),
        quick_record("246810", 0.0),
    );
    store.adopt(Some(record.clone())).unwrap();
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

#[tokio::test]
async fn a_biometric_open_spreads_the_newest_pin_both_ways() {
    let pair = Pair::new();
    let (old, new, empty) = (
        pins(quick_record("111111", 60.0)),
        pins(quick_record("222222", 0.0)),
        no_pin(),
    );
    assert_eq!(pair.open_with_biometric(&old, &new).await, OPENED);
    assert_eq!(old.record(), new.record());
    assert_eq!(pair.open_with_biometric(&old, &empty).await, OPENED);
    assert_eq!(empty.record(), new.record());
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

#[test]
fn a_new_pin_beats_one_from_a_clock_that_runs_ahead() {
    let (store, ahead) = (no_pin(), quick_record("111111", -200.0));
    store.adopt(Some(ahead.clone())).unwrap();
    store.set("246810").unwrap();
    let mine = store.record();
    store.adopt(Some(ahead.clone())).unwrap();
    assert!(store.record() == mine && mine != Some(ahead));
    store.adopt(Some(quick_record("111111", -3600.0))).unwrap();
    assert_eq!(store.record(), mine);
    assert!(store.set("12345").is_err());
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
    let storage = Arc::new(Memory::default());
    let store = PinStore::open(storage.clone()).unwrap();
    store.adopt(Some(quick_record("246810", 0.0))).unwrap();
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
    let storage = Full::new();
    let store = PinStore::open(storage.clone()).unwrap();
    store.adopt(Some(quick_record("246810", 0.0))).unwrap();
    storage.1.store(true, Ordering::SeqCst);
    assert_eq!(store.is_the_pin("246810"), Verdict::Wrong { left: 5 });
    storage.1.store(false, Ordering::SeqCst);
    assert_eq!(store.is_the_pin("246810"), Verdict::Right);
}
