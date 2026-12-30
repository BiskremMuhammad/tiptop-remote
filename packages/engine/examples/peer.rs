//! One end of a connection, for `RustInteropTests` in RemoteKit: Swift runs this and opens it, or is opened by it.
//!
//! Reads one line of JSON (`Scenario`), and writes one with the port if it is the host, then one with what happened. After
//! opening it decodes each message it gets into the Rust type, encodes that again and sends it back, until `releaseAll`.
//! With `pictures` it runs a real session instead: as the viewer until that many arrived, as the host until the viewer leaves.

#[path = "../tests/support/mod.rs"]
mod support;

use std::{io::Write, path::PathBuf, sync::Arc, time::Duration};

use base64::{Engine, engine::general_purpose::STANDARD};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use serde_json::json;
use support::*;
use tiptop_engine::{message::*, *};
use tokio::{net::TcpListener, sync::mpsc};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Scenario {
    /// Connects there. Without it this is the host.
    port: Option<u16>,
    secret: String,
    device_secret: String,
    /// What the other side announces, for pairing with it.
    id: Option<String>,
    /// Who this side already trusts.
    peers: Vec<Peer>,
    /// The viewer keys of the devices on the account's list, as base64. May be some of `peers`, or others.
    #[serde(default)]
    account: Vec<String>,
    pin: Option<PinRecord>,
    /// The person dismisses the biometric prompt and types these.
    typed: Option<Vec<String>>,
    /// What the person says about the code, on either side.
    agrees: bool,
    pictures: Option<u32>,
    /// Runs a real session for files instead: sends the first, lets the other side fetch the second, and fetches what is copied there.
    files: Option<Files>,
}

#[derive(Deserialize)]
struct Files {
    inbox: PathBuf,
    send: PathBuf,
    copied: PathBuf,
}

/// Tells about files that are done.
struct Listening(mpsc::UnboundedSender<FileNews>);

impl SessionEvents for Listening {
    fn preview(&self, _: u32, _: Option<SmallPicture>) -> Result<(), PlatformError> {
        Ok(())
    }
    fn files_copied(&self, id: u32, count: u32, name: String) -> Result<(), PlatformError> {
        let _ = self.0.send(FileNews::Copied { id, count, name });
        Ok(())
    }
    fn displays(&self, _: Vec<Display>) -> Result<(), PlatformError> {
        Ok(())
    }
    fn files_moved(&self, progress: FileProgress) -> Result<(), PlatformError> {
        let _ = self.0.send(FileNews::Moved(progress));
        Ok(())
    }
    fn clipboard(&self, _: String) -> Result<(), PlatformError> {
        Ok(())
    }
    fn round_trip(&self, _: f64) -> Result<(), PlatformError> {
        Ok(())
    }
    fn ended(&self) -> Result<(), PlatformError> {
        Ok(())
    }
}

struct Silent;

impl SessionEvents for Silent {
    fn preview(&self, _: u32, _: Option<SmallPicture>) -> Result<(), PlatformError> {
        Ok(())
    }
    fn files_copied(&self, _: u32, _: u32, _: String) -> Result<(), PlatformError> {
        Ok(())
    }
    fn displays(&self, _: Vec<Display>) -> Result<(), PlatformError> {
        Ok(())
    }
    fn files_moved(&self, _: FileProgress) -> Result<(), PlatformError> {
        Ok(())
    }
    fn clipboard(&self, _: String) -> Result<(), PlatformError> {
        Ok(())
    }
    fn round_trip(&self, _: f64) -> Result<(), PlatformError> {
        Ok(())
    }
    fn ended(&self) -> Result<(), PlatformError> {
        Ok(())
    }
}

#[tokio::main]
async fn main() {
    let mut line = String::new();
    std::io::stdin().read_line(&mut line).unwrap();
    let scenario: Scenario = serde_json::from_str(&line).unwrap();
    let key = SoftwareKey::from_secret(&STANDARD.decode(&scenario.secret).unwrap());
    let device_key = SoftwareKey::from_secret(&STANDARD.decode(&scenario.device_secret).unwrap());
    let peers = no_devices();
    for Peer {
        key,
        name,
        device_key,
        look,
        ..
    } in scenario.peers
    {
        peers.trust(&key, name, device_key, look).unwrap();
    }
    // Who may open this side, and whose PIN it takes over.
    let mut devices = peers.all();
    for key in &scenario.account {
        let key = STANDARD.decode(key).unwrap();
        if !devices.iter().any(|peer| peer.key == key) {
            let listed = no_devices().trust(&key, "Listed".into(), None, None);
            devices.push(listed.unwrap());
        }
        for peer in devices.iter_mut().filter(|peer| peer.key == key) {
            peer.from_account = true;
        }
    }
    let devices = stored_devices(&devices);
    let pin = Arc::new(PinStore::open(stored(scenario.pin)).unwrap());
    let person = Person::new(
        Some(scenario.agrees),
        scenario
            .typed
            .iter()
            .flatten()
            .map(|digits| PinAnswer::Pin {
                digits: digits.clone(),
            }),
    );
    let owner = Owner::new(
        if scenario.agrees {
            PairingAnswer::Allow
        } else {
            PairingAnswer::Closed
        },
        Duration::ZERO,
    );
    let timeout = Duration::from_secs(10);

    let result = if let Some(port) = scenario.port {
        let picked = match peers.all().pop() {
            Some(known) => Picked::Known(known.key),
            None => Picked::New(scenario.id.unwrap_or_default()),
        };
        let viewer = ViewerAuthenticator {
            key: if scenario.typed.is_some() {
                dismissed(&key)
            } else {
                key
            },
            device_key,
            name: "Rust".into(),
            hosts: peers.clone(),
            devices: devices.clone(),
            pin: pin.clone(),
            prompts: person.clone(),
            timeout,
        };
        viewer
            .authenticate(tcp::connect("127.0.0.1", port).await.unwrap(), &picked)
            .await
    } else {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        say(&json!({ "port": listener.local_addr().unwrap().port() }));
        let stream = listener.accept().await.unwrap().0;
        tcp::prepare(&stream).unwrap();
        let host = HostAuthenticator {
            viewer_key: SoftwareKey::new(),
            key,
            name: "Rust".into(),
            look: Some("desktop".into()),
            system: HostSystem::here(),
            devices: devices.clone(),
            pin: pin.clone(),
            prompts: owner.clone(),
            visits: None,
            timeout,
        };
        host.authenticate(stream).await
    };

    let codes = [
        person.codes.lock().unwrap().clone(),
        owner.codes.lock().unwrap().clone(),
    ]
    .concat();
    // The viewer learns computers, and the host learns devices.
    let trusted = if scenario.port.is_some() {
        &peers
    } else {
        &devices
    };
    let mut report = json!({ "code": codes.first(), "asked": person.questions().len(), "pin": pin.record(), "peers": trusted.all() });
    match result {
        Err(error) => report["error"] = format!("{error:?}").into(),
        Ok(opened) => {
            report["opened"] = opened.peer.name.clone().into();
            match scenario.pictures {
                None if let Some(files) = scenario.files => {
                    report["input"] = trade(opened, files, scenario.port.is_some()).await.into()
                }
                Some(count) if scenario.port.is_some() => {
                    report["bytes"] = watch(opened, count).await.into()
                }
                Some(count) => report["input"] = show(opened, count).await.into(),
                None => say_back(opened.into_channel()).await,
            }
        }
    }
    say(&report);
    // Exiting now would take the last message with it. An app that keeps running doesn't have to think about this.
    tokio::time::sleep(Duration::from_secs(2)).await;
}

fn say(line: &impl Serialize) {
    println!("{}", serde_json::to_string(line).unwrap());
    std::io::stdout().flush().unwrap();
}

/// Takes pictures as a real app would.
async fn watch(opened: Opened, count: u32) -> usize {
    let session = ViewerSession::start(opened, Arc::new(Silent));
    let mut bytes = 0;
    for number in 0..count {
        let picture = session.next_picture().await.expect("the session ended");
        assert_eq!(picture.is_keyframe, number == 0);
        assert_eq!(picture.config.is_some(), number == 0);
        assert!(picture.data.starts_with(&[0, 0, 0, 1]));
        bytes += picture.data.len();
        session.shown();
    }
    session.leave();
    bytes
}

/// Sends and gets files until the other side leaves. Returns how each transfer ended.
async fn trade(opened: Opened, files: Files, is_viewer: bool) -> Vec<String> {
    let (news, mut told) = mpsc::unbounded_channel();
    let mut ended = Vec::new();
    // What can be fetched.
    let mut note = |new| match new {
        FileNews::Moved(progress) => {
            let way = if progress.is_sending { "sent" } else { "got" };
            match progress.state {
                FileState::Moving => {}
                FileState::Done { .. } => ended.push(format!("{way} {}", progress.name)),
                FileState::Stopped { why } => ended.push(format!("{way} {why:?}")),
            }
            None
        }
        FileNews::Copied { id, .. } => Some(id),
    };
    if is_viewer {
        let codecs = vec![HEVC.into(), H264.into()];
        let session =
            ViewerSession::showing(opened, codecs, Some(files.inbox), Arc::new(Listening(news)));
        let transfers = session.files().unwrap();
        // Whatever is fetched is offered again at once, under a new number. A person wouldn't press Save twice either.
        let mut has_fetched = false;
        transfers.send(vec![Outgoing::Path(files.send)]);
        loop {
            tokio::select! {
                new = told.recv() => match new.map(&mut note) {
                    Some(Some(id)) if !has_fetched => {
                        has_fetched = true;
                        transfers.fetch(id);
                    }
                    Some(_) => {}
                    None => break,
                },
                // Or the session ends after 15 seconds, because nobody sees anything.
                Some(_) = session.next_picture() => session.shown(),
            }
        }
    } else {
        let mut session = HostSession::new(opened);
        let transfers = FileTransfers::start(session.sender(), true, files.inbox, move |new| {
            let _ = news.send(new);
        });
        let transfers = Arc::new(transfers.unwrap());
        transfers.copied(vec![files.copied]);
        session.files = Some(transfers);
        show_numbers(session).await;
        while let Some(new) = told.recv().await {
            note(new);
        }
    }
    ended
}

/// Shows this many pictures, one byte each, and writes down what the viewer does.
async fn show(opened: Opened, count: u32) -> Vec<String> {
    struct Pretend;
    impl Encoder for Pretend {
        type Picture = u8;
        fn use_codec(&mut self, codec: &str) -> bool {
            codec == HEVC
        }
        fn encode(&mut self, picture: &u8, keyframe: bool) -> Option<EncodedPicture> {
            let config = VideoConfig {
                codec: "hevc".into(),
                width: 640,
                height: 360,
                parameter_sets: vec![vec![1], vec![2], vec![3]],
                display: None,
            };
            Some(EncodedPicture {
                is_keyframe: keyframe,
                config,
                data: vec![0, 0, 0, 1, *picture],
            })
        }
    }
    struct Diary(Vec<String>);
    impl HostInput for Diary {
        fn pointer(&mut self, pointer: Pointer) {
            self.0.push(format!("{pointer:?}"));
        }
        fn button(&mut self, button: Button) {
            self.0.push(format!("{button:?}"));
        }
        fn scroll(&mut self, scroll: Scroll) {
            self.0.push(format!("{scroll:?}"));
        }
        fn key(&mut self, key: Key) {
            self.0.push(format!("{key:?}"));
        }
        fn text(&mut self, text: String) {
            self.0.push(format!("typed {text}"));
        }
        fn release_all(&mut self) {
            self.0.push("ReleaseAll".into());
        }
        fn clipboard(&mut self, text: String) {
            self.0.push(text);
        }
    }
    let session = HostSession::new(opened);
    let video = Arc::new(VideoSender::start(Pretend, session.sender()).unwrap());
    let screen = video.clone();
    tokio::spawn(async move {
        for number in 0..count {
            screen.submit(number as u8);
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
    });
    session.sender().send_clipboard("from Rust".into());
    let mut diary = Diary(Vec::new());
    session.run(&video, &mut diary).await;
    diary.0
}

async fn say_back(mut channel: Channel) {
    fn again<T: DeserializeOwned + Serialize>(payload: &[u8]) -> Vec<u8> {
        serde_json::to_vec(&serde_json::from_slice::<T>(payload).unwrap()).unwrap()
    }
    while let Ok((kind, payload)) = channel.receiver.receive().await {
        let answer = match kind {
            MessageType::VideoConfig => again::<VideoConfig>(&payload),
            MessageType::VideoAck => again::<VideoAck>(&payload),
            MessageType::Pointer => again::<Pointer>(&payload),
            MessageType::Button => again::<Button>(&payload),
            MessageType::Scroll => again::<Scroll>(&payload),
            MessageType::Key => again::<Key>(&payload),
            MessageType::Clipboard => again::<Clipboard>(&payload),
            MessageType::Displays => again::<Displays>(&payload),
            MessageType::ShowDisplay => again::<ShowDisplay>(&payload),
            MessageType::PreviewRequest => again::<PreviewRequest>(&payload),
            MessageType::Preview => payload.to_vec(),
            _ => payload.to_vec(),
        };
        channel.sender.send(kind, &answer).unwrap();
        if kind == MessageType::ReleaseAll {
            return;
        }
    }
}
