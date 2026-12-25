//! The same cases as `AuthenticationTests` in Swift, over real TCP.

mod support;

use std::{
    sync::{Arc, Mutex, atomic::Ordering},
    time::{Duration, Instant},
};

use support::*;
use tiptop_engine::{message::*, *};
use tokio::{
    io::AsyncWriteExt,
    net::{TcpListener, TcpStream},
};

struct Meeting {
    host_key: Arc<SoftwareKey>,
    viewer_key: Arc<SoftwareKey>,
    host: HostAuthenticator,
    viewer: ViewerAuthenticator,
}

const WAIT: Duration = Duration::from_secs(30);

impl Meeting {
    /// Two strangers. The owner lets anyone pair, and the codes always match.
    fn strangers() -> Self {
        let (host_key, viewer_key) = (SoftwareKey::new(), SoftwareKey::new());
        Self {
            host: HostAuthenticator {
                key: host_key.clone(),
                name: "Air".into(),
                look: None,
                system: None,
                devices: no_devices(),
                pin: no_pin(),
                prompts: Owner::new(PairingAnswer::Allow, Duration::ZERO),
                visits: None,
                timeout: WAIT,
            },
            viewer: ViewerAuthenticator {
                key: viewer_key.clone(),
                device_key: SoftwareKey::new(),
                name: "Pro".into(),
                hosts: no_devices(),
                pin: no_pin(),
                prompts: Person::new(Some(true), []),
                timeout: WAIT,
            },
            host_key,
            viewer_key,
        }
    }

    fn paired() -> Self {
        let meeting = Self::strangers();
        meeting
            .host
            .devices
            .trust(&meeting.viewer_key.public(), "Pro".into(), None, None)
            .unwrap();
        meeting
            .viewer
            .hosts
            .trust(&meeting.host_key.public(), "Air".into(), None, None)
            .unwrap();
        meeting
    }

    async fn meet(&self, expected: Option<Vec<u8>>) -> (Result<Peer, Error>, Result<Peer, Error>) {
        let (near, far) = tcp_pair().await;
        let (host, viewer) = tokio::join!(
            self.host.authenticate(far),
            self.viewer.authenticate(near, expected.as_deref())
        );
        (
            host.map(|opened| opened.peer),
            viewer.map(|opened| opened.peer),
        )
    }

    /// What the viewer knows about the host.
    fn known_system(&self) -> Option<HostSystem> {
        let host = self.viewer.hosts.peer(&self.host_key.public());
        host.unwrap().system
    }

    async fn open(&self) -> (Result<Peer, Error>, Result<Peer, Error>) {
        self.meet(Some(self.host_key.public())).await
    }
}

async fn tcp_pair() -> (TcpStream, TcpStream) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let (near, far) = tokio::join!(tcp::connect("127.0.0.1", port), listener.accept());
    let far = far.unwrap().0;
    tcp::prepare(&far).unwrap();
    (near.unwrap(), far)
}

fn denied<T>(reason: DenialReason) -> Result<T, Error> {
    Err(Error::Denied { reason })
}

#[tokio::test]
async fn pairing_shows_the_same_code_and_remembers_both_sides() {
    let mut meeting = Meeting::strangers();
    let (owner, person) = (
        Owner::new(PairingAnswer::Allow, Duration::from_millis(50)),
        Person::new(Some(true), []),
    );
    (meeting.host.prompts, meeting.viewer.prompts) = (owner.clone(), person.clone());
    meeting.host.look = Some("laptop-pro".into());
    meeting.host.system = Some(HostSystem::Linux);
    let (host, viewer) = meeting.meet(None).await;
    assert_eq!(host.unwrap().name, "Pro");
    assert_eq!(viewer.unwrap().name, "Air");
    let codes = [
        owner.codes.lock().unwrap().clone(),
        person.codes.lock().unwrap().clone(),
    ]
    .concat();
    assert!(
        codes.len() == 2 && codes[0] == codes[1] && codes[0].len() == 6,
        "{codes:?}"
    );
    let device = meeting
        .host
        .devices
        .peer(&meeting.viewer_key.public())
        .unwrap();
    assert_eq!(
        device.device_key,
        Some(meeting.viewer.device_key.public_key().unwrap())
    );
    assert_eq!(
        meeting
            .viewer
            .hosts
            .peer(&meeting.host_key.public())
            .unwrap()
            .look
            .as_deref(),
        Some("laptop-pro")
    );
    assert_eq!(meeting.known_system(), Some(HostSystem::Linux));
    // From now on it opens without pairing.
    meeting.host.prompts = Owner::new(PairingAnswer::Closed, Duration::ZERO);
    let (host, viewer) = meeting.open().await;
    assert!(host.is_ok() && viewer.is_ok());
}

#[tokio::test]
async fn every_open_notes_the_system_and_nothing_depends_on_it() {
    let mut meeting = Meeting::paired();
    for system in [Some(HostSystem::Windows), Some(HostSystem::Mac), None] {
        meeting.host.system = system;
        let (host, viewer) = meeting.open().await;
        assert!(host.is_ok());
        assert_eq!(viewer.unwrap().system, system);
        assert_eq!(meeting.known_system(), system);
    }
    // Another computer in its place changes nothing.
    let known = meeting.host_key.public();
    meeting.host.system = Some(HostSystem::Mac);
    meeting.host.key = SoftwareKey::new();
    let (_, viewer) = meeting.meet(Some(known)).await;
    assert_eq!(viewer, Err(Error::HostChanged));
    assert_eq!(meeting.known_system(), None);
    assert_eq!(meeting.viewer.hosts.all().len(), 1);
}

/// Whatever it says there, the rest of the message counts.
#[test]
fn any_other_system_counts_as_missing() {
    let read = |system: &str| {
        let text = format!(r#"{{"name":"Air","key":"AQ==","signature":"AQ=="{system}}}"#);
        serde_json::from_str::<HostAuth>(&text).unwrap().system
    };
    assert_eq!(read(r#","system":"mac""#), Some(HostSystem::Mac));
    assert_eq!(read(r#","system":"windows""#), Some(HostSystem::Windows));
    assert_eq!(read(r#","system":"linux""#), Some(HostSystem::Linux));
    assert_eq!(read(""), None);
    for other in [
        "\"Mac\"",
        "\"mac \"",
        "\"beos\"",
        "\"\"",
        "null",
        "1",
        "true",
        "[\"mac\"]",
        "{\"mac\":null}",
    ] {
        assert_eq!(read(&format!(",\"system\":{other}")), None, "{other}");
    }
}

#[tokio::test]
async fn every_open_asks_for_a_fresh_signature() {
    let meeting = Meeting::paired();
    for attempt in 1..=3 {
        let (host, viewer) = meeting.open().await;
        assert!(host.is_ok() && viewer.is_ok());
        assert_eq!(meeting.viewer_key.used(), attempt);
    }
}

#[tokio::test]
async fn cancelling_the_fingerprint_opens_nothing() {
    let mut meeting = Meeting::paired();
    meeting.viewer.key = dismissed(&meeting.viewer_key);
    let (host, viewer) = meeting.open().await;
    assert_eq!(host, Err(Error::Closed));
    assert_eq!(viewer, Err(Error::Cancelled));
}

#[tokio::test]
async fn knowing_the_public_key_is_not_enough() {
    let mut meeting = Meeting::paired();
    let own = SoftwareKey::new();
    meeting.viewer.key = Arc::new(FakeKey(
        meeting.viewer_key.public(),
        move |message: Vec<u8>| Ok(own.signature(&message)),
    ));
    let (host, viewer) = meeting.open().await;
    assert_eq!(host, denied(DenialReason::BadSignature));
    assert_eq!(viewer, denied(DenialReason::BadSignature));
}

#[tokio::test]
async fn a_recorded_unlock_cannot_be_replayed() {
    let mut meeting = Meeting::paired();
    let (key, recorded) = (meeting.viewer_key.clone(), Arc::new(Mutex::new(Vec::new())));
    let tape = recorded.clone();
    meeting.viewer.key = Arc::new(FakeKey(key.public(), move |message: Vec<u8>| {
        *tape.lock().unwrap() = key.signature(&message);
        Ok(tape.lock().unwrap().clone())
    }));
    assert!(meeting.open().await.0.is_ok());
    let signature = recorded.lock().unwrap().clone();
    meeting.viewer.key = Arc::new(FakeKey(meeting.viewer_key.public(), move |_| {
        Ok(signature.clone())
    }));
    assert_eq!(meeting.open().await.0, denied(DenialReason::BadSignature));
}

#[tokio::test]
async fn removed_device_is_refused() {
    let meeting = Meeting::paired();
    meeting
        .host
        .devices
        .remove(&meeting.viewer_key.public())
        .unwrap();
    let (host, viewer) = meeting.open().await;
    assert_eq!(host, denied(DenialReason::UnknownDevice));
    assert_eq!(viewer, denied(DenialReason::UnknownDevice));
}

#[tokio::test]
async fn strangers_cannot_pair_unless_pairing_is_open() {
    let mut meeting = Meeting::strangers();
    meeting.host.prompts = Owner::new(PairingAnswer::Closed, Duration::ZERO);
    // The viewer never answers its dialog: the refusal alone must end the attempt.
    meeting.viewer.prompts = Person::new(None, []);
    let (host, viewer) = meeting.meet(None).await;
    assert_eq!(host, denied(DenialReason::PairingClosed));
    assert_eq!(viewer, denied(DenialReason::PairingClosed));
    assert!(meeting.host.devices.all().is_empty() && meeting.viewer.hosts.all().is_empty());
}

#[tokio::test]
async fn pairing_needs_both_sides() {
    let mut meeting = Meeting::strangers();
    meeting.host.prompts = Owner::new(PairingAnswer::Decline, Duration::ZERO);
    assert_eq!(meeting.meet(None).await.1, denied(DenialReason::Declined));

    // The code didn't match on the viewer, so the host's open dialog must be dismissed too.
    let owner = Owner::new(PairingAnswer::Allow, Duration::from_secs(60));
    meeting.host.prompts = owner.clone();
    let mut person = Person::new(Some(false), []);
    Arc::get_mut(&mut person).unwrap().thinks_for = Duration::from_millis(100);
    meeting.viewer.prompts = person;
    let (host, viewer) = meeting.meet(None).await;
    assert_eq!(host, Err(Error::Closed));
    assert_eq!(viewer, Err(Error::CodeRejected));
    assert_eq!(owner.taken_away.load(Ordering::SeqCst), 1);
    assert!(meeting.host.devices.all().is_empty() && meeting.viewer.hosts.all().is_empty());
}

#[tokio::test]
async fn a_different_computer_under_the_same_name_is_refused_before_any_fingerprint() {
    let mut meeting = Meeting::paired();
    meeting.host.key = SoftwareKey::new();
    let (host, viewer) = meeting.open().await;
    assert_eq!(host, Err(Error::Closed));
    assert_eq!(viewer, Err(Error::HostChanged));
    assert_eq!(meeting.viewer_key.used(), 0);
}

#[tokio::test]
async fn a_host_that_cannot_prove_its_key_is_refused_before_any_fingerprint() {
    let mut meeting = Meeting::paired();
    let own = SoftwareKey::new();
    meeting.host.key = Arc::new(FakeKey(
        meeting.host_key.public(),
        move |message: Vec<u8>| Ok(own.signature(&message)),
    ));
    assert_eq!(meeting.open().await.1, Err(Error::HostNotGenuine));
    assert_eq!(meeting.viewer_key.used(), 0);
}

#[tokio::test]
async fn someone_in_the_middle_gets_different_codes() {
    let ((viewer_end, evil_host_end), (evil_viewer_end, host_end)) =
        (tcp_pair().await, tcp_pair().await);
    let (viewer, _evil, _twin, host) = tokio::try_join!(
        Channel::connect(viewer_end),
        Channel::accept(evil_host_end),
        Channel::connect(evil_viewer_end),
        Channel::accept(host_end)
    )
    .unwrap();
    assert_ne!(viewer.transcript(), host.transcript());
    assert_ne!(viewer.code(), host.code()); // 1 in a million flake, by design
}

#[tokio::test]
async fn silent_strangers_are_disconnected() {
    let mut meeting = Meeting::strangers();
    meeting.host.timeout = Duration::from_millis(200);
    let (_near, far) = tcp_pair().await;
    let started = Instant::now();
    assert_eq!(
        meeting.host.authenticate(far).await.err(),
        Some(Error::TimedOut)
    );
    assert!(started.elapsed() < Duration::from_secs(3));
}

/// Such as a program that hangs: the system still accepts connections for it.
#[tokio::test(start_paused = true)]
async fn a_computer_that_accepts_and_says_nothing_is_given_up() {
    for shakes_hands in [false, true] {
        let meeting = Meeting::paired();
        let (near, far) = tokio::io::duplex(1 << 16);
        let silent = async {
            if shakes_hands {
                let _channel = Channel::accept(far).await.unwrap();
                std::future::pending::<()>().await;
            } else {
                let _open = far;
                std::future::pending::<()>().await;
            }
        };
        let started = tokio::time::Instant::now();
        let result = tokio::select! {
            result = meeting.viewer.authenticate(near, None) => result.err(),
            () = silent => None,
        };
        assert_eq!(result, Some(Error::TimedOut));
        assert!((15..=16).contains(&started.elapsed().as_secs()));
    }
}

#[tokio::test]
async fn allowing_after_the_time_is_up_adds_nobody() {
    let mut meeting = Meeting::strangers();
    let owner = Owner::new(PairingAnswer::Allow, Duration::from_secs(3));
    meeting.host.prompts = owner.clone();
    meeting.host.timeout = Duration::from_millis(400);
    let (host, viewer) = meeting.meet(None).await;
    assert_eq!(host, Err(Error::TimedOut));
    assert!(
        viewer.is_err()
            && meeting.host.devices.all().is_empty()
            && meeting.viewer.hosts.all().is_empty()
    );
    assert_eq!(owner.taken_away.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn cancelling_the_viewer_takes_everything_away() {
    struct Stuck(Vec<u8>, Arc<std::sync::atomic::AtomicUsize>);
    #[async_trait::async_trait]
    impl SigningKey for Stuck {
        fn public_key(&self) -> Result<Vec<u8>, PlatformError> {
            Ok(self.0.clone())
        }
        async fn sign(&self, _: Vec<u8>, _: SignReason) -> Result<Vec<u8>, PlatformError> {
            struct Prompt(Arc<std::sync::atomic::AtomicUsize>);
            impl Drop for Prompt {
                fn drop(&mut self) {
                    self.0.fetch_add(1, Ordering::SeqCst);
                }
            }
            let _prompt = Prompt(self.1.clone());
            std::future::pending().await
        }
    }
    let mut meeting = Meeting::paired();
    let dismissed = Arc::default();
    meeting.viewer.key = Arc::new(Stuck(meeting.viewer_key.public(), Arc::clone(&dismissed)));
    let (near, far) = tcp_pair().await;
    let viewer = tokio::time::timeout(
        Duration::from_millis(200),
        meeting.viewer.authenticate(near, None),
    );
    let (host, viewer) = tokio::join!(meeting.host.authenticate(far), viewer);
    assert!(viewer.is_err() && host.is_err());
    assert_eq!(dismissed.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn nothing_but_the_expected_messages_gets_through_before_opening() {
    for kind in [
        MessageType::Pointer,
        MessageType::Key,
        MessageType::Ping,
        MessageType::PairConfirm,
        MessageType::PinProof,
    ] {
        let meeting = Meeting::paired();
        let (near, far) = tcp_pair().await;
        let stranger = async {
            let channel = Channel::connect(near).await.unwrap();
            channel.sender.send(kind, b"{}").unwrap();
            channel
        };
        let (host, _channel) = tokio::join!(meeting.host.authenticate(far), stranger);
        assert!(matches!(host.err(), Some(Error::Broken { .. })), "{kind:?}");
    }
}

#[tokio::test]
async fn tampered_and_oversized_frames_are_rejected() {
    // Someone on the network adds bytes of their own after a good message.
    for (extra, why) in [
        ([&[0, 0, 0, 20][..], &[7; 20]].concat(), "tampered frame"),
        (vec![0x7f, 0xff, 0xff, 0xff], "frame too large"),
        (vec![0, 1, 0, 1], "frame too large"),
        (vec![0, 0, 0, 16], "empty frame"),
    ] {
        let ((near, middle_far), (middle_near, far)) = (tcp_pair().await, tcp_pair().await);
        let (mut from_viewer, mut to_viewer) = middle_far.into_split();
        let (mut from_host, mut to_host) = middle_near.into_split();
        tokio::spawn(async move { tokio::io::copy(&mut from_host, &mut to_viewer).await });
        tokio::spawn(async move {
            // Hello, reveal, and one frame with "hi".
            for size in [37, 64, 4 + 1 + 2 + 16] {
                let mut good = vec![0; size];
                tokio::io::AsyncReadExt::read_exact(&mut from_viewer, &mut good)
                    .await
                    .unwrap();
                to_host.write_all(&good).await.unwrap();
            }
            to_host.write_all(&extra).await.unwrap();
            std::future::pending::<()>().await;
        });
        let (viewer, host) =
            tokio::try_join!(Channel::connect(near), Channel::accept(far)).unwrap();
        let mut host = host;
        viewer.sender.send(MessageType::Ping, b"hi").unwrap();
        let (kind, payload) = host.receiver.receive().await.unwrap();
        assert_eq!((kind, &payload[..]), (MessageType::Ping, &b"hi"[..]));
        assert_eq!(
            host.receiver.receive().await.err(),
            Some(Error::Broken { why: why.into() })
        );
        assert_eq!(host.receiver.receive().await.err(), Some(Error::Closed));
    }
}

#[tokio::test]
async fn large_frames_need_permission() {
    let (near, far) = tcp_pair().await;
    let (viewer, mut host) =
        tokio::try_join!(Channel::connect(near), Channel::accept(far)).unwrap();
    let largest = 64 * 1024 - 17;
    viewer
        .sender
        .send(MessageType::Ping, &vec![1; largest])
        .unwrap();
    assert_eq!(host.receiver.receive().await.unwrap().1.len(), largest);
    host.allow_large_frames();
    viewer
        .sender
        .send(MessageType::Ping, &vec![2; 5_000_000])
        .unwrap();
    assert_eq!(host.receiver.receive().await.unwrap().1, vec![2; 5_000_000]);
    assert!(
        viewer
            .sender
            .send(MessageType::Ping, &vec![0; 32 * 1024 * 1024])
            .is_err()
    );
}

/// The owner may remove it from another device while someone holds their finger on the sensor.
#[tokio::test]
async fn a_computer_removed_while_it_is_opened_stays_closed() {
    let mut meeting = Meeting::paired();
    let (hosts, host) = (meeting.viewer.hosts.clone(), meeting.host_key.public());
    let person = meeting.viewer_key.clone();
    meeting.viewer.key = Arc::new(FakeKey(person.public(), move |message: Vec<u8>| {
        hosts.remove(&host).unwrap();
        Ok(person.signature(&message))
    }));
    let (_, viewer) = meeting.open().await;
    assert_eq!(viewer, Err(Error::HostChanged));
}
