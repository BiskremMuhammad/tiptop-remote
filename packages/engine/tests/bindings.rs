//! The interface the apps use, against a real host. Written in Rust, so it runs without a Kotlin compiler.
#![cfg(feature = "uniffi")]

mod support;

use std::{
    sync::{Arc, Mutex, atomic::Ordering},
    time::Duration,
};

use support::*;
use tiptop_engine::{
    bindings::{NearHost, Tiptop, WallpaperEvents},
    message::*,
    *,
};
use tokio::net::TcpListener;

#[derive(Default)]
struct Log(Mutex<Vec<String>>);

impl SessionEvents for Log {
    fn files_copied(&self, _: u32, _: u32, _: String) -> Result<(), PlatformError> {
        Ok(())
    }
    fn displays(&self, _: Vec<Display>) -> Result<(), PlatformError> {
        Ok(())
    }
    fn preview(&self, _: u32, _: Option<SmallPicture>) -> Result<(), PlatformError> {
        Ok(())
    }
    fn files_moved(&self, _: FileProgress) -> Result<(), PlatformError> {
        Ok(())
    }
    fn clipboard(&self, text: String) -> Result<(), PlatformError> {
        self.0.lock().unwrap().push(text);
        Ok(())
    }
    fn round_trip(&self, _: f64) -> Result<(), PlatformError> {
        Ok(())
    }
    fn ended(&self) -> Result<(), PlatformError> {
        self.0.lock().unwrap().push("ended".into());
        Ok(())
    }
}

/// A host that lets anyone pair after a while. Returns its id and port.
async fn host(owner: Arc<Owner>) -> (String, u16, tokio::task::JoinHandle<Result<Opened, Error>>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let key = SoftwareKey::new();
    let id = id_of(&key.public());
    let host = HostAuthenticator {
        viewer_key: SoftwareKey::new(),
        key,
        name: "Air".into(),
        look: Some("laptop-pro".into()),
        system: None,
        devices: no_devices(),
        pin: no_pin(),
        prompts: owner,
        visits: None,
        timeout: Duration::from_secs(10),
    };
    (
        id,
        port,
        tokio::spawn(async move { host.authenticate(listener.accept().await.unwrap().0).await }),
    )
}

#[tokio::test]
async fn an_app_pairs_watches_and_leaves() {
    let (key, storage) = (SoftwareKey::new(), Arc::new(Memory::default()));
    let device = || {
        Tiptop::new(
            "Pixel".into(),
            key.clone(),
            SoftwareKey::new(),
            storage.clone(),
        )
        .unwrap()
    };
    let tiptop = device();
    assert!(tiptop.hosts().is_empty() && !tiptop.has_pin());
    assert_eq!(tiptop.is_the_pin("246810".into()).await, Verdict::Locked);
    let change = tiptop.change_pin().await.unwrap();
    assert!(change.clone().save("12345".into()).await.is_err());
    change.clone().save("246810".into()).await.unwrap();
    assert_eq!(key.used(), 1, "one question");
    let again = change.save("135790".into()).await;
    assert_eq!(again, Err(Error::TimedOut));
    let cancelled = tiptop.change_pin().await.unwrap();
    cancelled.cancel();
    assert!(cancelled.save("135790".into()).await.is_err());
    let wrong = tiptop.is_the_pin("111111".into()).await;
    assert!(wrong == Verdict::Wrong { left: 4 } && !tiptop.is_pin_locked());
    tiptop.forgive_pin().unwrap();
    assert_eq!(tiptop.is_the_pin("246810".into()).await, Verdict::Right);

    let (id, port, opening) = host(Owner::new(PairingAnswer::Allow, Duration::ZERO)).await;
    let log = Arc::new(Log::default());
    let session = tiptop
        .pair(
            id,
            "127.0.0.1".into(),
            port,
            Person::new(Some(true), []),
            log.clone(),
        )
        .await
        .unwrap();
    let mut host = opening.await.unwrap().unwrap().into_channel();
    assert_eq!(
        (session.host().name, session.host().look),
        ("Air".into(), Some("laptop-pro".into()))
    );

    let config = VideoConfig {
        codec: "hevc".into(),
        width: 64,
        height: 32,
        parameter_sets: vec![vec![1], vec![2]],
        display: None,
    };
    host.sender
        .send_json(MessageType::VideoConfig, &config)
        .unwrap();
    for (sequence, flags) in [(1, 1), (2, 0)] {
        host.sender
            .send(
                MessageType::VideoFrame,
                &[0, 0, 0, sequence, flags, 0, 0, 0, 2, 9, 9],
            )
            .unwrap();
    }
    let session = Arc::new(session);
    // On a thread of its own, as in an app.
    let decoder = session.clone();
    tokio::task::spawn_blocking(move || {
        let first = decoder.next_picture().unwrap();
        let format = first.format.unwrap();
        assert_eq!((first.size, format.width, format.height), (6, 64, 32));
        assert_eq!(format.parameter_sets, [0, 0, 0, 1, 1, 0, 0, 0, 1, 2]);
        assert_eq!(decoder.read_picture().unwrap(), [0, 0, 0, 1, 9, 9]);
        assert!(decoder.read_picture().is_none(), "it was read already");
        let second = decoder.next_picture().unwrap();
        assert!(!second.is_keyframe && second.format.is_none());
    })
    .await
    .unwrap();

    let waiting = session.clone();
    let waiting = tokio::task::spawn_blocking(move || waiting.next_picture().is_none());
    tokio::time::sleep(Duration::from_millis(50)).await;
    session.leave();
    assert!(waiting.await.unwrap(), "leaving wakes the decoder");
    while host.receiver.receive().await.is_ok() {}
    assert!(log.0.lock().unwrap().is_empty());

    // Everything survives a restart, until it is forgotten.
    let restarted = device();
    let known = restarted.hosts().pop().unwrap();
    assert!(restarted.has_pin() && known.id().len() == 32);
    restarted.forget(known.key).unwrap();
    assert!(restarted.hosts().is_empty());
}

#[tokio::test]
async fn giving_up_cancels_everything() {
    let tiptop = Tiptop::new(
        "Pixel".into(),
        SoftwareKey::new(),
        SoftwareKey::new(),
        Arc::new(Memory::default()),
    )
    .unwrap();
    let owner = Owner::new(PairingAnswer::Allow, Duration::from_secs(60));
    let (id, port, opening) = host(owner.clone()).await;
    let open = tiptop.pair(
        id,
        "127.0.0.1".into(),
        port,
        Person::new(None, []),
        Arc::new(Log::default()),
    );
    assert!(
        tokio::time::timeout(Duration::from_millis(300), open)
            .await
            .is_err()
    );
    assert_eq!(opening.await.unwrap().err(), Some(Error::Closed));
    assert_eq!(owner.taken_away.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn nobody_there_is_said_plainly() {
    let tiptop = Tiptop::new(
        "Pixel".into(),
        SoftwareKey::new(),
        SoftwareKey::new(),
        Arc::new(Memory::default()),
    )
    .unwrap();
    let closed = TcpListener::bind("127.0.0.1:0")
        .await
        .unwrap()
        .local_addr()
        .unwrap()
        .port();
    let result = tiptop
        .pair(
            id_of(&SoftwareKey::new().public()),
            "127.0.0.1".into(),
            closed,
            Person::new(None, []),
            Arc::new(Log::default()),
        )
        .await;
    assert_eq!(result.err(), Some(Error::NotRunning));
}

impl WallpaperEvents for Log {
    fn changed(&self) -> Result<(), PlatformError> {
        self.0.lock().unwrap().push("changed".into());
        Ok(())
    }
}

/// The whole way, over TCP: the computer from its app, the phone from its own.
#[tokio::test(flavor = "multi_thread")]
async fn a_computer_shows_its_wallpaper_on_the_phone() {
    struct Screen;
    #[async_trait::async_trait]
    impl HostPlatform for Screen {
        fn changed(&self) {}
        fn listening(&self, _: Option<u16>) {}
        async fn show(&self, session: HostSession) {
            show_numbers(session).await;
        }
    }
    let (studio_key, key, device_key) =
        (SoftwareKey::new(), SoftwareKey::new(), SoftwareKey::new());
    let devices = no_devices();
    let known = |device_key: &SoftwareKey| {
        let device_key = Some(device_key.public());
        let phone = devices.trust(&key.public(), "Pixel".into(), device_key, None);
        phone.unwrap();
    };
    known(&device_key);
    let hosting = Hosting::new(HostSetup {
        viewer_key: SoftwareKey::new(),
        key: studio_key.clone(),
        name: "Studio".into(),
        look: None,
        devices: devices.clone(),
        pin: no_pin(),
        platform: Arc::new(Screen),
    });
    hosting.start(0);
    let show = |colour| {
        let picture = PlainJpeg::from_pixels(Pixels::plain(colour)).unwrap();
        hosting.show_wallpaper(Some(WallpaperFile::new(&picture)));
    };
    show([10, 200, 30]);

    let storage = Arc::new(Memory::default());
    let hosts = PeerStore::hosts(storage.clone()).unwrap();
    let studio = hosts.trust(&studio_key.public(), "Studio".into(), None, None);
    let (studio, port) = (studio.unwrap(), hosting.port().unwrap());
    // It had an older version a moment ago, which would mean a day until the next visit.
    let earlier = WallpaperStore::open(
        storage.clone(),
        Arc::new(PeerStore::hosts(storage.clone()).unwrap()),
    );
    let now = std::time::UNIX_EPOCH.elapsed().unwrap().as_millis() as i64;
    earlier.take(WallpaperNews::NotOffered, &studio.id(), now);
    let tiptop = Tiptop::new("Pixel".into(), key.clone(), device_key, storage).unwrap();
    let log = Arc::new(Log::default());
    let wallpapers = tiptop.wallpapers(log.clone()).unwrap();
    let near = |port| {
        vec![NearHost {
            id: studio.id(),
            address: "127.0.0.1".into(),
            port,
        }]
    };
    wallpapers.set_near(near(port));
    let has_it = || wallpapers.wallpaper(studio.id()).is_some();
    let open = || {
        let address = Some("127.0.0.1".into());
        let quiet = Arc::new(Log::default());
        tiptop.open_host(
            studio.key.clone(),
            address,
            port,
            Person::new(None, []),
            quiet,
        )
    };
    let session = open().await.unwrap();
    wallpapers.set_in_use(true);
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(!has_it(), "a computer is open");
    session.leave();
    for _ in 0..1000 {
        if has_it() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    assert!(has_it() && log.0.lock().unwrap().contains(&"changed".into()));
    assert_eq!(key.used(), 1, "only for opening it");

    assert!(wallpapers.is_on() && wallpapers.is_on_for(studio.id()));
    wallpapers.set_on_for(studio.id(), false).unwrap();
    assert!(!has_it() && wallpapers.is_on());

    // The computer doesn't know the phone any more, and says so while it is being opened.
    wallpapers.set_on_for(studio.id(), true).unwrap();
    for _ in 0..1000 {
        if has_it() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    assert!(has_it());
    devices.remove(&key.public()).unwrap();
    let reason = DenialReason::UnknownDevice;
    assert_eq!(open().await.err(), Some(Error::Denied { reason }));
    assert!(!has_it() && tiptop.hosts().len() == 1);

    wallpapers.set_on_for(studio.id(), false).unwrap();
    tiptop.forget(studio.key.clone()).unwrap();
    assert!(wallpapers.is_on_for(studio.id()), "it would start new");
}
