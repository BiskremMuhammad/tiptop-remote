//! Being opened, as an app sees it: listening, pairing, one viewer at a time, and strangers who can't lock the owner out.

mod support;

use std::{
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU16, AtomicUsize, Ordering},
    },
    time::Duration,
};

use support::*;
use tiptop_engine::{message::DenialReason, *};
use tokio::{
    io::{AsyncReadExt, DuplexStream, duplex},
    net::TcpStream,
    time::timeout,
};

/// Its screen counts up.
#[derive(Default)]
struct Pretend {
    changes: AtomicUsize,
    /// What it was last told, and 0 for off.
    port: AtomicU16,
    is_chosen: AtomicBool,
    has_relay: AtomicBool,
    shown: Mutex<Vec<String>>,
}

#[async_trait::async_trait]
impl HostPlatform for Pretend {
    fn changed(&self) {
        self.changes.fetch_add(1, Ordering::SeqCst);
    }
    fn chosen(&self, on: bool) {
        self.is_chosen.store(on, Ordering::SeqCst);
    }
    fn has_relay(&self) -> bool {
        self.has_relay.load(Ordering::SeqCst)
    }
    fn listening(&self, port: Option<u16>) {
        self.port.store(port.unwrap_or(0), Ordering::SeqCst);
    }
    async fn show(&self, session: HostSession) {
        let name = session.viewer.name.clone();
        self.shown.lock().unwrap().push(name);
        show_numbers(session).await;
    }
}

struct Computer {
    hosting: Hosting,
    platform: Arc<Pretend>,
    devices: Arc<PeerStore>,
}

impl Computer {
    fn new() -> Self {
        let (platform, devices) = (Arc::new(Pretend::default()), no_devices());
        let hosting = Hosting::new(HostSetup {
            key: SoftwareKey::new(),
            name: "Office".into(),
            look: Some("tower-classic".into()),
            devices: devices.clone(),
            pin: no_pin(),
            platform: platform.clone(),
        });
        hosting.start(0);
        Self {
            hosting,
            platform,
            devices,
        }
    }

    fn port(&self) -> u16 {
        self.hosting.port().expect("it listens")
    }

    async fn is_open(&self, viewer: &ViewerAuthenticator) -> Result<ViewerSession, Error> {
        let stream = tcp::connect("127.0.0.1", self.port()).await?;
        let opened = viewer.authenticate(stream, None).await?;
        Ok(ViewerSession::start(opened, Arc::new(Quiet)))
    }

    /// The owner lets this one in.
    async fn pair(&self, viewer: &ViewerAuthenticator) -> ViewerSession {
        self.hosting.open_pairing();
        let allow = async {
            until("it asks", || self.hosting.state().request.is_some()).await;
            let (name, code) = self.hosting.state().request.unwrap();
            assert_eq!(name, viewer.name);
            self.hosting.answer(&code, PairingAnswer::Allow);
        };
        let (session, ()) = tokio::join!(self.is_open(viewer), allow);
        session.unwrap()
    }
}

fn device(name: &str) -> ViewerAuthenticator {
    ViewerAuthenticator {
        key: SoftwareKey::new(),
        device_key: SoftwareKey::new(),
        name: name.into(),
        hosts: no_devices(),
        pin: no_pin(),
        prompts: Person::new(Some(true), []),
        timeout: Duration::from_secs(30),
    }
}

async fn until(what: &str, check: impl Fn() -> bool) {
    let waiting = async {
        while !check() {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    };
    let result = timeout(Duration::from_secs(30), waiting).await;
    assert!(result.is_ok(), "never happened: {what}");
}

async fn is_over(session: &ViewerSession) -> bool {
    let end = async { while session.next_picture().await.is_some() {} };
    timeout(Duration::from_secs(30), end).await.is_ok()
}

/// Whether the other side hung up. It says its first word to everyone, so that comes before.
async fn is_sent_away(stream: &mut (impl tokio::io::AsyncRead + Unpin)) -> bool {
    let end = async { while let Ok(1..) = stream.read(&mut [0; 4096]).await {} };
    timeout(Duration::from_millis(1500), end).await.is_ok()
}

#[tokio::test(flavor = "multi_thread")]
async fn only_devices_the_owner_allowed_see_this_screen() {
    let office = Computer::new();
    assert_eq!(office.platform.port.load(Ordering::SeqCst), office.port());
    let (laptop, phone) = (device("Laptop"), device("Phone"));
    // Nobody opened pairing.
    let closed = DenialReason::PairingClosed;
    let refused = office.is_open(&laptop).await.err();
    assert_eq!(refused, Some(Error::Denied { reason: closed }));
    assert!(office.platform.shown.lock().unwrap().is_empty());

    let first = office.pair(&laptop).await;
    assert!(first.next_picture().await.unwrap().is_keyframe);
    let state = office.hosting.state();
    assert!(!state.is_pairing && state.request.is_none());
    assert_eq!(state.viewer.as_deref(), Some("Laptop"));
    // Allowing one doesn't allow the next.
    let refused = office.is_open(&phone).await.err();
    assert_eq!(refused, Some(Error::Denied { reason: closed }));

    // The newest wins, also over itself.
    let second = office.pair(&phone).await;
    assert!(is_over(&first).await);
    assert!(second.next_picture().await.is_some());
    assert_eq!(office.hosting.state().viewer.as_deref(), Some("Phone"));

    // Removed, for example by the account: gone at once, and it can't come back.
    let seen = office.platform.changes.load(Ordering::SeqCst);
    let key = phone.key.public_key().unwrap();
    office.devices.remove(&key).unwrap();
    assert!(is_over(&second).await);
    until("the app hears", || office.hosting.state().viewer.is_none()).await;
    assert!(office.platform.changes.load(Ordering::SeqCst) > seen);
    assert!(office.is_open(&phone).await.is_err());

    let third = office.is_open(&laptop).await.unwrap();
    assert!(third.next_picture().await.is_some());
    let port = office.port();
    office.hosting.stop();
    assert!(is_over(&third).await);
    assert!(!office.hosting.state().is_on);
    assert_eq!(office.platform.port.load(Ordering::SeqCst), 0);
    assert!(TcpStream::connect(("127.0.0.1", port)).await.is_err());
    // And on again, in the same place.
    office.hosting.start(port);
    assert_eq!(office.hosting.port(), Some(port));
    assert!(office.is_open(&laptop).await.is_ok());
}

/// Another program has the port, and maybe nobody sits here. The relay goes on, and it listens as soon as it can.
#[tokio::test(start_paused = true)]
async fn a_taken_port_is_tried_again_and_the_relay_goes_on() {
    let (other, office) = (Computer::new(), Computer::new());
    office.hosting.stop();
    assert!(!office.platform.is_chosen.load(Ordering::SeqCst));
    office.platform.has_relay.store(true, Ordering::SeqCst);
    let port = other.port();
    office.hosting.start(port);
    assert!(office.platform.is_chosen.load(Ordering::SeqCst));
    let state = office.hosting.state();
    assert!(state.is_on && state.problem.unwrap().starts_with("Only over the internet"));
    assert_eq!(office.platform.port.load(Ordering::SeqCst), 0);
    // It is let in like over the network.
    let (near, far) = duplex(1 << 16);
    office.hosting.welcome(far, "relay".into());
    assert!(!is_sent_away(&mut { near }).await);

    // A short break changes nothing, a longer one does.
    office.platform.has_relay.store(false, Ordering::SeqCst);
    tokio::time::sleep(Duration::from_secs(1)).await;
    assert!(office.hosting.state().is_on);
    let changes = office.platform.changes.load(Ordering::SeqCst);
    tokio::time::sleep(Duration::from_secs(4)).await;
    let state = office.hosting.state();
    assert!(!state.is_on && state.problem.unwrap().starts_with("Couldn't start"));
    assert!(office.platform.changes.load(Ordering::SeqCst) > changes);

    other.hosting.stop();
    tokio::time::sleep(Duration::from_secs(62)).await;
    let state = office.hosting.state();
    assert!(state.is_on && state.problem.is_none());
    assert_eq!(office.hosting.port(), Some(port));
    assert_eq!(office.platform.port.load(Ordering::SeqCst), port);

    // Turned off, nothing tries any more.
    office.hosting.stop();
    other.hosting.start(port);
    office.hosting.start(port);
    office.hosting.stop();
    assert_eq!(office.hosting.state().problem, None);
    other.hosting.stop();
    tokio::time::sleep(Duration::from_secs(120)).await;
    assert_eq!(office.hosting.port(), None);
    assert_eq!(office.platform.port.load(Ordering::SeqCst), 0);
}

/// Whoever connects without proving anything can only take places from others who don't either.
#[tokio::test(flavor = "multi_thread")]
async fn strangers_cant_lock_the_owner_out() {
    let office = Computer::new();
    let laptop = device("Laptop");
    drop(office.pair(&laptop).await);

    // From one address over the network.
    let mut idle = vec![];
    for _ in 0..4 {
        idle.push(tcp::connect("127.0.0.1", office.port()).await.unwrap());
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert!(is_sent_away(&mut idle[0]).await, "the oldest gives way");
    for stream in &mut idle[1..] {
        assert!(!is_sent_away(stream).await);
    }
    assert!(office.is_open(&laptop).await.is_ok());

    // From many addresses.
    let office = Computer::new();
    let mut idle: Vec<DuplexStream> = vec![];
    for number in 0..17 {
        let (near, far) = duplex(4096);
        office.hosting.welcome(far, format!("10.0.0.{number}"));
        idle.push(near);
    }
    assert!(is_sent_away(&mut idle[0]).await);
    assert!(!is_sent_away(&mut idle[1]).await && !is_sent_away(&mut idle[16]).await);

    // One machine with many addresses only gets in its own way.
    let office = Computer::new();
    let mut idle: Vec<DuplexStream> = vec![];
    for number in 0..18 {
        let (near, far) = duplex(4096);
        let address = match number {
            0 => "192.168.1.20".into(),
            1 => "::ffff:192.168.1.21".into(),
            _ => format!("2001:db8::{number:x}"),
        };
        office.hosting.welcome(far, address);
        idle.push(near);
    }
    assert!(!is_sent_away(&mut idle[0]).await && !is_sent_away(&mut idle[1]).await);
    assert!(is_sent_away(&mut idle[2]).await && is_sent_away(&mut idle[3]).await);
    // Off sends everyone away for good, also when it is on again at once.
    office.hosting.stop();
    office.hosting.start(0);
    for stream in &mut idle {
        assert!(is_sent_away(stream).await);
    }
    // Off means off, also for the relay.
    office.hosting.stop();
    let (mut near, far) = duplex(4096);
    office.hosting.welcome(far, "relay".into());
    assert!(is_sent_away(&mut near).await);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_question_goes_away_with_whoever_asked() {
    let office = Computer::new();
    office.hosting.open_pairing();
    let laptop = device("Laptop");
    let asking = timeout(Duration::from_secs(2), office.is_open(&laptop));
    let watch = async {
        until("it asks", || office.hosting.state().request.is_some()).await;
        office.hosting.state().request
    };
    let (gave_up, compared) = tokio::join!(asking, watch);
    assert!(gave_up.is_err());
    until("it is gone", || office.hosting.state().request.is_none()).await;
    // A late answer is nobody's.
    office
        .hosting
        .answer(&compared.unwrap().1, PairingAnswer::Allow);
    assert!(office.devices.all().is_empty());

    let (laptop, phone) = (device("Laptop"), device("Phone"));
    let one = async { office.is_open(&laptop).await.err() };
    let other = async {
        until("the first asks", || {
            office.hosting.state().request.is_some()
        })
        .await;
        // One at a time, so nobody can slip in under another one's name.
        let refused = office.is_open(&phone).await.err();
        let reason = DenialReason::PairingClosed;
        assert_eq!(refused, Some(Error::Denied { reason }));
        // Nor under its code: whoever was compared a moment ago isn't this one.
        office.hosting.answer("000000", PairingAnswer::Allow);
        let (_, code) = office.hosting.state().request.unwrap();
        office.hosting.answer(&code, PairingAnswer::Decline);
    };
    let (declined, ()) = tokio::join!(one, other);
    let reason = DenialReason::Declined;
    assert_eq!(declined, Some(Error::Denied { reason }));
    assert!(office.devices.all().is_empty());
}

#[tokio::test(start_paused = true)]
async fn pairing_closes_by_itself() {
    let office = Computer::new();
    office.hosting.open_pairing();
    let changes = || office.platform.changes.load(Ordering::SeqCst);
    tokio::time::sleep(Duration::from_secs(119)).await;
    assert!(office.hosting.state().is_pairing);
    let seen = changes();
    tokio::time::sleep(Duration::from_secs(2)).await;
    assert!(!office.hosting.state().is_pairing);
    assert_eq!(changes(), seen + 1, "the app hears about it");
}
