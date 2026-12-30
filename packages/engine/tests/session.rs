//! What happens after opening: pictures one way, input the other, and never a backlog.

mod support;

use std::{
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    },
    time::Duration,
};

use support::*;
use tiptop_engine::{message::*, *};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt, DuplexStream},
    sync::mpsc,
    time::timeout,
};

/// Opens for real, over a pipe that holds `size` bytes.
async fn opened(size: usize) -> (Opened, Opened) {
    let (viewer, host, ..) = opened_with_lists(size).await;
    (viewer, host)
}

/// The same, with the viewer's list of computers and the host's list of devices.
async fn opened_with_lists(size: usize) -> (Opened, Opened, Arc<PeerStore>, Arc<PeerStore>) {
    let (near, far) = tokio::io::duplex(size);
    opened_over(near, far).await
}

async fn opened_over(
    near: DuplexStream,
    far: DuplexStream,
) -> (Opened, Opened, Arc<PeerStore>, Arc<PeerStore>) {
    let (host_key, viewer_key) = (SoftwareKey::new(), SoftwareKey::new());
    let (devices, hosts) = (no_devices(), no_devices());
    devices
        .trust(&viewer_key.public(), "Pro".into(), None, None)
        .unwrap();
    hosts
        .trust(&host_key.public(), "Air".into(), None, None)
        .unwrap();
    let picked = Picked::Known(host_key.public());
    let host = HostAuthenticator {
        viewer_key: SoftwareKey::new(),
        key: host_key,
        name: "Air".into(),
        look: None,
        system: None,
        devices: devices.clone(),
        pin: no_pin(),
        prompts: Owner::new(PairingAnswer::Closed, Duration::ZERO),
        visits: None,
        timeout: OPEN_TIMEOUT,
    };
    let viewer = ViewerAuthenticator {
        key: viewer_key,
        device_key: SoftwareKey::new(),
        name: "Pro".into(),
        hosts: hosts.clone(),
        devices: no_devices(),
        pin: no_pin(),
        prompts: Person::typing(&[]),
        timeout: OPEN_TIMEOUT,
    };
    let opening = tokio::try_join!(viewer.authenticate(near, &picked), host.authenticate(far));
    let (viewer, host) = opening.unwrap();
    (viewer, host, hosts, devices)
}

#[derive(Debug, PartialEq)]
enum Event {
    Displays(Vec<Display>),
    /// And how wide the picture is.
    Preview(u32, Option<u32>),
    Clipboard(String),
    /// In milliseconds. Checked by the test itself: a panic in here would only end the session's task, unseen.
    RoundTrip(f64),
    Ended,
}

struct Events(mpsc::UnboundedSender<Event>);

impl Events {
    fn new() -> (Arc<Self>, mpsc::UnboundedReceiver<Event>) {
        let (sender, receiver) = mpsc::unbounded_channel();
        (Arc::new(Self(sender)), receiver)
    }
}

/// Between two ends in the same process, also on a busy machine.
fn is_quick(milliseconds: f64) -> bool {
    (0.0..5000.0).contains(&milliseconds)
}

impl SessionEvents for Events {
    fn files_copied(&self, _: u32, _: u32, _: String) -> Result<(), PlatformError> {
        Ok(())
    }
    fn displays(&self, displays: Vec<Display>) -> Result<(), PlatformError> {
        let _ = self.0.send(Event::Displays(displays));
        Ok(())
    }
    fn preview(&self, display: u32, picture: Option<SmallPicture>) -> Result<(), PlatformError> {
        let width = picture.map(|picture| picture.width);
        let _ = self.0.send(Event::Preview(display, width));
        Ok(())
    }
    fn files_moved(&self, _: FileProgress) -> Result<(), PlatformError> {
        Ok(())
    }
    fn clipboard(&self, text: String) -> Result<(), PlatformError> {
        let _ = self.0.send(Event::Clipboard(text));
        Ok(())
    }
    fn round_trip(&self, milliseconds: f64) -> Result<(), PlatformError> {
        let _ = self.0.send(Event::RoundTrip(milliseconds));
        // What an app's exception looks like. It must not end the session.
        Err(PlatformError::Failed { why: "oops".into() })
    }
    fn ended(&self) -> Result<(), PlatformError> {
        let _ = self.0.send(Event::Ended);
        Ok(())
    }
}

/// "Encodes" a number as one NAL unit. Remembers what it was asked to encode.
struct FakeEncoder {
    encoded: Arc<Mutex<Vec<(u32, bool)>>>,
    drops: Arc<AtomicUsize>,
    padding: usize,
    codec: &'static str,
}

impl Encoder for FakeEncoder {
    type Picture = u32;
    fn use_codec(&mut self, codec: &str) -> bool {
        let known = [HEVC, H264].into_iter().find(|known| *known == codec);
        self.codec = known.unwrap_or(self.codec);
        known.is_some()
    }
    fn encode(&mut self, picture: &u32, keyframe: bool) -> Option<EncodedPicture> {
        self.encoded.lock().unwrap().push((*picture, keyframe));
        let left = self.drops.load(Ordering::SeqCst);
        if left > 0 {
            self.drops.store(left - 1, Ordering::SeqCst);
            return None;
        }
        let nal = [&picture.to_be_bytes()[..], &vec![7; self.padding]].concat();
        let data = [&(nal.len() as u32).to_be_bytes()[..], &nal].concat();
        Some(EncodedPicture {
            is_keyframe: keyframe,
            config: VideoConfig {
                codec: self.codec.into(),
                ..config()
            },
            data,
        })
    }
}

fn config() -> VideoConfig {
    VideoConfig {
        codec: "hevc".into(),
        width: 640,
        height: 360,
        parameter_sets: vec![vec![1], vec![2, 2], vec![3]],
        display: None,
    }
}

struct Studio {
    video: Arc<VideoSender<u32>>,
    encoded: Arc<Mutex<Vec<(u32, bool)>>>,
    drops: Arc<AtomicUsize>,
}

impl Studio {
    fn new(sender: Sender, padding: usize) -> Self {
        let (encoded, drops) = (Arc::default(), Arc::default());
        let encoder = FakeEncoder {
            encoded: Arc::clone(&encoded),
            drops: Arc::clone(&drops),
            padding,
            codec: HEVC,
        };
        Self {
            video: Arc::new(VideoSender::start(encoder, sender).unwrap()),
            encoded,
            drops,
        }
    }
    fn encoded(&self) -> Vec<(u32, bool)> {
        self.encoded.lock().unwrap().clone()
    }
}

#[derive(Default)]
struct Inputs(Arc<Mutex<Vec<String>>>);

impl HostInput for Inputs {
    fn pointer(&mut self, pointer: Pointer) {
        self.0.lock().unwrap().push(format!("{pointer:?}"));
    }
    fn button(&mut self, button: Button) {
        self.0.lock().unwrap().push(format!("{button:?}"));
    }
    fn scroll(&mut self, scroll: Scroll) {
        self.0.lock().unwrap().push(format!("{scroll:?}"));
    }
    fn key(&mut self, key: Key) {
        self.0.lock().unwrap().push(format!("{key:?}"));
    }
    fn text(&mut self, text: String) {
        self.0.lock().unwrap().push(format!("typed {text}"));
    }
    fn release_all(&mut self) {
        self.0.lock().unwrap().push("release all".into());
    }
    fn clipboard(&mut self, text: String) {
        self.0.lock().unwrap().push(text);
    }
    fn shows(&mut self, display: &Display) {
        let Display { id, x, .. } = display;
        self.0.lock().unwrap().push(format!("shows {id} at {x}"));
    }
    fn let_go(&mut self, button: u8) {
        self.0.lock().unwrap().push(format!("let go {button}"));
    }
}

async fn soon<T>(work: impl Future<Output = T>) -> T {
    timeout(Duration::from_secs(20), work)
        .await
        .expect("took too long")
}

async fn until(mut ready: impl FnMut() -> bool) {
    soon(async {
        while !ready() {
            tokio::time::sleep(Duration::from_millis(2)).await;
        }
    })
    .await;
}

/// The number a `FakeEncoder` picture carries.
fn number(picture: &Picture) -> u32 {
    assert_eq!(picture.data[..4], [0, 0, 0, 1]);
    u32::from_be_bytes(picture.data[4..8].try_into().unwrap())
}

#[tokio::test]
async fn a_whole_session() {
    let (viewer, host) = opened(1 << 20).await;
    let (events, mut heard) = Events::new();
    let viewer = ViewerSession::start(viewer, events);
    let host = HostSession::new(host);
    assert_eq!(
        (viewer.host.name.as_str(), host.viewer.name.as_str()),
        ("Air", "Pro")
    );
    let (studio, inputs, sender) = (
        Studio::new(host.sender(), 0),
        Inputs::default(),
        host.sender(),
    );
    let (typed, video) = (inputs.0.clone(), studio.video.clone());
    let running = tokio::spawn(async move { host.run(&video, &mut { inputs }).await });

    studio.video.submit(1);
    let picture = soon(viewer.next_picture()).await.unwrap();
    assert!(picture.is_keyframe && number(&picture) == 1);
    let format = picture.config.unwrap();
    assert_eq!(
        (format.width, format.height, format.annex_b()),
        (
            640,
            360,
            vec![0, 0, 0, 1, 1, 0, 0, 0, 1, 2, 2, 0, 0, 0, 1, 3]
        )
    );
    for shade in 2..20 {
        studio.video.submit(shade);
        let picture = soon(viewer.next_picture()).await.unwrap();
        assert!(!picture.is_keyframe && picture.config.is_none() && number(&picture) == shade);
    }

    viewer.pointer(0.25, 7.0);
    viewer.pointer(f64::NAN, 0.0);
    viewer.button(Button {
        x: 1.0,
        y: 0.5,
        button: 1,
        down: true,
        clicks: 2,
        modifiers: modifier::SHIFT,
        display: None,
    });
    viewer.scroll(Scroll {
        dx: -1.5,
        dy: 2.0,
        precise: true,
        modifiers: 0,
        display: None,
    });
    viewer.key(Key {
        usage: 4,
        down: true,
        is_repeat: false,
        modifiers: modifier::COMMAND,
    });
    // The last ones would act as Escape, and as an arrow key on a Mac.
    viewer.type_text("é مرحبا 👩‍👩‍👧\u{1B}\u{F700}");
    viewer.release_all();
    assert!(viewer.send_clipboard("héllo".into()));
    assert!(!viewer.send_clipboard(String::new()) && !viewer.send_clipboard("x".repeat(1_000_001)));
    until(|| typed.lock().unwrap().len() == 7).await;
    assert_eq!(
        *typed.lock().unwrap(),
        [
            "Pointer { x: 0.25, y: 1.0, display: None }",
            "Button { x: 1.0, y: 0.5, button: 1, down: true, clicks: 2, modifiers: 1, display: None }",
            "Scroll { dx: -1.5, dy: 2.0, precise: true, modifiers: 0, display: None }",
            "Key { usage: 4, down: true, is_repeat: false, modifiers: 8 }",
            "typed é مرحبا 👩‍👩‍👧",
            "release all",
            "héllo",
        ]
    );
    assert!(sender.send_clipboard("from the host".into()));
    let (mut round_trip, mut copied) = (None, None);
    while round_trip.is_none() || copied.is_none() {
        match soon(heard.recv()).await.unwrap() {
            Event::RoundTrip(milliseconds) => round_trip = Some(milliseconds),
            Event::Clipboard(text) => copied = Some(text),
            Event::Ended | Event::Displays(_) | Event::Preview(..) => {
                panic!("the session ended, or a list or a small picture came")
            }
        }
    }
    assert!(round_trip.is_some_and(is_quick), "{round_trip:?}");
    assert_eq!(copied.as_deref(), Some("from the host"));

    // The host ends it: everything held is released, and the viewer hears about it once.
    sender.close();
    assert_eq!(soon(running).await.unwrap(), Error::Closed);
    assert_eq!(typed.lock().unwrap().last().unwrap(), "release all");
    assert!(soon(viewer.next_picture()).await.is_none());
    while soon(heard.recv()).await.unwrap() != Event::Ended {}
    assert!(viewer.next_picture().await.is_none());
}

#[tokio::test]
async fn leaving_is_not_reported_as_a_lost_connection() {
    let (viewer, host) = opened(1 << 20).await;
    let (events, mut heard) = Events::new();
    let viewer = ViewerSession::start(viewer, events);
    let host = HostSession::new(host);
    let studio = Studio::new(host.sender(), 0);
    viewer.leave();
    assert!(soon(viewer.next_picture()).await.is_none());
    let inputs = Inputs::default();
    let typed = inputs.0.clone();
    assert_eq!(
        soon(host.run(&studio.video, &mut { inputs })).await,
        Error::Closed
    );
    assert_eq!(*typed.lock().unwrap(), ["release all"]);
    // The sender of events is gone, and "ended" was never sent.
    while let Some(event) = soon(heard.recv()).await {
        assert!(
            matches!(event, Event::RoundTrip(milliseconds) if is_quick(milliseconds)),
            "{event:?}"
        );
    }
}

/// A stalled viewer must cost frames, not delay: when it catches up it gets the newest picture.
/// Its network is gone: nothing arrives, but nothing is closed either.
#[tokio::test(start_paused = true)]
async fn whoever_goes_silent_is_gone() {
    let (viewer, host) = opened(1 << 20).await;
    let mut host = host.into_channel();
    let (events, mut heard) = Events::new();
    let started = tokio::time::Instant::now();
    let session = ViewerSession::start(viewer, events);
    let picture = [&1u32.to_be_bytes()[..], &[1, 0, 0, 0, 1, 7]].concat();
    host.sender
        .send_json(MessageType::VideoConfig, &config())
        .unwrap();
    host.sender.send(MessageType::VideoFrame, &picture).unwrap();
    assert!(session.next_picture().await.is_some());
    session.shown();
    // With a picture on the screen a host that answers stays, however little it sends.
    let mut pings = 0;
    while pings < 60 {
        let (kind, payload) = host.receiver.receive().await.unwrap();
        if kind != MessageType::VideoAck {
            assert_eq!(kind, MessageType::Ping);
            host.sender.send(MessageType::Pong, &payload).unwrap();
            pings += 1;
        }
    }
    assert!(started.elapsed() >= Duration::from_secs(59));
    let silent = tokio::time::Instant::now();
    assert!(session.next_picture().await.is_none());
    assert!((19..=22).contains(&silent.elapsed().as_secs()));
    while heard.recv().await.unwrap() != Event::Ended {}

    let (viewer, host) = opened(1 << 20).await;
    let viewer = viewer.into_channel();
    let host = HostSession::new(host);
    let studio = Studio::new(host.sender(), 0);
    let inputs = Inputs::default();
    let released = inputs.0.clone();
    // Its first picture is on the way, or the host would end it for that.
    studio.video.submit(1);
    while studio.video.stage() != Stage::Sent {
        std::thread::sleep(Duration::from_millis(1));
    }
    // It never said anything at all, not even a first ping.
    let silent = tokio::time::Instant::now();
    let why = host.run(&studio.video, &mut { inputs }).await;
    assert_eq!(why, Error::TimedOut);
    assert_eq!(*released.lock().unwrap(), ["release all"]);
    assert!((19..=22).contains(&silent.elapsed().as_secs()));
    drop(viewer);
}

/// While this device slept nothing could arrive. Awake again, the other computer has its time once more.
#[tokio::test(start_paused = true)]
async fn a_viewer_that_slept_waits_once_more() {
    let (viewer, host) = opened(1 << 20).await;
    let mut host = host.into_channel();
    let session = ViewerSession::start(viewer, Events::new().0);
    let picture = [&1u32.to_be_bytes()[..], &[1, 0, 0, 0, 1, 7]].concat();
    host.sender
        .send_json(MessageType::VideoConfig, &config())
        .unwrap();
    host.sender.send(MessageType::VideoFrame, &picture).unwrap();
    assert!(session.next_picture().await.is_some());
    session.shown();
    let mut pings = 0;
    while pings < 10 {
        let (kind, payload) = host.receiver.receive().await.unwrap();
        if kind == MessageType::Ping {
            pings += 1;
            host.sender.send(MessageType::Pong, &payload).unwrap();
            if pings == 5 {
                // The answer is there before it falls asleep.
                tokio::time::sleep(Duration::from_millis(1)).await;
                tokio::time::advance(Duration::from_secs(60)).await;
            }
        }
    }
    assert_eq!(session.problem(), None);
    // And then it is over as always.
    let silent = tokio::time::Instant::now();
    assert!(session.next_picture().await.is_none());
    assert!((19..=22).contains(&silent.elapsed().as_secs()));
    assert_eq!(session.problem(), Some(Error::TimedOut));
}

/// Whether it still answers or not, the person would look at nothing.
#[tokio::test(start_paused = true)]
async fn a_host_that_never_sends_a_picture_is_given_up() {
    for answers in [true, false] {
        let (viewer, host) = opened(1 << 20).await;
        let mut host = host.into_channel();
        let (events, mut heard) = Events::new();
        let started = tokio::time::Instant::now();
        let session = ViewerSession::start(viewer, events);
        let answering = async {
            while let Ok((kind, payload)) = host.receiver.receive().await {
                if answers && kind == MessageType::Ping {
                    host.sender.send(MessageType::Pong, &payload).unwrap();
                }
            }
        };
        let both = async { tokio::join!(answering, session.next_picture()).1 };
        let picture = timeout(Duration::from_secs(60), both).await;
        assert!(picture.expect("it waits for ever").is_none());
        assert!((15..=17).contains(&started.elapsed().as_secs()));
        let allowed = true;
        assert_eq!(session.problem(), Some(Error::NoPicture { allowed }));
        while heard.recv().await.unwrap() != Event::Ended {}
    }
}

/// Such as a decoder that takes everything and gives nothing.
#[tokio::test(start_paused = true)]
async fn pictures_that_never_reach_the_screen_end_the_session() {
    let (viewer, host) = opened(1 << 20).await;
    let mut host = host.into_channel();
    let (events, mut heard) = Events::new();
    let session = ViewerSession::start(viewer, events);
    host.sender
        .send_json(MessageType::VideoConfig, &config())
        .unwrap();
    let started = tokio::time::Instant::now();
    // The host sends one for each ping, about one a second.
    let sending = async {
        let mut sequence = 0u32;
        while let Ok((kind, payload)) = host.receiver.receive().await {
            if kind == MessageType::Ping {
                sequence += 1;
                let picture = [&sequence.to_be_bytes()[..], &[1, 0, 0, 0, 1, 7]].concat();
                host.sender.send(MessageType::Pong, &payload).unwrap();
                host.sender.send(MessageType::VideoFrame, &picture).unwrap();
            }
        }
    };
    let taking = async {
        let mut taken = 0;
        while session.next_picture().await.is_some() {
            taken += 1;
        }
        taken
    };
    let both = async { tokio::join!(sending, taking).1 };
    let taken = timeout(Duration::from_secs(60), both).await;
    assert!(taken.expect("it waits for ever") > 10);
    assert!((15..=17).contains(&started.elapsed().as_secs()));
    let allowed = true;
    assert_eq!(session.problem(), Some(Error::NoPicture { allowed }));
    while heard.recv().await.unwrap() != Event::Ended {}
}

/// Such as a Windows PC whose HEVC decoder fails. H.264 gets its own time, but only once.
#[tokio::test(start_paused = true)]
async fn asking_for_another_codec_starts_the_wait_once_more() {
    let (viewer, host) = opened(1 << 20).await;
    let mut host = host.into_channel();
    let session = ViewerSession::start(viewer, Events::new().0);
    let started = tokio::time::Instant::now();
    // HEVC comes at once and goes on, and H.264 after 20 seconds.
    let sending = async {
        let mut pings = 0u32;
        while let Ok((kind, payload)) = host.receiver.receive().await {
            if kind != MessageType::Ping {
                continue;
            }
            pings += 1;
            let codec = if pings <= 20 { HEVC } else { H264 }.into();
            let picture = [&pings.to_be_bytes()[..], &[1, 0, 0, 0, 1, 7]].concat();
            host.sender.send(MessageType::Pong, &payload).unwrap();
            host.sender
                .send_json(MessageType::VideoConfig, &VideoConfig { codec, ..config() })
                .unwrap();
            host.sender.send(MessageType::VideoFrame, &picture).unwrap();
        }
    };
    let taking = async { while session.next_picture().await.is_some() {} };
    let asking = async {
        for _ in 0..3 {
            tokio::time::sleep(Duration::from_secs(10)).await;
            session.show_only_h264();
        }
    };
    let all = async { tokio::join!(sending, taking, asking) };
    timeout(Duration::from_secs(90), all)
        .await
        .expect("it waits for ever");
    assert!((34..=38).contains(&started.elapsed().as_secs()));
    let allowed = true;
    assert_eq!(session.problem(), Some(Error::NoPicture { allowed }));
}

/// Opened over a network that brings the viewer 4096 bytes a second.
async fn opened_slowly() -> (Opened, Opened) {
    let ((near, slow_near), (slow_far, far)) = (tokio::io::duplex(4096), tokio::io::duplex(4096));
    let (mut from_viewer, mut to_viewer) = tokio::io::split(slow_near);
    let (mut from_host, mut to_host) = tokio::io::split(slow_far);
    tokio::spawn(async move { tokio::io::copy(&mut from_viewer, &mut to_host).await });
    tokio::spawn(async move {
        let mut piece = [0; 4096];
        while let Ok(count @ 1..) = from_host.read(&mut piece).await {
            tokio::time::sleep(Duration::from_secs(1)).await;
            if to_viewer.write_all(&piece[..count]).await.is_err() {
                return;
            }
        }
    });
    let (viewer, host, ..) = opened_over(near, far).await;
    (viewer, host)
}

/// A keyframe that takes about 25 seconds there.
fn large(sequence: u32) -> Vec<u8> {
    let nal = vec![7; 100_000];
    let head = [&sequence.to_be_bytes()[..], &[1], &100_000u32.to_be_bytes()].concat();
    [head, nal].concat()
}

/// On a slow network the first picture may take longer than that, as long as more of it keeps coming.
#[tokio::test(start_paused = true)]
async fn a_first_picture_that_is_still_arriving_is_waited_for() {
    let (viewer, host) = opened_slowly().await;
    let host = host.into_channel();
    let session = ViewerSession::start(viewer, Events::new().0);
    let started = tokio::time::Instant::now();
    let picture = large(1);
    host.sender
        .send_json(MessageType::VideoConfig, &config())
        .unwrap();
    host.sender.send(MessageType::VideoFrame, &picture).unwrap();
    let picture = timeout(Duration::from_secs(60), session.next_picture()).await;
    assert!(picture.expect("it never came").is_some());
    assert!(started.elapsed() > Duration::from_secs(20));
}

/// The decoder can't use the first one. The next is on its way, and that takes longer than a screen may stay dark.
#[tokio::test(start_paused = true)]
async fn a_second_picture_that_is_still_arriving_is_waited_for() {
    let (viewer, host) = opened_slowly().await;
    let mut host = host.into_channel();
    let (events, mut heard) = Events::new();
    let session = ViewerSession::start(viewer, events);
    let sending = async {
        host.sender
            .send_json(MessageType::VideoConfig, &config())
            .unwrap();
        let small = [0, 0, 0, 1, 1, 0, 0, 0, 1, 7];
        host.sender.send(MessageType::VideoFrame, &small).unwrap();
        while let Ok((kind, payload)) = host.receiver.receive().await {
            match kind {
                MessageType::Ping => host.sender.send(MessageType::Pong, &payload).unwrap(),
                MessageType::KeyframeRequest => {
                    let sender = &host.sender;
                    sender
                        .send_json(MessageType::VideoConfig, &config())
                        .unwrap();
                    sender.send(MessageType::VideoFrame, &large(2)).unwrap();
                }
                _ => {}
            }
        }
    };
    let taking = async {
        assert_eq!(session.next_picture().await.unwrap().sequence, 1);
        let failed = tokio::time::Instant::now();
        session.restart_video();
        let second = session.next_picture().await;
        assert_eq!(second.expect("the session ended").sequence, 2);
        assert!(failed.elapsed() > Duration::from_secs(20));
        session.shown();
        tokio::time::sleep(Duration::from_secs(150)).await;
        assert_eq!(session.problem(), None);
        // Some answers waited behind the picture, and behind the two that this simple host sends when the viewer asks again after 10
        // seconds. Afterwards they are quick, and still come.
        let mut slowest = 0.0_f64;
        while let Ok(event) = heard.try_recv() {
            match event {
                Event::RoundTrip(milliseconds) => slowest = slowest.max(milliseconds),
                event => panic!("{event:?}"),
            }
        }
        assert!((20_000.0..100_000.0).contains(&slowest), "{slowest}");
        let next = timeout(Duration::from_secs(5), heard.recv()).await;
        let next = next.expect("it no longer reads");
        assert!(
            matches!(next, Some(Event::RoundTrip(milliseconds)) if is_quick(milliseconds)),
            "{next:?}"
        );
        session.leave();
    };
    let both = async { tokio::join!(sending, taking) };
    timeout(Duration::from_secs(300), both)
        .await
        .expect("it waits for ever");
}

/// For example by the owner, from a third device. It must not take a new session for that to count.
#[tokio::test]
async fn removing_a_device_ends_its_session() {
    let (viewer, host, hosts, _) = opened_with_lists(1 << 20).await;
    let (events, mut heard) = Events::new();
    let session = ViewerSession::start(viewer, events);
    let key = host.peer.key.clone();
    hosts
        .trust(&key, "Someone else".into(), None, None)
        .unwrap();
    for peer in hosts.all() {
        hosts.remove(&peer.key).unwrap();
    }
    assert!(soon(session.next_picture()).await.is_none());
    while soon(heard.recv()).await.unwrap() != Event::Ended {}

    let (viewer, host, _, devices) = opened_with_lists(1 << 20).await;
    let key = host.peer.key.clone();
    let host = HostSession::new(host);
    let is_over = host.is_over();
    let studio = Studio::new(host.sender(), 0);
    let running = tokio::spawn(async move {
        let mut inputs = Inputs::default();
        host.run(&studio.video, &mut inputs).await
    });
    devices.trust(&[9; 65], "Other".into(), None, None).unwrap();
    tokio::time::sleep(Duration::from_millis(100)).await;
    assert!(
        !running.is_finished() && !is_over(),
        "nobody was removed yet"
    );
    devices.remove(&key).unwrap();
    assert!(is_over(), "also for what comes before the first picture");
    let reason = DenialReason::UnknownDevice;
    assert_eq!(soon(running).await.unwrap(), Error::Denied { reason });
    drop(viewer);

    // Closed from elsewhere.
    let (_viewer, host) = opened(1 << 20).await;
    let host = HostSession::new(host);
    let is_over = host.is_over();
    assert!(!is_over());
    host.sender().close();
    assert!(is_over());
}

#[tokio::test]
async fn a_slow_viewer_never_builds_a_backlog() {
    let (viewer, host) = opened(1 << 20).await;
    let viewer = ViewerSession::start(viewer, Events::new().0);
    let host = HostSession::new(host);
    let studio = Studio::new(host.sender(), 0);
    let video = studio.video.clone();
    let running = tokio::spawn(async move { host.run(&video, &mut Inputs::default()).await });
    for shade in 1..=60 {
        studio.video.submit(shade);
        tokio::time::sleep(Duration::from_millis(2)).await;
    }
    assert_eq!(studio.encoded().len(), 3, "only what the window allows");
    // Taking one makes room for exactly one, and that is the newest.
    let mut numbers = Vec::new();
    for _ in 0..4 {
        numbers.push(number(&soon(viewer.next_picture()).await.unwrap()));
    }
    assert_eq!(numbers[3], 60);
    assert_eq!(studio.encoded().len(), 4);
    drop(viewer);
    soon(running).await.unwrap();
}

#[tokio::test]
async fn a_decoder_that_starts_over_gets_a_keyframe_even_of_a_still_screen() {
    let (viewer, host) = opened(1 << 20).await;
    let viewer = ViewerSession::start(viewer, Events::new().0);
    let host = HostSession::new(host);
    let studio = Studio::new(host.sender(), 0);
    let video = studio.video.clone();
    tokio::spawn(async move { host.run(&video, &mut Inputs::default()).await });
    studio.video.submit(1);
    soon(viewer.next_picture()).await.unwrap();
    // Two more are on their way when the decoder fails. Neither can be decoded any more.
    studio.video.submit(2);
    until(|| studio.encoded().len() == 2).await;
    // The encoder drops the first attempt at a keyframe: it must try again.
    studio.drops.store(1, Ordering::SeqCst);
    viewer.restart_video();
    let picture = soon(viewer.next_picture()).await.unwrap();
    assert!(picture.is_keyframe && picture.config.is_some() && number(&picture) == 2);
    assert_eq!(
        studio.encoded(),
        [(1, true), (2, false), (2, true), (2, true)]
    );
}

/// The host's encoder gave up on it, and the screen there is still. The old picture must not stay for ever.
#[tokio::test(start_paused = true)]
async fn a_whole_picture_that_never_comes_is_asked_for_again() {
    let (viewer, host) = opened(1 << 20).await;
    let mut host = host.into_channel();
    let session = ViewerSession::start(viewer, Events::new().0);
    let send = |sender: &Sender, sequence: u8| {
        sender
            .send_json(MessageType::VideoConfig, &config())
            .unwrap();
        let picture = [0, 0, 0, sequence, 1, 0, 0, 0, 1, 7];
        sender.send(MessageType::VideoFrame, &picture).unwrap();
    };
    send(&host.sender, 1);
    let asked = AtomicUsize::new(0);
    let answering = async {
        while let Ok((kind, payload)) = host.receiver.receive().await {
            match kind {
                MessageType::Ping => host.sender.send(MessageType::Pong, &payload).unwrap(),
                MessageType::KeyframeRequest if asked.fetch_add(1, Ordering::SeqCst) == 2 => {
                    send(&host.sender, 2);
                }
                _ => {}
            }
        }
    };
    let watching = async {
        assert!(session.next_picture().await.is_some());
        session.shown();
        let failed = tokio::time::Instant::now();
        session.restart_video();
        let next = session.next_picture().await.expect("the session ended");
        assert!(next.is_keyframe && next.sequence == 2);
        assert!((4..=7).contains(&failed.elapsed().as_secs()));
        // It came, so nobody asks any more.
        tokio::time::sleep(Duration::from_secs(10)).await;
        assert_eq!(asked.load(Ordering::SeqCst), 3);
        session.leave();
    };
    let both = async { tokio::join!(answering, watching) };
    timeout(Duration::from_secs(60), both)
        .await
        .expect("it waits for ever");
}

/// The old picture looks live, and somebody would go on typing into it. On a silent line requests would only pile up, and that time
/// doesn't count.
#[tokio::test(start_paused = true)]
async fn a_whole_picture_that_stays_away_ends_the_session() {
    for silent in [0, 10] {
        let (viewer, host) = opened(1 << 20).await;
        let mut host = host.into_channel();
        let session = ViewerSession::start(viewer, Events::new().0);
        (host.sender)
            .send_json(MessageType::VideoConfig, &config())
            .unwrap();
        let picture = [0, 0, 0, 1, 1, 0, 0, 0, 1, 7];
        host.sender.send(MessageType::VideoFrame, &picture).unwrap();
        assert!(session.next_picture().await.is_some());
        session.shown();
        session.restart_video();
        let failed = tokio::time::Instant::now();
        let answering = async {
            let mut early = 0;
            while let Ok((kind, payload)) = host.receiver.receive().await {
                let speaks = failed.elapsed().as_secs() >= silent;
                match kind {
                    MessageType::Ping if speaks => {
                        let _ = host.sender.send(MessageType::Pong, &payload);
                    }
                    MessageType::KeyframeRequest if !speaks => early += 1,
                    _ => {}
                }
            }
            early
        };
        let watching = async {
            assert!(session.next_picture().await.is_none());
            let after = failed.elapsed().as_secs();
            assert!((silent + 14..=silent + 17).contains(&after), "{after}");
            let why = Error::NoPicture { allowed: true };
            assert_eq!(session.problem(), Some(why));
        };
        let both = async { tokio::join!(answering, watching) };
        let (early, ()) = timeout(Duration::from_secs(60), both)
            .await
            .expect("it waits for ever");
        assert_eq!(early, u32::from(silent > 0), "only the first");
    }
}

/// Nobody can tell the pieces of a file from those of a picture. And a whole picture that fails again and again is none.
#[tokio::test(start_paused = true)]
async fn neither_files_nor_broken_pictures_keep_an_old_one() {
    for (are_whole, limit) in [(false, 118..=123), (true, 13..=20)] {
        let (viewer, host) = opened(1 << 20).await;
        let mut host = host.into_channel();
        let session = ViewerSession::start(viewer, Events::new().0);
        let send = |is_whole: bool, padding: usize| {
            let _ = (host.sender).send_json(MessageType::VideoConfig, &config());
            let size = (padding as u32 + 1).to_be_bytes();
            let start = [0, 0, 0, 1, u8::from(is_whole)];
            let picture = [&start[..], &size, &[7], &vec![0; padding]].concat();
            let _ = host.sender.send(MessageType::VideoFrame, &picture);
        };
        send(true, 0);
        assert!(session.next_picture().await.is_some());
        session.shown();
        session.restart_video();
        let failed = tokio::time::Instant::now();
        let mut asked = 0;
        let answering = async {
            while let Ok((kind, payload)) = host.receiver.receive().await {
                match kind {
                    MessageType::Ping => {
                        let _ = host.sender.send(MessageType::Pong, &payload);
                        // Not whole, so it is only something large that arrives.
                        send(are_whole, if are_whole { 0 } else { 5000 });
                    }
                    MessageType::KeyframeRequest => asked += 1,
                    _ => {}
                }
            }
        };
        let watching = async {
            while session.next_picture().await.is_some() {
                tokio::time::sleep(Duration::from_millis(300)).await;
                session.restart_video();
            }
            let after = failed.elapsed().as_secs();
            assert!(limit.contains(&after), "{after}");
            let why = Error::NoPicture { allowed: true };
            assert_eq!(session.problem(), Some(why));
        };
        let both = async { tokio::join!(answering, watching) };
        timeout(Duration::from_secs(200), both)
            .await
            .expect("it waits for ever");
        if !are_whole {
            assert!((11..=13).contains(&asked), "{asked}");
        }
    }
}

/// Otherwise the viewer would look at nothing until something moves there.
#[tokio::test]
async fn a_dropped_picture_of_a_still_screen_is_sent_again() {
    let (viewer, host) = opened(1 << 20).await;
    let viewer = ViewerSession::start(viewer, Events::new().0);
    let host = HostSession::new(host);
    let studio = Studio::new(host.sender(), 0);
    let video = studio.video.clone();
    tokio::spawn(async move { host.run(&video, &mut Inputs::default()).await });
    studio.drops.store(1, Ordering::SeqCst);
    studio.video.submit(1);
    let picture = soon(viewer.next_picture()).await.unwrap();
    assert!(picture.is_keyframe && number(&picture) == 1);
    // Also one that isn't a keyframe, or the viewer would keep an old picture.
    studio.drops.store(1, Ordering::SeqCst);
    studio.video.submit(2);
    let picture = soon(viewer.next_picture()).await.unwrap();
    assert!(!picture.is_keyframe && number(&picture) == 2);

    // However often it takes. After 20 quick tries it goes on once a second.
    let since = tokio::time::Instant::now();
    studio.drops.store(25, Ordering::SeqCst);
    studio.video.submit(3);
    let slow = Duration::from_secs(30);
    let picture = timeout(slow, viewer.next_picture()).await.unwrap();
    assert_eq!(number(&picture.unwrap()), 3);
    assert_eq!(studio.encoded().len(), 4 + 26);
    assert!(since.elapsed() >= Duration::from_secs(7));
    until(|| studio.video.stage() == Stage::Sent).await;

    // A newer one doesn't wait for that, and the old one never follows it.
    studio.drops.store(usize::MAX, Ordering::SeqCst);
    studio.video.submit(4);
    until(|| studio.video.stage() == Stage::GaveUp).await;
    studio.video.submit(5);
    studio.drops.store(0, Ordering::SeqCst);
    assert_eq!(number(&soon(viewer.next_picture()).await.unwrap()), 5);
}

/// Input goes the other way, so a picture stuck in the network can't hold it up.
#[tokio::test]
async fn input_is_never_blocked_behind_video() {
    let (viewer, host) = opened(1024).await;
    let host = HostSession::new(host);
    let studio = Studio::new(host.sender(), 20_000_000);
    // Nobody reads on the viewer's side, so the picture is stuck.
    let channel = viewer.into_channel();
    studio.video.submit(1);
    until(|| studio.encoded().len() == 1).await;
    let (inputs, video) = (Inputs::default(), studio.video.clone());
    let typed = inputs.0.clone();
    tokio::spawn(async move { host.run(&video, &mut { inputs }).await });
    channel
        .sender
        .send_json(
            MessageType::Key,
            &Key {
                usage: 4,
                down: true,
                is_repeat: false,
                modifiers: 0,
            },
        )
        .unwrap();
    until(|| typed.lock().unwrap().len() == 1).await;
}

/// Whatever a dishonest host sends, the viewer ends the session instead of passing it on.
/// Such as Windows without Microsoft's HEVC extension.
#[tokio::test]
async fn a_viewer_without_hevc_only_gets_h264() {
    let (viewer, host) = opened(1 << 20).await;
    let host = HostSession::new(host);
    let studio = Studio::new(host.sender(), 0);
    let (video, mut inputs) = (studio.video.clone(), Inputs::default());
    let running = tokio::spawn(async move { host.run(&video, &mut inputs).await });
    // The host starts before it knows, as it would when the network is slow.
    studio.video.submit(1);
    until(|| studio.encoded().len() == 1).await;
    let codecs = ["av9", H264].map(String::from).to_vec();
    let session = ViewerSession::showing(viewer, codecs, None, Events::new().0);
    // The screen is still, so the same picture comes again.
    let picture = soon(session.next_picture()).await.unwrap();
    assert_eq!(picture.config.as_ref().unwrap().codec, H264);
    assert_eq!((number(&picture), picture.is_keyframe), (1, true));
    for next in 2..6 {
        studio.video.submit(next);
        let picture = soon(session.next_picture()).await.unwrap();
        assert_eq!((number(&picture), picture.config), (next, None));
    }
    assert_eq!(session.problem(), None);
    drop(session);
    soon(running).await.unwrap();

    // Nothing in common.
    let (viewer, host) = opened(1 << 20).await;
    let host = HostSession::new(host);
    let studio = Studio::new(host.sender(), 0);
    let session = ViewerSession::showing(viewer, vec!["av9".into()], None, Events::new().0);
    let mut inputs = Inputs::default();
    let ended = soon(host.run(&studio.video, &mut inputs)).await;
    assert_eq!(ended, Error::Closed);
    assert!(soon(session.next_picture()).await.is_none());
}

/// H.264 until its better encoder is ready, and that says so by itself.
struct Better {
    again: Arc<Mutex<Option<Again>>>,
    is_ready: Arc<AtomicBool>,
    codec: &'static str,
}

impl Encoder for Better {
    type Picture = u32;
    fn use_codec(&mut self, _: &str) -> bool {
        true
    }
    fn when_better(&mut self, again: Again) {
        *self.again.lock().unwrap() = Some(again);
    }
    fn encode(&mut self, picture: &u32, keyframe: bool) -> Option<EncodedPicture> {
        if self.is_ready.load(Ordering::SeqCst) {
            self.codec = HEVC;
        }
        let data = [&4u32.to_be_bytes()[..], &picture.to_be_bytes()].concat();
        Some(EncodedPicture {
            is_keyframe: keyframe,
            config: VideoConfig {
                codec: self.codec.into(),
                ..config()
            },
            data,
        })
    }
}

#[tokio::test]
async fn a_host_may_change_the_codec_while_the_screen_is_still() {
    let (viewer, host) = opened(1 << 20).await;
    let host = HostSession::new(host);
    let (again, is_ready) = (Arc::default(), Arc::default());
    let better = Better {
        again: Arc::clone(&again),
        is_ready: Arc::clone(&is_ready),
        codec: H264,
    };
    let video = Arc::new(VideoSender::start(better, host.sender()).unwrap());
    let running = video.clone();
    tokio::spawn(async move { host.run(&running, &mut Inputs::default()).await });
    let session = ViewerSession::start(viewer, Events::new().0);
    video.submit(1);
    let picture = soon(session.next_picture()).await.unwrap();
    assert_eq!(picture.config.as_ref().unwrap().codec, H264);
    session.shown();
    is_ready.store(true, Ordering::SeqCst);
    let again = again.lock().unwrap().take().unwrap();
    again();
    // The same picture, whole and in the other codec, with what a decoder needs to be set up again.
    let picture = soon(session.next_picture()).await.unwrap();
    assert_eq!(picture.config.as_ref().unwrap().codec, HEVC);
    assert!(picture.is_keyframe && number(&picture) == 1);
    video.submit(2);
    let picture = soon(session.next_picture()).await.unwrap();
    assert!(!picture.is_keyframe && picture.config.is_none());
    assert_eq!(session.problem(), None);
    // It may come long after the session.
    drop(video);
    again();
}

/// Such as a Mac whose owner hasn't allowed screen recording yet.
#[tokio::test]
async fn a_host_that_cant_show_its_screen_says_why() {
    for (reason, allowed) in [("notAllowed", false), ("failed", true), ("later", true)] {
        let (viewer, host) = opened(1 << 20).await;
        let host = host.into_channel();
        let session = ViewerSession::showing(viewer, vec![H264.into()], None, Events::new().0);
        let reason = reason.into();
        host.sender
            .send_json(MessageType::NoPicture, &NoPicture { reason })
            .unwrap();
        host.sender.close();
        assert!(soon(session.next_picture()).await.is_none());
        assert_eq!(session.problem(), Some(Error::NoPicture { allowed }));
    }
}

/// Its encoder or its screen may hang, so nothing else would ever say so.
#[tokio::test(start_paused = true)]
async fn a_host_without_a_first_picture_says_so_before_the_viewer_gives_up() {
    let (viewer, host) = opened(1 << 20).await;
    let host = HostSession::new(host);
    let studio = Studio::new(host.sender(), 0);
    let session = ViewerSession::start(viewer, Events::new().0);
    let started = tokio::time::Instant::now();
    assert_eq!(studio.video.stage(), Stage::NoScreen);
    let mut inputs = Inputs::default();
    let (ended, picture) =
        tokio::join!(host.run(&studio.video, &mut inputs), session.next_picture());
    assert_eq!(ended, Error::NoPicture { allowed: true });
    assert!(picture.is_none());
    assert_eq!(session.problem(), Some(ended));
    assert!((13..15).contains(&started.elapsed().as_secs()));
}

/// Only the first one is waited for. A still screen brings no other.
#[tokio::test(start_paused = true)]
async fn a_still_screen_goes_on_after_its_first_picture() {
    let (viewer, host) = opened(1 << 20).await;
    let host = HostSession::new(host);
    let studio = Studio::new(host.sender(), 0);
    studio.video.submit(1);
    while studio.video.stage() != Stage::Sent {
        std::thread::sleep(Duration::from_millis(1));
    }
    let session = ViewerSession::start(viewer, Events::new().0);
    let video = studio.video.clone();
    let running = tokio::spawn(async move { host.run(&video, &mut Inputs::default()).await });
    assert_eq!(number(&session.next_picture().await.unwrap()), 1);
    session.shown();
    tokio::time::sleep(Duration::from_secs(30)).await;
    assert!(session.problem().is_none() && !running.is_finished());
}

/// It skips the question, like every message it doesn't know.
#[tokio::test(start_paused = true)]
async fn a_host_that_only_sends_hevc_needs_an_update() {
    let (viewer, host) = opened(1 << 20).await;
    let mut host = host.into_channel();
    let (events, mut heard) = Events::new();
    let session = ViewerSession::showing(viewer, vec![H264.into()], None, events);
    let (kind, request) = host.receiver.receive().await.unwrap();
    assert_eq!(kind, MessageType::VideoRequest);
    assert_eq!(&request[..], br#"{"codecs":["h264"]}"#);
    let started = tokio::time::Instant::now();
    let send = async {
        let picture = [&1u32.to_be_bytes()[..], &[1, 0, 0, 0, 1, 7]].concat();
        host.sender
            .send_json(MessageType::VideoConfig, &config())
            .unwrap();
        host.sender.send(MessageType::VideoFrame, &picture).unwrap();
        let mut kinds = vec![];
        while let Ok((kind, payload)) = host.receiver.receive().await {
            match kind {
                MessageType::Ping => host.sender.send(MessageType::Pong, &payload).unwrap(),
                kind => kinds.push(kind),
            }
        }
        kinds
    };
    let (kinds, picture) = tokio::join!(send, session.next_picture());
    assert!(picture.is_none(), "it can't show that one");
    assert_eq!(kinds, [MessageType::VideoAck], "but it confirms it");
    assert!((5..=7).contains(&started.elapsed().as_secs()));
    assert_eq!(session.problem(), Some(Error::NeedsUpdate));
    while heard.recv().await.unwrap() != Event::Ended {}
}

/// The viewer may ask before the screen has been captured for the first time.
#[tokio::test]
async fn asking_before_the_first_picture_breaks_nothing() {
    let (viewer, host) = opened(1 << 20).await;
    let host = HostSession::new(host);
    let studio = Studio::new(host.sender(), 0);
    let video = studio.video.clone();
    let running = tokio::spawn(async move { host.run(&video, &mut Inputs::default()).await });
    let session = ViewerSession::start(viewer, Events::new().0);
    session.restart_video();
    session.pointer(0.5, 0.5);
    tokio::time::sleep(Duration::from_millis(100)).await;
    studio.video.submit(7);
    let picture = soon(session.next_picture()).await.unwrap();
    assert_eq!((number(&picture), picture.is_keyframe), (7, true));
    drop(session);
    soon(running).await.unwrap();
}

#[tokio::test]
async fn malformed_video_ends_the_session() {
    let frame = |payload: &[u8]| (MessageType::VideoFrame, payload.to_vec());
    let bad_config = |config: VideoConfig| {
        (
            MessageType::VideoConfig,
            serde_json::to_vec(&config).unwrap(),
        )
    };
    for (kind, payload) in [
        frame(&[]),
        frame(&[0, 0, 0, 1, 1]),
        frame(&[0, 0, 0, 1, 1, 0, 0, 0]),
        frame(&[0, 0, 0, 1, 1, 0, 0, 0, 0]),
        frame(&[0, 0, 0, 1, 1, 0, 0, 0, 3, 9, 9]),
        frame(&[0, 0, 0, 1, 1, 0xff, 0xff, 0xff, 0xff, 9, 9]),
        bad_config(VideoConfig {
            codec: "other".into(),
            ..config()
        }),
        bad_config(VideoConfig {
            width: 0,
            ..config()
        }),
        bad_config(VideoConfig {
            height: 1_000_000,
            ..config()
        }),
        bad_config(VideoConfig {
            parameter_sets: vec![],
            ..config()
        }),
        (MessageType::Clipboard, b"not json".to_vec()),
        (MessageType::Key, b"{}".to_vec()),
    ] {
        let (viewer, host) = opened(1 << 20).await;
        let (events, mut heard) = Events::new();
        let viewer = ViewerSession::start(viewer, events);
        let host = host.into_channel();
        host.sender.send(kind, &payload).unwrap();
        assert!(
            soon(viewer.next_picture()).await.is_none(),
            "{kind:?} {payload:?}"
        );
        while soon(heard.recv()).await.unwrap() != Event::Ended {}
    }
}

fn screens(ids: &[u32]) -> Displays {
    let one = |id: &u32| Display {
        id: *id,
        x: 0,
        y: 0,
        width: 640,
        height: 360,
    };
    let displays = ids.iter().map(one).collect();
    Displays { displays }
}

/// What the viewer sends, without what it says about pictures and the line.
async fn done(host: &mut Channel) -> String {
    loop {
        let (kind, payload) = soon(host.receiver.receive()).await.unwrap();
        if !matches!(kind, MessageType::Ping | MessageType::VideoAck) {
            return format!("{kind:?} {}", String::from_utf8_lossy(&payload));
        }
    }
}

/// Unplugging a display is just when several whole pictures come close together.
#[tokio::test]
async fn with_one_display_left_typing_goes_on_whatever_happens_to_its_first_picture() {
    let lists = [screens(&[2]), screens(&[1, 2])];
    let cases = [
        ("replaced", false),
        ("restarted", false),
        ("another is back", true),
        ("another is back before the picture", true),
    ];
    for (what, waits) in cases {
        let (viewer, host) = opened(1 << 20).await;
        let (events, mut heard) = Events::new();
        let viewer = ViewerSession::start(viewer, events);
        let host = host.into_channel();
        let list = |list| (host.sender.send_json(MessageType::Displays, list)).unwrap();
        let show = |sequence: u8, display| {
            let config = VideoConfig {
                display: Some(display),
                ..config()
            };
            let sender = &host.sender;
            sender.send_json(MessageType::VideoConfig, &config).unwrap();
            let picture = [0, 0, 0, sequence, 1, 0, 0, 0, 1, 7];
            sender.send(MessageType::VideoFrame, &picture).unwrap();
        };
        // The viewer has read everything until here.
        let mut settled = async || {
            let text = "here".into();
            (host
                .sender
                .send_json(MessageType::Clipboard, &Clipboard { text }))
            .unwrap();
            while !matches!(soon(heard.recv()).await, Some(Event::Clipboard(_))) {}
        };
        list(&lists[1]);
        show(1, 1);
        soon(viewer.next_picture()).await.unwrap();
        assert!(viewer.show_display(2));
        show(2, 2);
        soon(viewer.next_picture()).await.unwrap();
        viewer.seen(2);
        assert!(viewer.typing_waits());

        list(&lists[0]);
        match what {
            "replaced" => show(3, 2),
            "restarted" => {
                show(3, 2);
                settled().await;
                viewer.restart_video();
            }
            "another is back" => {
                show(3, 2);
                list(&lists[1]);
            }
            _ => list(&lists[1]),
        }
        show(4, 2);
        settled().await;
        let picture = soon(viewer.next_picture()).await.unwrap();
        assert_eq!(picture.sequence, 4, "{what}");
        assert_eq!(viewer.typing_waits(), waits, "{what}");
    }
}

/// An app gives up on a new display only when nothing more of it comes.
#[tokio::test(start_paused = true)]
async fn an_app_can_tell_that_pieces_are_still_coming() {
    let (viewer, host) = opened_slowly().await;
    let host = host.into_channel();
    let viewer = ViewerSession::start(viewer, Events::new().0);
    (host.sender.send_json(MessageType::VideoConfig, &config())).unwrap();
    (host.sender.send(MessageType::VideoFrame, &large(1))).unwrap();
    let mut picture = std::pin::pin!(viewer.next_picture());
    let (started, mut seconds) = (tokio::time::Instant::now(), 0);
    while timeout(Duration::from_secs(1), &mut picture).await.is_err() {
        assert!(viewer.since_piece() < Duration::from_secs(5));
        seconds += 1;
    }
    assert!(seconds > 20 && started.elapsed() > Duration::from_secs(20));
    tokio::time::sleep(Duration::from_secs(6)).await;
    assert!(viewer.since_piece() > Duration::from_secs(5));
}

/// The viewer's whole part of a change from one display to another.
#[tokio::test]
async fn a_viewer_changes_the_display() {
    let (viewer, host) = opened(1 << 20).await;
    let (events, mut heard) = Events::new();
    let viewer = ViewerSession::start(viewer, events);
    let mut host = host.into_channel();
    let show = |host: &Channel, sequence: u8, display| {
        let config = VideoConfig {
            display: Some(display),
            ..config()
        };
        let sender = &host.sender;
        sender.send_json(MessageType::VideoConfig, &config).unwrap();
        let picture = [0, 0, 0, sequence, 1, 0, 0, 0, 1, 7];
        sender.send(MessageType::VideoFrame, &picture).unwrap();
    };
    assert!(!viewer.show_display(1), "there is no list yet");
    let (one, two) = (screens(&[1]), screens(&[1, 2]));
    // Neither of the last two counts.
    for list in [&two, &screens(&[]), &screens(&[3, 3])] {
        (host.sender.send_json(MessageType::Displays, list)).unwrap();
    }
    show(&host, 1, 1);
    let picture = soon(viewer.next_picture()).await.unwrap();
    assert_eq!((picture.config, picture.display), (Some(config()), Some(1)));
    let left = |down| Button {
        x: 0.5,
        y: 0.5,
        button: 0,
        down,
        clicks: 1,
        modifiers: 0,
        display: None,
    };
    let key = |down| Key {
        usage: 4,
        down,
        is_repeat: false,
        modifiers: 0,
    };
    viewer.pointer(0.5, 1.0);
    assert_eq!(
        done(&mut host).await,
        r#"Pointer {"x":0.5,"y":1.0,"display":1}"#
    );

    assert!(!viewer.show_display(3) && viewer.show_display(2));
    assert_eq!(done(&mut host).await, r#"ShowDisplay {"id":2}"#);
    show(&host, 2, 2);
    let picture = soon(viewer.next_picture()).await.unwrap();
    // The decoder goes on as it is.
    assert!(picture.is_keyframe && picture.config.is_none() && picture.display == Some(2));
    // Taken, but not on the screen: only what is let go counts.
    viewer.pointer(0.1, 0.1);
    viewer.button(left(true));
    viewer.button(left(false));
    assert!(done(&mut host).await.contains(r#""down":false"#));
    viewer.seen(2);
    assert!(viewer.shown_display() == Some(2) && viewer.typing_waits());
    viewer.key(key(true));
    viewer.type_text("no");
    viewer.key(key(false));
    assert!(done(&mut host).await.contains(r#""down":false"#));
    viewer.button(left(true));
    let click = done(&mut host).await;
    assert!(click.starts_with("Button") && click.ends_with(r#""display":2}"#));
    viewer.type_text("yes");
    assert_eq!(done(&mut host).await, r#"Text {"text":"yes"}"#);

    // The other one again, and it is the only one that is left.
    viewer.show_display(1);
    done(&mut host).await;
    show(&host, 3, 1);
    soon(viewer.next_picture()).await.unwrap();
    viewer.seen(1);
    assert!(viewer.typing_waits());
    (host.sender.send_json(MessageType::Displays, &one)).unwrap();
    show(&host, 4, 1);
    soon(viewer.next_picture()).await.unwrap();
    assert!(!viewer.typing_waits());

    let mut lists = Vec::new();
    while lists.len() < 2 {
        if let Event::Displays(list) = soon(heard.recv()).await.unwrap() {
            lists.push(list);
        }
    }
    assert_eq!(lists, [two.displays, one.displays]);
}

/// A computer with several displays, seen from the wire. What it does with input is in `typed`.
struct Desk {
    viewer: Channel,
    screens: Arc<Screens>,
    video: Arc<VideoSender<u32>>,
    typed: Arc<Mutex<Vec<String>>>,
}

/// One with this key, or without. They are beside each other.
fn seen(key: &str, x: i32) -> Seen {
    Seen {
        key: (!key.starts_with('?')).then(|| key.into()),
        handle: format!("handle {key}"),
        x,
        y: 0,
        width: 640,
        height: 360,
    }
}

impl Desk {
    async fn start(displays: Vec<Seen>) -> Self {
        Self::painted(displays, None).await
    }

    async fn painted(displays: Vec<Seen>, previews: Option<Arc<Previews>>) -> Self {
        let (viewer, host) = opened(1 << 20).await;
        let mut host = HostSession::new(host);
        let shown = displays[0].handle.clone();
        let screens = Screens::begin(&host.sender(), displays, &shown);
        (host.screens, host.previews) = (Some(screens.clone()), previews);
        let video = Studio::new(host.sender(), 0).video;
        let (inputs, own) = (Inputs::default(), video.clone());
        let typed = inputs.0.clone();
        tokio::spawn(async move { host.run(&own, &mut { inputs }).await });
        let viewer = viewer.into_channel();
        let desk = Self {
            viewer,
            screens,
            video,
            typed,
        };
        until(|| !desk.typed().is_empty()).await;
        desk
    }

    fn typed(&self) -> Vec<String> {
        self.typed.lock().unwrap().clone()
    }

    fn say(&self, kind: MessageType, json: &str) {
        (self.viewer.sender.send(kind, json.as_bytes())).unwrap();
    }

    /// Everything sent before has been looked at.
    async fn settle(&mut self) {
        self.say(MessageType::Ping, "settled");
        loop {
            let (kind, _) = soon(self.viewer.receiver.receive()).await.unwrap();
            if kind == MessageType::Pong {
                return;
            }
        }
    }

    /// The next list, as ids, or the display of the next videoConfig with the number of its picture.
    async fn next(&mut self) -> Result<Vec<u32>, (Option<u32>, u32)> {
        let mut display = None;
        loop {
            let (kind, payload) = soon(self.viewer.receiver.receive()).await.unwrap();
            match kind {
                MessageType::Displays => {
                    let list = Displays::read(&payload).expect("a good list");
                    return Ok(list.displays.iter().map(|one| one.id).collect());
                }
                MessageType::VideoConfig => {
                    let config: VideoConfig = serde_json::from_slice(&payload).unwrap();
                    display = Some(config.display);
                }
                MessageType::VideoFrame if let Some(display) = display => {
                    let number = u32::from_be_bytes(payload[..4].try_into().unwrap());
                    return Err((display, number));
                }
                _ => {}
            }
        }
    }

    /// The platform's part: a picture of this display.
    fn picture(&self, id: u32) {
        let wanted = self.screens.wanted(Duration::ZERO).unwrap();
        let one = wanted.iter().find(|one| one.id == id).expect("wanted");
        self.screens.submit(&self.video, one, id);
    }

    fn confirm(&self, sequence: u32) {
        self.say(
            MessageType::VideoAck,
            &format!(r#"{{"sequence":{sequence}}}"#),
        );
    }
}

const LEFT: &str = r#"{"x":0.5,"y":0.5,"button":0,"down":true,"clicks":1,"modifiers":0"#;
const LET_GO: &str = r#"{"x":0.5,"y":0.5,"button":0,"down":false,"clicks":1,"modifiers":0"#;

#[tokio::test]
async fn the_opened_side_changes_the_display() {
    let mut desk = Desk::start(vec![seen("a", 0), seen("c", 640), seen("b", -640)]).await;
    // The main one first, then from left to right.
    assert_eq!(desk.next().await, Ok(vec![1, 3, 2]));
    desk.picture(1);
    assert_eq!(desk.next().await, Err((Some(1), 1)));
    desk.confirm(1);
    desk.say(MessageType::Text, r#"{"text":"at once"}"#);
    desk.say(MessageType::Button, &format!(r#"{LEFT},"display":1}}"#));
    // None of these is on the list, or can be read.
    for wish in [r#"{"id":9}"#, r#"{"id":0}"#, "{}", ""] {
        desk.say(MessageType::ShowDisplay, wish);
    }
    desk.settle().await;
    assert_eq!(desk.screens.wanted(Duration::ZERO).unwrap().len(), 1);

    // However often somebody asks, there is one more to take pictures of, and the last wish counts.
    for id in [2, 3, 2, 3, 2, 3, 2, 3, 2, 3] {
        desk.say(MessageType::ShowDisplay, &format!(r#"{{"id":{id}}}"#));
    }
    desk.settle().await;
    let wanted = desk.screens.wanted(Duration::ZERO).unwrap();
    assert_eq!(wanted.iter().map(|one| one.id).collect::<Vec<_>>(), [1, 3]);
    let old = wanted[0].clone();
    // Until its picture is there, the old one counts.
    desk.say(MessageType::Pointer, r#"{"x":0,"y":0,"display":1}"#);
    desk.settle().await;
    desk.picture(3);
    assert_eq!(desk.next().await, Err((Some(3), 2)));
    desk.screens.submit(&desk.video, &old, 1);
    let begun = desk.typed().len();
    let last = &desk.typed()[begun - 3..];
    assert!(last[0].starts_with("Pointer"), "{last:?}");
    assert_eq!(last[1..], ["release all", "shows 3 at -640"]);

    // Clicks on the old picture, and typing before the first click here.
    for json in [
        format!(r#"{LEFT},"display":1}}"#),
        format!(r#"{LET_GO},"display":1}}"#),
    ] {
        desk.say(MessageType::Button, &json);
    }
    desk.say(
        MessageType::Scroll,
        r#"{"dx":0,"dy":1,"precise":true,"modifiers":0,"display":1}"#,
    );
    desk.say(MessageType::Text, r#"{"text":"lost"}"#);
    desk.say(
        MessageType::Key,
        r#"{"usage":4,"down":true,"isRepeat":false,"modifiers":0}"#,
    );
    desk.settle().await;
    assert_eq!(desk.typed().len(), begun);
    desk.say(MessageType::Button, &format!(r#"{LEFT},"display":3}}"#));
    desk.say(MessageType::Text, r#"{"text":"kept"}"#);
    // It was pressed here, so it is let go in any case.
    desk.say(MessageType::Button, &format!(r#"{LET_GO},"display":1}}"#));
    desk.settle().await;
    let typed = desk.typed()[begun..].to_vec();
    assert!(
        typed[0].starts_with("Button") && typed.len() == 3,
        "{typed:?}"
    );
    assert_eq!(typed[1..], ["typed kept", "let go 0"]);
    assert_eq!(desk.video.stage(), Stage::Sent);
}

#[tokio::test]
async fn a_display_without_a_picture_is_given_up() {
    let mut desk = Desk::start(vec![seen("a", 0), seen("b", 640)]).await;
    assert_eq!(desk.next().await, Ok(vec![1, 2]));
    desk.picture(1);
    assert_eq!(desk.next().await, Err((Some(1), 1)));
    desk.say(MessageType::ShowDisplay, r#"{"id":2}"#);
    assert_eq!(
        desk.next().await,
        Ok(vec![1, 2]),
        "the list ends the waiting"
    );
    assert_eq!(desk.screens.wanted(Duration::ZERO).unwrap().len(), 1);
    // Whoever takes the wish back hears nothing.
    desk.say(MessageType::ShowDisplay, r#"{"id":2}"#);
    desk.say(MessageType::ShowDisplay, r#"{"id":1}"#);
    desk.settle().await;
    assert_eq!(desk.screens.wanted(Duration::ZERO).unwrap().len(), 1);
    desk.say(MessageType::Text, r#"{"text":"still here"}"#);
    desk.settle().await;
    assert_eq!(desk.typed().last().unwrap(), "typed still here");
}

/// Also for an old viewer, which never says a display.
#[tokio::test]
async fn when_its_display_goes_away_the_session_goes_on_with_the_main_one() {
    let mut desk = Desk::start(vec![seen("a", 0), seen("b", 640)]).await;
    assert_eq!(desk.next().await, Ok(vec![1, 2]));
    desk.picture(1);
    assert_eq!(desk.next().await, Err((Some(1), 1)));
    // No display at all: nobody hears of it, and pictures are still taken.
    desk.screens.see(vec![]);
    assert_eq!(desk.screens.wanted(Duration::ZERO).unwrap().len(), 1);
    desk.say(MessageType::Text, r#"{"text":"as before"}"#);
    desk.settle().await;
    assert_eq!(desk.typed().last().unwrap(), "typed as before");

    let gone = std::time::Instant::now();
    desk.screens.see(vec![seen("b", 0)]);
    assert_eq!(desk.next().await, Ok(vec![2]));
    let before = desk.typed().len();
    let press = |desk: &Desk| {
        desk.say(MessageType::Button, &format!("{LEFT}}}"));
        desk.say(MessageType::Text, r#"{"text":"word"}"#);
    };
    press(&desk);
    desk.settle().await;
    assert_eq!(desk.typed().len(), before);
    let wants = |desk: &Desk| {
        let wanted = desk.screens.wanted(Duration::ZERO).unwrap();
        wanted.iter().any(|one| one.id == 2)
    };
    until(|| wants(&desk)).await;
    assert!(gone.elapsed() >= Duration::from_secs(2));
    desk.picture(2);
    let Err((Some(2), number)) = desk.next().await else {
        panic!("another picture");
    };
    // It hasn't confirmed the new picture, so it may not have seen it.
    let before = desk.typed().len();
    press(&desk);
    desk.settle().await;
    assert_eq!(desk.typed().len(), before);
    // All windows are here now, so typing needs no click.
    desk.confirm(1);
    desk.confirm(number);
    desk.say(MessageType::Text, r#"{"text":"word"}"#);
    press(&desk);
    desk.settle().await;
    let typed = desk.typed()[before..].to_vec();
    assert!(typed.len() == 3 && typed[0] == "typed word", "{typed:?}");

    // The first one comes back under its old number, and nothing changes.
    desk.screens.see(vec![seen("a", 0), seen("b", 640)]);
    assert_eq!(desk.next().await, Ok(vec![1, 2]));
    desk.settle().await;
    let place = desk.typed().last().unwrap().clone();
    assert_eq!(place, "shows 2 at 640");
}

#[tokio::test]
async fn with_one_display_left_typing_goes_on_after_a_whole_picture() {
    let mut desk = Desk::start(vec![seen("a", 0), seen("b", 640)]).await;
    assert_eq!(desk.next().await, Ok(vec![1, 2]));
    desk.picture(1);
    assert_eq!(desk.next().await, Err((Some(1), 1)));
    desk.confirm(1);
    desk.say(MessageType::ShowDisplay, r#"{"id":2}"#);
    desk.settle().await;
    desk.picture(2);
    assert_eq!(desk.next().await, Err((Some(2), 2)));
    desk.confirm(2);
    desk.screens.see(vec![seen("b", 0)]);
    assert_eq!(desk.next().await, Ok(vec![2]));
    // The same display, and whole all the same.
    let Err((Some(2), number)) = desk.next().await else {
        panic!("another picture");
    };
    let before = desk.typed().len();
    desk.say(MessageType::Text, r#"{"text":"too early"}"#);
    desk.confirm(number);
    desk.say(MessageType::Text, r#"{"text":"now"}"#);
    desk.settle().await;
    assert_eq!(desk.typed()[before..], ["typed now"]);
}

/// Paints 480 pixels wide, except for the display `c`, which sleeps. Writes down which one it painted and when.
type Painted = Arc<Mutex<Vec<(String, std::time::Instant)>>>;

fn painter(takes: Duration) -> (Arc<Previews>, Painted) {
    let painted = Painted::default();
    let own = painted.clone();
    let previews = Previews::new(move |handle| {
        (own.lock().unwrap()).push((handle.into(), std::time::Instant::now()));
        std::thread::sleep(takes);
        (handle != "handle c").then(|| Pixels::new(480, 2, vec![90; 480 * 2 * 3]).unwrap())
    });
    (previews, painted)
}

/// The next small picture: of which display, and how many bytes.
async fn small(desk: &mut Desk) -> (u32, usize) {
    loop {
        let (kind, payload) = soon(desk.viewer.receiver.receive()).await.unwrap();
        if kind == MessageType::Preview {
            let id = u32::from_be_bytes(payload[..4].try_into().unwrap());
            return (id, payload.len() - 4);
        }
    }
}

#[tokio::test]
async fn the_opened_side_paints_one_small_picture_after_the_other() {
    let (previews, painted) = painter(Duration::from_millis(100));
    let three = || vec![seen("a", 0), seen("b", 640), seen("c", 1280)];
    let mut desk = Desk::painted(three(), Some(previews.clone())).await;
    let mut other = Desk::painted(three(), Some(previews)).await;
    let names = || -> Vec<String> {
        let painted = painted.lock().unwrap();
        painted.iter().map(|(name, _)| name.clone()).collect()
    };
    for wish in [r#"{"id":9}"#, r#"{"id":0}"#, "{}", "", "1"] {
        desk.say(MessageType::PreviewRequest, wish);
    }
    desk.settle().await;
    assert!(names().is_empty(), "nobody may ask for these");

    desk.say(MessageType::PreviewRequest, r#"{"id":2}"#);
    until(|| names().len() == 1).await;
    // While it is being made, one more waits: the last.
    for id in [1, 2, 3, 1, 2, 3, 1, 2, 3, 3] {
        desk.say(MessageType::PreviewRequest, &format!(r#"{{"id":{id}}}"#));
    }
    let (id, bytes) = small(&mut desk).await;
    assert!(id == 2 && (100..=32_768).contains(&bytes), "{id} {bytes}");
    assert_eq!(small(&mut desk).await, (3, 0), "it sleeps");
    assert_eq!(names(), ["handle b", "handle c"]);

    // Both sessions together stay below the limits, also for the same display.
    desk.say(MessageType::PreviewRequest, r#"{"id":2}"#);
    other.say(MessageType::PreviewRequest, r#"{"id":2}"#);
    assert_eq!(
        (small(&mut desk).await.0, small(&mut other).await.0),
        (2, 2)
    );
    let painted = painted.lock().unwrap().clone();
    let times: Vec<_> = (painted.iter().filter(|(name, _)| name == "handle b"))
        .map(|(_, at)| *at)
        .collect();
    assert_eq!(times.len(), 3);
    let nearly = |least: u64| Duration::from_millis(least - 10);
    assert!(times.windows(2).all(|two| two[1] - two[0] >= nearly(2000)));
    assert!((painted.windows(2)).all(|two| two[1].1 - two[0].1 >= nearly(250)));
}

#[tokio::test]
async fn a_change_of_the_display_comes_before_a_small_picture() {
    let (previews, painted) = painter(Duration::ZERO);
    let mut desk = Desk::painted(vec![seen("a", 0), seen("b", 640)], Some(previews)).await;
    desk.picture(1);
    desk.say(MessageType::ShowDisplay, r#"{"id":2}"#);
    desk.say(MessageType::PreviewRequest, r#"{"id":1}"#);
    desk.settle().await;
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(painted.lock().unwrap().is_empty());
    desk.picture(2);
    assert_eq!(small(&mut desk).await.0, 1);
}

/// It hangs, or breaks. The session goes on, and the answer is that there is none.
#[tokio::test]
async fn a_small_picture_that_fails_is_none() {
    for hangs in [true, false] {
        let previews = Previews::new(move |_| {
            assert!(hangs, "it breaks");
            std::thread::sleep(Duration::from_millis(1500));
            Some(Pixels::plain([1, 2, 3]))
        });
        let mut desk = Desk::painted(vec![seen("a", 0)], Some(previews)).await;
        desk.say(MessageType::PreviewRequest, r#"{"id":1}"#);
        assert_eq!(small(&mut desk).await, (1, 0));
        desk.settle().await;
    }
}

/// Another viewer's picture is being made, then it isn't this display's turn yet, then a slow one is being made. Nothing hangs.
#[tokio::test]
async fn a_small_picture_that_waits_twice_still_comes() {
    let painted = Painted::default();
    let own = painted.clone();
    let previews = Previews::new(move |handle| {
        (own.lock().unwrap()).push((handle.into(), std::time::Instant::now()));
        let takes = if handle == "handle a" { 300 } else { 2600 };
        std::thread::sleep(Duration::from_millis(takes));
        Some(Pixels::plain([1, 2, 3]))
    });
    let two = || vec![seen("a", 0), seen("b", 640)];
    let desk = Desk::painted(two(), Some(previews.clone())).await;
    let mut other = Desk::painted(two(), Some(previews)).await;
    desk.say(MessageType::PreviewRequest, r#"{"id":1}"#);
    until(|| painted.lock().unwrap().len() == 1).await;
    let start = tokio::time::Instant::now();
    other.say(MessageType::PreviewRequest, r#"{"id":1}"#);
    // Before the same display may be painted again, and it takes until long after that.
    tokio::time::sleep_until(start + Duration::from_millis(1100)).await;
    desk.say(MessageType::PreviewRequest, r#"{"id":2}"#);
    let (id, bytes) = small(&mut other).await;
    assert!(id == 1 && bytes > 0, "{id} {bytes}");
    let painted = painted.lock().unwrap();
    let names: Vec<_> = painted.iter().map(|(name, _)| name.as_str()).collect();
    assert_eq!(names, ["handle a", "handle b", "handle a"]);
}

/// Both real sides.
#[tokio::test]
async fn a_viewer_gets_small_pictures_while_the_choice_is_open() {
    let (viewer, host) = opened(1 << 20).await;
    let (events, mut heard) = Events::new();
    let viewer = ViewerSession::start(viewer, events);
    let mut host = HostSession::new(host);
    let (previews, painted) = painter(Duration::ZERO);
    let list = vec![seen("a", 0), seen("b", 640), seen("c", 1280)];
    let screens = Screens::begin(&host.sender(), list, "handle a");
    (host.screens, host.previews) = (Some(screens.clone()), Some(previews));
    let video = Studio::new(host.sender(), 0).video;
    let own = video.clone();
    tokio::spawn(async move { host.run(&own, &mut Inputs::default()).await });
    let wanted = screens.wanted(Duration::ZERO).unwrap();
    screens.submit(&video, &wanted[0], 1);
    soon(viewer.next_picture()).await.unwrap();
    let mut next = async || loop {
        match soon(heard.recv()).await.unwrap() {
            Event::Preview(display, width) => return (display, width),
            Event::Ended => panic!("it ended"),
            _ => {}
        }
    };
    assert!(painted.lock().unwrap().is_empty(), "nobody has opened it");
    viewer.show_previews(true);
    viewer.show_previews(true);
    // Not the one that is shown.
    assert_eq!(next().await, (2, Some(480)));
    assert_eq!(next().await, (3, None));
    // Another display comes.
    let (mut list, new) = (vec![seen("a", 0), seen("b", 640)], seen("d", 1920));
    list.push(new);
    screens.see(list);
    let mut both = [next().await, next().await];
    both.sort();
    assert_eq!(both, [(2, Some(480)), (4, Some(480))]);
    viewer.show_previews(false);
    let count = painted.lock().unwrap().len();
    screens.see(vec![seen("a", 0), seen("b", 640)]);
    tokio::time::sleep(Duration::from_millis(2500)).await;
    assert_eq!(painted.lock().unwrap().len(), count, "it is closed");
}

/// Its monitor says its name only when it is awake, so it gets another id before there is a picture.
#[tokio::test]
async fn a_display_that_changes_its_id_before_the_first_picture_can_be_used() {
    let mut desk = Desk::start(vec![seen("?", 0)]).await;
    assert_eq!(desk.next().await, Ok(vec![1]));
    desk.screens.see(vec![seen("a", 0)]);
    assert_eq!(desk.next().await, Ok(vec![2]));
    until(|| !desk.screens.wanted(Duration::ZERO).unwrap().is_empty()).await;
    desk.picture(2);
    let Err((Some(2), number)) = desk.next().await else {
        panic!("another picture");
    };
    desk.confirm(number);
    let before = desk.typed().len();
    desk.say(MessageType::Button, &format!(r#"{LEFT},"display":2}}"#));
    desk.say(MessageType::Text, r#"{"text":"word"}"#);
    desk.settle().await;
    let typed = desk.typed()[before..].to_vec();
    assert!(typed.len() == 2 && typed[1] == "typed word", "{typed:?}");
}

/// A loose cable, or a new resolution. The window that gets the keys may be on the one that is back.
#[tokio::test]
async fn a_display_that_is_away_for_a_moment_does_not_let_typing_go_on() {
    let both = || vec![seen("a", 0), seen("b", 640)];
    // Either the display that is shown goes away, or the one with that window.
    for (left, id) in [(seen("a", 0), 1), (seen("b", 0), 2)] {
        let mut desk = Desk::start(both()).await;
        assert_eq!(desk.next().await, Ok(vec![1, 2]));
        desk.picture(1);
        assert_eq!(desk.next().await, Err((Some(1), 1)));
        desk.confirm(1);
        desk.say(MessageType::ShowDisplay, r#"{"id":2}"#);
        desk.settle().await;
        desk.picture(2);
        assert_eq!(desk.next().await, Err((Some(2), 2)));
        desk.confirm(2);

        desk.screens.see(vec![left]);
        assert_eq!(desk.next().await, Ok(vec![id]));
        if id == 2 {
            assert_eq!(desk.next().await, Err((Some(2), 3)), "a whole picture");
        }
        desk.screens.see(both());
        assert_eq!(desk.next().await, Ok(vec![1, 2]));
        desk.settle().await;
        desk.confirm(3);
        desk.say(MessageType::Text, r#"{"text":"secret"}"#);
        desk.settle().await;
        let typed = desk.typed();
        assert!(
            !typed.iter().any(|line| line == "typed secret"),
            "{typed:?}"
        );
    }
}

/// Two that say the same about themselves can't be told apart once one is gone.
#[tokio::test]
async fn an_id_never_goes_to_another_display() {
    let mut desk = Desk::start(vec![seen("a", 0), seen("?", 640)]).await;
    assert_eq!(desk.next().await, Ok(vec![1, 2]));
    let mut twin = seen("b", 1280);
    twin.handle = "another".into();
    desk.screens.see(vec![seen("a", 0)]);
    assert_eq!(desk.next().await, Ok(vec![1]));
    desk.screens.see(vec![seen("a", 0), seen("?", 640)]);
    assert_eq!(
        desk.next().await,
        Ok(vec![1, 3]),
        "nobody knows whether it is the same"
    );
    desk.screens.see(vec![seen("a", 0), seen("b", 640)]);
    assert_eq!(desk.next().await, Ok(vec![1, 4]));
    desk.screens
        .see(vec![seen("a", 0), seen("b", 640), twin.clone()]);
    assert_eq!(desk.next().await, Ok(vec![1, 5, 6]));
    desk.screens.see(vec![seen("a", 0), twin]);
    assert_eq!(desk.next().await, Ok(vec![1, 7]));
    let many = (0..20).map(|number| seen(&format!("m{number}"), number * 640));
    let mut many: Vec<Seen> = many.collect();
    many.push(seen("a", 99_000));
    desk.screens.see(many);
    let list = desk.next().await.unwrap();
    assert!(
        list.len() == 16 && list[0] != 1 && list.contains(&1),
        "{list:?}"
    );
}

/// A newer viewer may ask for a display, or a message may be damaged. Neither ends a session.
#[tokio::test]
async fn what_makes_no_sense_about_displays_is_skipped() {
    let (viewer, host) = opened(1 << 20).await;
    let viewer = ViewerSession::start(viewer, Events::new().0);
    let host = host.into_channel();
    for payload in [&b"{}"[..], b""] {
        host.sender.send(MessageType::Displays, payload).unwrap();
    }
    (host.sender.send_json(MessageType::VideoConfig, &config())).unwrap();
    let picture = [0, 0, 0, 0, 1, 0, 0, 0, 1, 7];
    host.sender.send(MessageType::VideoFrame, &picture).unwrap();
    assert!(soon(viewer.next_picture()).await.is_some());
    // This one never sent a list, so it hears nothing it doesn't know.
    let mut host = host;
    viewer.pointer(0.5, 1.0);
    assert_eq!(done(&mut host).await, r#"Pointer {"x":0.5,"y":1.0}"#);

    let (viewer, host) = opened(1 << 20).await;
    let host = HostSession::new(host);
    let studio = Studio::new(host.sender(), 0);
    let (inputs, video) = (Inputs::default(), studio.video.clone());
    let typed = inputs.0.clone();
    tokio::spawn(async move { host.run(&video, &mut { inputs }).await });
    let viewer = viewer.into_channel();
    for payload in [&br#"{"id":1}"#[..], b"{}", b""] {
        (viewer.sender.send(MessageType::ShowDisplay, payload)).unwrap();
    }
    let pointer = br#"{"x":0.5,"y":2,"display":1}"#;
    viewer.sender.send(MessageType::Pointer, pointer).unwrap();
    until(|| typed.lock().unwrap().len() == 1).await;
    let there = "Pointer { x: 0.5, y: 1.0, display: Some(1) }";
    assert_eq!(*typed.lock().unwrap(), [there]);
}

/// A host that ignores the window can't fill the viewer's memory.
#[tokio::test]
async fn a_flood_of_pictures_is_held_back() {
    let (viewer, host) = opened(4096).await;
    let viewer = ViewerSession::start(viewer, Events::new().0);
    let host = host.into_channel();
    host.sender
        .send_json(MessageType::VideoConfig, &config())
        .unwrap();
    let mut picture = vec![0, 0, 0, 0, 1, 0, 0, 0x27, 0x10];
    picture.resize(9 + 10_000, 7);
    for sequence in 0..200_u8 {
        picture[3] = sequence;
        picture[4] = u8::from(sequence == 0);
        host.sender.send(MessageType::VideoFrame, &picture).unwrap();
    }
    tokio::time::sleep(Duration::from_millis(100)).await;
    // They wait on the host's side and still arrive in order once there is room.
    for sequence in 0..200 {
        assert_eq!(
            soon(viewer.next_picture()).await.unwrap().sequence,
            sequence
        );
    }
}

/// A fresh keyframe makes everything before it pointless.
#[tokio::test]
async fn a_keyframe_replaces_the_pictures_still_waiting() {
    let (viewer, host) = opened(1 << 20).await;
    let viewer = ViewerSession::start(viewer, Events::new().0);
    let mut host = host.into_channel();
    host.sender
        .send_json(MessageType::VideoConfig, &config())
        .unwrap();
    for (sequence, flags) in [(1, 1), (2, 0), (3, 1)] {
        host.sender
            .send(
                MessageType::VideoFrame,
                &[0, 0, 0, sequence, flags, 0, 0, 0, 1, 9],
            )
            .unwrap();
    }
    let mut confirmed = Vec::new();
    while confirmed.len() < 2 {
        if let (MessageType::VideoAck, payload) = soon(host.receiver.receive()).await.unwrap() {
            confirmed.push(
                serde_json::from_slice::<VideoAck>(&payload)
                    .unwrap()
                    .sequence,
            );
        }
    }
    assert_eq!(confirmed, [1, 2]);
    let picture = soon(viewer.next_picture()).await.unwrap();
    assert!(picture.sequence == 3 && picture.config.is_some());
}

/// Makes a picture as big as the number it gets, or as its share allows. The rest comes with the repeats.
struct Fitting {
    adapts: bool,
    bits: u32,
    last: u32,
    left: usize,
    made: Arc<Mutex<Vec<(u32, u32)>>>,
}

impl Encoder for Fitting {
    type Picture = u32;
    fn use_codec(&mut self, _: &str) -> bool {
        true
    }
    fn aim(&mut self, bits_per_second: u32) {
        self.bits = bits_per_second;
    }
    fn adapts(&self) -> bool {
        self.adapts
    }
    fn encode(&mut self, picture: &u32, keyframe: bool) -> Option<EncodedPicture> {
        if *picture != self.last {
            (self.last, self.left) = (*picture, *picture as usize);
        }
        let share = self.left.min(self.bits as usize / 8 / 60);
        self.left -= share;
        self.made.lock().unwrap().push((*picture, self.bits));
        let nal = vec![7; share + 1];
        Some(EncodedPicture {
            is_keyframe: keyframe,
            config: config(),
            data: [&(nal.len() as u32).to_be_bytes()[..], &nal].concat(),
        })
    }
}

/// Text has to be sharp once nothing moves, on every line.
#[tokio::test]
async fn a_still_picture_comes_again_until_it_is_whole() {
    for (is_relayed, adapts) in [(true, true), (false, true), (true, false)] {
        let (viewer, host) = opened(1 << 20).await;
        let host = HostSession::new(host);
        let made = Arc::<Mutex<Vec<_>>>::default();
        let encoder = Fitting {
            adapts,
            bits: 0,
            last: 0,
            left: 0,
            made: Arc::clone(&made),
        };
        if is_relayed {
            host.sender().set_relayed();
        }
        let video = Arc::new(VideoSender::start(encoder, host.sender()).unwrap());
        let running = video.clone();
        tokio::spawn(async move { host.run(&running, &mut Inputs::default()).await });
        let session = ViewerSession::start(viewer, Events::new().0);
        let taking = async { while session.next_picture().await.is_some() {} };
        let watching = async {
            let made = || made.lock().unwrap().clone();
            let most = if is_relayed { RELAY_BITS } else { MOST_BITS };
            video.submit(200_000);
            until(|| made() == [(200_000, most)]).await;
            if !adapts {
                tokio::time::sleep(Duration::from_millis(500)).await;
                assert_eq!(made().len(), 1);
                return;
            }
            // 33 KB of it at first, or 83, the rest at once when nothing moves. And that ends.
            until(|| made().len() == 11).await;
            assert!(made()[1..].iter().all(|one| *one == (200_000, MOST_BITS)));
            tokio::time::sleep(Duration::from_millis(500)).await;
            assert_eq!(made().len(), 11);
            // Something new comes first, however small. Each blink of a cursor gets a few, not a long row.
            for blink in 1..=4 {
                video.submit(300 + blink);
                until(|| made().len() == 11 * (blink as usize + 1)).await;
                assert_eq!(made()[11 * blink as usize], (300 + blink, most));
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
            assert_eq!(made().len(), 55);
        };
        tokio::select! {
            () = taking => panic!("the session ended"),
            () = watching => {}
        }
        assert_eq!(session.problem(), None);
    }
}

/// While the viewer takes nothing, a place stays free for the next new picture.
#[tokio::test]
async fn repeats_never_take_the_last_place() {
    let (viewer, host) = opened(1 << 20).await;
    let host = HostSession::new(host);
    host.sender().set_relayed();
    let made = Arc::<Mutex<Vec<_>>>::default();
    let encoder = Fitting {
        adapts: true,
        bits: 0,
        last: 0,
        left: 0,
        made: Arc::clone(&made),
    };
    let video = Arc::new(VideoSender::start(encoder, host.sender()).unwrap());
    let running = video.clone();
    tokio::spawn(async move { host.run(&running, &mut Inputs::default()).await });
    let _session = ViewerSession::start(viewer, Events::new().0);
    let made = || made.lock().unwrap().clone();
    video.submit(200_000);
    until(|| made().len() == 2).await;
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(made().len(), 2);
    video.submit(5);
    until(|| made().len() == 3).await;
    assert_eq!(made()[2], (5, RELAY_BITS));
}

/// Passes everything on, but only `bits` a second, and each piece `delay` later.
fn narrow(
    mut from: impl AsyncReadExt + Unpin + Send + 'static,
    mut to: impl AsyncWriteExt + Unpin + Send + 'static,
    bits: f64,
    delay: Duration,
) {
    let (pieces, mut coming) = mpsc::channel::<(tokio::time::Instant, Vec<u8>)>(1000);
    tokio::spawn(async move {
        let (mut piece, mut free) = ([0; 1024], tokio::time::Instant::now());
        while let Ok(count @ 1..) = from.read(&mut piece).await {
            free = free.max(tokio::time::Instant::now())
                + Duration::from_secs_f64(count as f64 * 8.0 / bits);
            let sent = pieces.send((free + delay, piece[..count].to_vec())).await;
            if sent.is_err() {
                return;
            }
            tokio::time::sleep_until(free).await;
        }
    });
    tokio::spawn(async move {
        while let Some((at, piece)) = coming.recv().await {
            tokio::time::sleep_until(at).await;
            if to.write_all(&piece).await.is_err() {
                return;
            }
        }
    });
}

/// The real sender on a narrow line, as through the relay: moving pictures get smaller, nothing piles up, and once the screen stands
/// still all of it arrives.
#[tokio::test(flavor = "multi_thread")]
async fn on_a_narrow_line_pictures_get_smaller_and_a_still_one_gets_everything() {
    let pipe = || tokio::io::duplex(2048);
    let ((near, near_end), (far_end, far)) = (pipe(), pipe());
    let (from_viewer, to_viewer) = tokio::io::split(near_end);
    let (from_host, to_host) = tokio::io::split(far_end);
    let delay = Duration::from_millis(15);
    narrow(from_viewer, to_host, 50e6, delay);
    narrow(from_host, to_viewer, 3e6, delay);
    let (viewer, host, ..) = opened_over(near, far).await;
    let host = HostSession::new(host);
    host.sender().set_relayed();
    let made = Arc::<Mutex<Vec<_>>>::default();
    let encoder = Fitting {
        adapts: true,
        bits: 0,
        last: 0,
        left: 0,
        made: Arc::clone(&made),
    };
    let video = Arc::new(VideoSender::start(encoder, host.sender()).unwrap());
    let running = video.clone();
    tokio::spawn(async move { host.run(&running, &mut Inputs::default()).await });
    let session = ViewerSession::start(viewer, Events::new().0);
    let arrived = AtomicUsize::new(0);
    let taking = async {
        while let Some(picture) = session.next_picture().await {
            arrived.fetch_add(picture.data.len(), Ordering::Relaxed);
        }
    };
    let watching = async {
        for picture in 0..300 {
            video.submit(200_000 + picture);
            tokio::time::sleep(Duration::from_millis(16)).await;
        }
        let bits = made.lock().unwrap().last().unwrap().1;
        assert_eq!(bits, 4_000_000);
        // All of the last one, piece by piece.
        let share = |one: &(u32, u32)| (one.0 == 200_299).then_some(one.1 as usize / 8 / 60);
        until(|| {
            let made = made.lock().unwrap();
            made.iter().filter_map(share).sum::<usize>() >= 200_299
        })
        .await;
        // Something new doesn't wait behind a pile of them.
        let (before, first) = (arrived.load(Ordering::Relaxed), made.lock().unwrap().len());
        video.submit(7);
        until(|| made.lock().unwrap().iter().any(|one| one.0 == 7)).await;
        let at = made.lock().unwrap().iter().position(|one| one.0 == 7);
        // At most one that was already being made, and one just before `submit`.
        assert!(at.unwrap() <= first + 2, "{at:?} {first}");
        until(|| arrived.load(Ordering::Relaxed) > before).await;
    };
    tokio::select! {
        () = taking => panic!("the session ended"),
        () = watching => {}
    }
    assert_eq!(session.problem(), None);
}
