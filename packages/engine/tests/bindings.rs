//! The interface the apps use, against a real host. Written in Rust, so it runs without a Kotlin compiler.
#![cfg(feature = "uniffi")]

mod support;

use std::{
    sync::{Arc, Mutex, atomic::Ordering},
    time::Duration,
};

use support::*;
use tiptop_engine::{bindings::Tiptop, message::*, *};
use tokio::net::TcpListener;

#[derive(Default)]
struct Log(Mutex<Vec<String>>);

impl SessionEvents for Log {
    fn files_copied(&self, _: u32, _: u32, _: String) -> Result<(), PlatformError> {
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

/// A host that lets anyone pair after a while. Returns its port.
async fn host(owner: Arc<Owner>) -> (u16, tokio::task::JoinHandle<Result<Opened, Error>>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let host = HostAuthenticator {
        key: SoftwareKey::new(),
        name: "Air".into(),
        look: Some("laptop-pro".into()),
        devices: no_devices(),
        pin: no_pin(),
        prompts: owner,
        timeout: Duration::from_secs(10),
    };
    (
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
    assert!(tiptop.set_pin("12345".into()).await.is_err());
    assert_eq!(tiptop.is_the_pin("246810".into()).await, Verdict::Locked);
    tiptop.set_pin("246810".into()).await.unwrap();
    let wrong = tiptop.is_the_pin("111111".into()).await;
    assert!(wrong == Verdict::Wrong { left: 4 } && !tiptop.is_pin_locked());
    tiptop.forgive_pin().unwrap();
    assert_eq!(tiptop.is_the_pin("246810".into()).await, Verdict::Right);

    let (port, opening) = host(Owner::new(PairingAnswer::Allow, Duration::ZERO)).await;
    let log = Arc::new(Log::default());
    let session = tiptop
        .open(
            "127.0.0.1".into(),
            port,
            None,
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
    let (port, opening) = host(owner.clone()).await;
    let open = tiptop.open(
        "127.0.0.1".into(),
        port,
        None,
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
        .open(
            "127.0.0.1".into(),
            closed,
            None,
            Person::new(None, []),
            Arc::new(Log::default()),
        )
        .await;
    assert!(matches!(result.err(), Some(Error::Unreachable { .. })));
}
