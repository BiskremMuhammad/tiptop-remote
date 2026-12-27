//! Fetching a computer's wallpaper without opening it. The same cases as `WallpaperVisitTests` in Swift.

mod support;

use std::{collections::HashMap, sync::Arc, time::Duration};

use serde_json::{Value, json};
use support::*;
use tiptop_engine::{message::*, *};
use tokio::{io::duplex, task::JoinHandle, time::timeout};

const WAIT: Duration = Duration::from_secs(10);
const PIN: &str = "246810";

/// With a lot in it, so that it takes more than one piece.
fn painted() -> Pixels {
    let mut state = 1u32;
    let mut noise = || {
        state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        (state >> 24) as u8
    };
    Pixels::new(400, 250, (0..300_000).map(|_| noise()).collect()).unwrap()
}

fn wallpaper() -> WallpaperFile {
    WallpaperFile::new(&PlainJpeg::from_pixels(painted()).unwrap())
}

/// A computer with a phone on its list, and every file it keeps.
struct Studio {
    key: Arc<SoftwareKey>,
    phone: Arc<SoftwareKey>,
    phone_device: Arc<SoftwareKey>,
    files: Arc<Memory>,
    devices: Arc<PeerStore>,
    pin: Arc<PinStore>,
    visits: Arc<WallpaperVisits>,
}

impl Studio {
    fn new() -> Self {
        Self::with(WallpaperVisits::default())
    }

    fn with(visits: WallpaperVisits) -> Self {
        let files = Arc::new(Memory::default());
        let studio = Self {
            key: SoftwareKey::new(),
            phone: SoftwareKey::new(),
            phone_device: SoftwareKey::new(),
            devices: Arc::new(PeerStore::devices(files.clone()).unwrap()),
            pin: Arc::new(PinStore::open(files.clone()).unwrap()),
            files,
            visits: Arc::new(visits),
        };
        studio.pin.adopt(Some(quick_record(PIN, 0.0))).unwrap();
        studio.trust_phone();
        studio.visits.show(Some(wallpaper()));
        studio
    }

    fn trust_phone(&self) {
        self.trust(&self.phone, &self.phone_device);
    }

    fn trust(&self, key: &SoftwareKey, device_key: &SoftwareKey) {
        let device_key = Some(device_key.public());
        self.devices
            .trust(&key.public(), "Phone".into(), device_key, None)
            .unwrap();
    }

    fn kept(&self) -> HashMap<String, Vec<u8>> {
        self.files.0.lock().unwrap().clone()
    }

    fn host(&self) -> HostAuthenticator {
        HostAuthenticator {
            key: self.key.clone(),
            name: "Studio".into(),
            look: None,
            system: None,
            devices: self.devices.clone(),
            pin: self.pin.clone(),
            // Says yes to everything.
            prompts: Owner::new(PairingAnswer::Allow, Duration::ZERO),
            visits: Some(self.visits.clone()),
            timeout: Duration::from_secs(30),
        }
    }

    /// A caller that says whatever the test wants. Has read hostAuth.
    async fn call(&self) -> (Channel, HostAuth, JoinHandle<Result<Opened, Error>>) {
        self.call_to(self.host()).await
    }

    async fn call_to(
        &self,
        host: HostAuthenticator,
    ) -> (Channel, HostAuth, JoinHandle<Result<Opened, Error>>) {
        let (near, far) = duplex(1 << 20);
        let ended = tokio::spawn(async move { host.authenticate(far).await });
        let mut channel = Channel::connect(near).await.unwrap();
        let (kind, payload) = channel.receiver.receive().await.unwrap();
        assert_eq!(kind, MessageType::HostAuth);
        (channel, serde_json::from_slice(&payload).unwrap(), ended)
    }

    fn request(&self, channel: &Channel, have: Option<Vec<u8>>) -> WallpaperRequest {
        self.request_as(&self.phone, &self.phone_device, channel, have)
    }

    fn request_as(
        &self,
        key: &SoftwareKey,
        device_key: &SoftwareKey,
        channel: &Channel,
        have: Option<Vec<u8>>,
    ) -> WallpaperRequest {
        WallpaperRequest {
            key: key.public(),
            signature: device_key.signature(&proof::wallpaper(channel, &self.key.public())),
            have,
        }
    }

    /// Has the first piece, and hasn't confirmed it.
    async fn halfway(&self) -> (Channel, JoinHandle<Result<Opened, Error>>) {
        let (mut channel, _, ended) = self.call().await;
        let request = self.request(&channel, None);
        channel
            .sender
            .send_json(MessageType::WallpaperRequest, &request)
            .unwrap();
        assert_eq!(next(&mut channel).await, Some(MessageType::Wallpaper));
        assert_eq!(next(&mut channel).await, Some(MessageType::WallpaperData));
        (channel, ended)
    }

    /// All of it. `None` when the computer hung up before the end.
    async fn fetch(&self, have: Option<Vec<u8>>) -> Option<(WallpaperAnswer, Vec<u8>)> {
        let (mut channel, _, ended) = self.call().await;
        let request = self.request(&channel, have);
        let sent = channel
            .sender
            .send_json(MessageType::WallpaperRequest, &request);
        sent.unwrap();
        let (kind, payload) = channel.receiver.receive().await.ok()?;
        assert_eq!(kind, MessageType::Wallpaper);
        let answer: WallpaperAnswer = serde_json::from_slice(&payload).unwrap();
        let mut bytes = vec![];
        let filled = (answer.size.unwrap_or(0) as usize).next_multiple_of(65_536);
        while bytes.len() < filled {
            let (kind, payload) = channel.receiver.receive().await.unwrap();
            assert_eq!((kind, payload.len()), (MessageType::WallpaperData, 16_384));
            bytes.extend_from_slice(&payload);
            let pieces = (bytes.len() / 16_384) as u32;
            let ack = WallpaperAck { pieces };
            channel
                .sender
                .send_json(MessageType::WallpaperAck, &ack)
                .unwrap();
        }
        assert_eq!(channel.receiver.receive().await.err(), Some(Error::Closed));
        assert_eq!(error(ended).await, Error::Closed);
        Some((answer, bytes))
    }
}

async fn next(channel: &mut Channel) -> Option<MessageType> {
    let message = timeout(WAIT, channel.receiver.receive()).await;
    message.expect("no answer").ok().map(|(kind, _)| kind)
}

/// How the computer's side ended. An opened one is never what we want here.
async fn error(ended: JoinHandle<Result<Opened, Error>>) -> Error {
    let result = timeout(WAIT, ended).await.expect("it goes on").unwrap();
    result.err().expect("IT WAS OPENED")
}

fn is_unexpected(error: &Error, kind: MessageType) -> bool {
    let why = format!("unexpected {kind:?}");
    *error == Error::Broken { why }
}

fn malformed() -> Error {
    let why = "malformed message".into();
    Error::Broken { why }
}

// MARK: Never an opened computer

/// The most important one. Everything here is as good as it gets: signed by the right key, for this connection, and the owner
/// says yes to all.
#[tokio::test]
async fn after_the_request_every_other_message_ends_it() {
    let all: Vec<_> = (0..=255).filter_map(MessageType::from_byte).collect();
    assert!(all.len() > 30);
    for kind in all {
        if kind == MessageType::WallpaperAck {
            continue;
        }
        // A new one each time, because a device gets only ten pictures in an hour.
        let studio = Studio::new();
        let before = studio.kept();
        let (mut channel, ended) = studio.halfway().await;
        let host = studio.key.public();
        let (key, device_key) = (&studio.phone, &studio.phone_device);
        let as_json = |value: Value| serde_json::to_vec(&value).unwrap();
        let payload = match kind {
            MessageType::Unlock => as_json(json!(Unlock {
                key: key.public(),
                signature: key.signature(&proof::unlock(&channel, &host)),
                device_key: Some(SoftwareKey::new().public()),
                pin: Some(quick_record("111111", -5.0)),
            })),
            MessageType::PinRequest => as_json(json!(PinRequest {
                key: key.public(),
                signature: device_key.signature(&proof::pin_request(&channel, &host)),
            })),
            MessageType::PinProof => as_json(json!(PinProof {
                proof: studio
                    .pin
                    .record()
                    .unwrap()
                    .proof(PIN, &proof::pin(&channel, &host))
                    .unwrap(),
            })),
            MessageType::PairRequest => as_json(json!(PairRequest {
                name: "New".into(),
                key: SoftwareKey::new().public(),
            })),
            MessageType::WallpaperRequest => as_json(json!(studio.request(&channel, None))),
            _ => b"{}".to_vec(),
        };
        channel.sender.send(kind, &payload).unwrap();
        let error = error(ended).await;
        assert!(is_unexpected(&error, kind), "{kind:?}: {error}");
        // Nothing more came: no `accepted`, and no other piece.
        assert_eq!(next(&mut channel).await, None, "{kind:?}");
        assert!(studio.kept() == before, "{kind:?} changed something");
    }
}

#[tokio::test]
async fn the_request_is_only_allowed_first() {
    let studio = Studio::new();
    // While the PIN is being typed.
    let (mut channel, _, ended) = studio.call().await;
    let message = proof::pin_request(&channel, &studio.key.public());
    let request = PinRequest {
        key: studio.phone.public(),
        signature: studio.phone_device.signature(&message),
    };
    channel
        .sender
        .send_json(MessageType::PinRequest, &request)
        .unwrap();
    assert_eq!(next(&mut channel).await, Some(MessageType::PinChallenge));
    let request = studio.request(&channel, None);
    channel
        .sender
        .send_json(MessageType::WallpaperRequest, &request)
        .unwrap();
    let ended = error(ended).await;
    assert!(is_unexpected(&ended, MessageType::WallpaperRequest));
    assert_eq!(next(&mut channel).await, None);

    // While the code is on the screen.
    let mut host = studio.host();
    host.prompts = Owner::new(PairingAnswer::Allow, WAIT);
    let (mut channel, _, ended) = studio.call_to(host).await;
    let request = PairRequest {
        name: "New".into(),
        key: SoftwareKey::new().public(),
    };
    channel
        .sender
        .send_json(MessageType::PairRequest, &request)
        .unwrap();
    let request = studio.request(&channel, None);
    channel
        .sender
        .send_json(MessageType::WallpaperRequest, &request)
        .unwrap();
    let ended = error(ended).await;
    assert!(is_unexpected(&ended, MessageType::WallpaperRequest));
    assert_eq!(next(&mut channel).await, None);
    assert_eq!(studio.devices.all().len(), 1);
}

/// Strangers get small messages only, and a visitor stays one of them.
#[tokio::test]
async fn a_visit_never_allows_large_messages() {
    let studio = Studio::new();
    let (channel, ended) = studio.halfway().await;
    let large = vec![b' '; 70_000];
    channel
        .sender
        .send(MessageType::WallpaperAck, &large)
        .unwrap();
    let why = "frame too large".into();
    assert_eq!(error(ended).await, Error::Broken { why });
}

/// While it opens a computer the viewer doesn't take these either.
#[tokio::test]
async fn the_viewer_takes_no_wallpaper_while_opening() {
    use MessageType::{Wallpaper, WallpaperAck, WallpaperData, WallpaperRequest};
    for kind in [Wallpaper, WallpaperData, WallpaperAck, WallpaperRequest] {
        let studio = Studio::new();
        let hosts = no_devices();
        let known = hosts.trust(&studio.key.public(), "Studio".into(), None, None);
        known.unwrap();
        let viewer = ViewerAuthenticator {
            key: studio.phone.clone(),
            device_key: studio.phone_device.clone(),
            name: "Phone".into(),
            hosts,
            pin: no_pin(),
            prompts: Person::new(Some(true), []),
            timeout: WAIT,
        };
        let (near, far) = duplex(1 << 20);
        let fake = async {
            let mut channel = Channel::accept(far).await.unwrap();
            let auth = HostAuth {
                name: "Studio".into(),
                key: studio.key.public(),
                signature: studio.key.signature(&proof::host(&channel)),
                look: None,
                wallpaper: Some(true),
                system: None,
            };
            channel
                .sender
                .send_json(MessageType::HostAuth, &auth)
                .unwrap();
            assert_eq!(next(&mut channel).await, Some(MessageType::Unlock));
            channel.sender.send(kind, b"{}").unwrap();
            channel
        };
        let picked = Picked::Known(studio.key.public());
        let (opened, _channel) = tokio::join!(viewer.authenticate(near, &picked), fake);
        assert!(is_unexpected(&opened.err().unwrap(), kind));
    }
}

// MARK: What a visit brings

#[tokio::test]
async fn a_visit_brings_the_picture_and_nothing_else() {
    let studio = Studio::new();
    let before = studio.kept();
    let (answer, bytes) = studio.fetch(None).await.unwrap();
    let size = answer.size.unwrap() as usize;
    assert!(size > 65_536 && answer.sign.is_none() && answer.light_bar.is_none());
    let picture = PlainJpeg::new(bytes[..size].to_vec()).unwrap();
    assert_eq!(picture.size(), (400, 250));
    let fingerprint = WallpaperFile::new(&picture).fingerprint().to_vec();
    assert_eq!(answer.fingerprint, Some(fingerprint.clone()));
    assert!(bytes[size..].iter().all(|byte| *byte == 0));
    assert!(studio.kept() == before);

    // The same one isn't sent again.
    let (answer, bytes) = studio.fetch(Some(fingerprint.clone())).await.unwrap();
    assert_eq!(answer.fingerprint, Some(fingerprint.clone()));
    assert!(answer.size.is_none() && bytes.is_empty());
    let (answer, _) = studio.fetch(Some(vec![0; 32])).await.unwrap();
    assert!(answer.size.is_some());

    // There is none, or it isn't shown.
    studio.visits.show(None);
    let (answer, _) = studio.fetch(Some(fingerprint)).await.unwrap();
    assert_eq!(answer, WallpaperAnswer::default());
}

#[tokio::test]
async fn a_start_sign_comes_in_the_same_file() {
    let studio = Studio::new();
    let picture = PlainJpeg::from_pixels(painted()).unwrap();
    let blank = |side: usize| Pixels::new(side as u32, side as u32, vec![200; side * side * 3]);
    let sign = PlainJpeg::from_pixels(blank(96).unwrap()).unwrap();
    let file = WallpaperFile::with_sign(&picture, &sign).unwrap();
    studio.visits.show(Some(file));
    let (answer, bytes) = studio.fetch(None).await.unwrap();
    let (size, signs) = (answer.size.unwrap() as usize, answer.sign.unwrap() as usize);
    assert!(answer.light_bar.is_none());
    assert!(bytes[..size - signs] == *picture.data() && bytes[size - signs..size] == *sign.data());

    let other = PlainJpeg::from_pixels(blank(95).unwrap()).unwrap();
    assert!(WallpaperFile::with_sign(&picture, &other).is_none());
}

/// With or without a sign, and nothing at all while it isn't known.
#[tokio::test]
async fn a_pc_says_whether_its_bar_is_light() {
    let studio = Studio::new();
    for bar in [Some(true), Some(false), None] {
        studio.visits.show_bar(bar);
        let (answer, _) = studio.fetch(None).await.unwrap();
        assert!(answer.size.is_some() && answer.sign.is_none());
        assert_eq!(answer.light_bar, bar);
        // Without the picture too: that one didn't change.
        let (same, _) = studio.fetch(answer.fingerprint).await.unwrap();
        assert!(same.fingerprint.is_some() && same.size.is_none());
        assert_eq!(same.light_bar, bar);
    }
    studio.visits.show_bar(Some(true));
    studio.visits.show(None);
    let (answer, _) = studio.fetch(None).await.unwrap();
    assert_eq!(answer, WallpaperAnswer::default());
}

#[tokio::test]
async fn an_older_version_offers_nothing() {
    let studio = Studio::new();
    let (_channel, auth, _) = studio.call().await;
    assert_eq!(auth.wallpaper, Some(true));
    let mut host = studio.host();
    host.visits = None;
    let (channel, auth, ended) = studio.call_to(host).await;
    assert_eq!(auth.wallpaper, None);
    let request = studio.request(&channel, None);
    channel
        .sender
        .send_json(MessageType::WallpaperRequest, &request)
        .unwrap();
    let ended = error(ended).await;
    assert!(is_unexpected(&ended, MessageType::WallpaperRequest));
}

/// The computer has only just started. The time runs by itself while everybody waits.
#[tokio::test(start_paused = true)]
async fn a_picture_that_is_not_ready_is_waited_for() {
    let mut studio = Studio::new();
    studio.visits = Arc::default();
    // With the time that a device really gives it, which is longer than the computer waits.
    let me = || WallpaperVisitor {
        timeout: WallpaperVisitor::LONGEST,
        ..visitor(&studio.phone, &studio.phone_device)
    };
    let after = async |seconds: f64, file: Option<WallpaperFile>| {
        tokio::time::sleep(Duration::from_secs_f64(seconds)).await;
        studio.visits.show(file);
    };
    let (_channel, auth, _) = studio.call().await;
    assert_eq!(auth.wallpaper, Some(true));

    // Never ready: a failed visit, and no answer.
    let started = tokio::time::Instant::now();
    let news = studio.visit_as(studio.host(), me(), None).await;
    assert_eq!(news, Err(Error::Closed));
    assert_eq!(started.elapsed().as_secs(), 10);

    let started = tokio::time::Instant::now();
    let visit = studio.visit_as(studio.host(), me(), None);
    let (news, ()) = tokio::join!(visit, after(9.5, Some(wallpaper())));
    assert!(matches!(news, Ok(WallpaperNews::Picture(_))));
    assert_eq!(started.elapsed().as_secs(), 9);
    // One that is there isn't waited for.
    studio.visits.prepare();
    let news = studio.visit_as(studio.host(), me(), None).await;
    assert!(matches!(news, Ok(WallpaperNews::Picture(_))));

    // Turned off, it is still offered, and the answer says that there is none. So the device deletes the one it has.
    studio.visits.show(None);
    let (_channel, auth, _) = studio.call().await;
    assert_eq!(auth.wallpaper, Some(true));
    let started = tokio::time::Instant::now();
    let news = studio.visit_as(studio.host(), me(), None).await;
    assert_eq!(news, Ok(WallpaperNews::Nothing));
    assert_eq!(started.elapsed().as_secs(), 0);
    // On again, and off while somebody waits.
    studio.visits.prepare();
    let visit = studio.visit_as(studio.host(), me(), None);
    let (news, ()) = tokio::join!(visit, after(1.0, None));
    assert_eq!(news, Ok(WallpaperNews::Nothing));
    assert_eq!(started.elapsed().as_secs(), 1);
}

/// While the computer waits for its picture, the same rules hold as afterwards.
#[tokio::test(start_paused = true)]
async fn waiting_allows_nothing_and_ends_when_it_has_to() {
    let mut studio = Studio::new();
    studio.visits = Arc::default();
    let ask = async || {
        let (channel, _, ended) = studio.call().await;
        let request = studio.request(&channel, None);
        let sent = (channel.sender).send_json(MessageType::WallpaperRequest, &request);
        sent.unwrap();
        tokio::time::sleep(Duration::from_secs(1)).await;
        assert!(!ended.is_finished());
        (channel, ended)
    };
    for kind in [MessageType::Unlock, MessageType::WallpaperAck] {
        let (mut channel, ended) = ask().await;
        channel.sender.send(kind, b"{}").unwrap();
        assert!(is_unexpected(&error(ended).await, kind));
        assert_eq!(next(&mut channel).await, None);
    }

    // It counts as a visit.
    let (first, ended) = ask().await;
    let (mut second, _, refused) = studio.call().await;
    let request = studio.request(&second, None);
    let sent = (second.sender).send_json(MessageType::WallpaperRequest, &request);
    sent.unwrap();
    assert_eq!(error(refused).await, Error::Closed);
    assert_eq!(next(&mut second).await, None);
    // When the device hangs up, its place is free at once.
    let started = tokio::time::Instant::now();
    drop(first);
    assert_eq!(error(ended).await, Error::Closed);
    // Removed.
    let (mut channel, ended) = ask().await;
    studio.devices.remove(&studio.phone.public()).unwrap();
    assert_eq!(error(ended).await, Error::Closed);
    assert_eq!(next(&mut channel).await, None);
    assert_eq!(
        started.elapsed().as_secs(),
        1,
        "not only when the time is up"
    );
    // It gets another device key, and then the picture is ready.
    studio.trust_phone();
    let (mut channel, ended) = ask().await;
    studio.trust(&studio.phone, &SoftwareKey::new());
    studio.visits.show(Some(wallpaper()));
    assert_eq!(error(ended).await, Error::Closed);
    assert_eq!(next(&mut channel).await, None);
}

// MARK: Who may

#[tokio::test]
async fn strangers_and_wrong_keys_get_nothing() {
    use DenialReason::{BadSignature, UnknownDevice};
    let studio = Studio::new();
    let (stranger, old) = (SoftwareKey::new(), SoftwareKey::new());
    // On the list, but from before there were device keys.
    let known = studio
        .devices
        .trust(&old.public(), "Old".into(), None, None);
    known.unwrap();
    let cases = [
        (&stranger, &studio.phone_device, UnknownDevice),
        (&studio.phone, &stranger, BadSignature),
        // Not even by the key that opens it.
        (&studio.phone, &studio.phone, BadSignature),
        (&old, &old, BadSignature),
    ];
    for (key, device_key, reason) in cases {
        let (mut channel, _, ended) = studio.call().await;
        let request = studio.request_as(key, device_key, &channel, None);
        channel
            .sender
            .send_json(MessageType::WallpaperRequest, &request)
            .unwrap();
        assert_eq!(error(ended).await, Error::Denied { reason });
        assert_eq!(next(&mut channel).await, Some(MessageType::Denied));
        assert_eq!(next(&mut channel).await, None);
    }
}

#[tokio::test]
async fn a_signature_fits_one_connection_one_host_and_one_purpose() {
    let studio = Studio::new();
    let host = studio.key.public();
    let other = studio.call().await.0;
    type Message<'a> = &'a dyn Fn(&Channel) -> Vec<u8>;
    let messages: [Message; 3] = [
        &|_| proof::wallpaper(&other, &host),
        &|channel| proof::wallpaper(channel, &SoftwareKey::new().public()),
        &|channel| proof::pin_request(channel, &host),
    ];
    for message in messages {
        let (channel, _, ended) = studio.call().await;
        let mut request = studio.request(&channel, None);
        request.signature = studio.phone_device.signature(&message(&channel));
        channel
            .sender
            .send_json(MessageType::WallpaperRequest, &request)
            .unwrap();
        let reason = DenialReason::BadSignature;
        assert_eq!(error(ended).await, Error::Denied { reason });
    }
}

#[tokio::test]
async fn removed_or_with_another_key_it_ends() {
    let studio = Studio::new();
    // At once, without waiting for the next confirmation.
    let (mut channel, ended) = studio.halfway().await;
    studio.devices.remove(&studio.phone.public()).unwrap();
    assert_eq!(error(ended).await, Error::Closed);
    assert_eq!(next(&mut channel).await, None);

    studio.trust_phone();
    let (mut channel, ended) = studio.halfway().await;
    studio.trust(&studio.phone, &SoftwareKey::new());
    let ack = WallpaperAck { pieces: 1 };
    channel
        .sender
        .send_json(MessageType::WallpaperAck, &ack)
        .unwrap();
    assert_eq!(error(ended).await, Error::Closed);
    assert_eq!(next(&mut channel).await, None);
}

/// The owner doesn't want to share the wallpaper any more.
#[tokio::test]
async fn turned_off_all_visits_end_at_once() {
    let studio = Studio::new();
    let (mut channel, ended) = studio.halfway().await;
    studio.visits.show(None);
    studio.visits.end_all();
    assert_eq!(error(ended).await, Error::Closed);
    assert_eq!(next(&mut channel).await, None);
    // The next one hears that there is none, and later ones get the picture again.
    let (answer, bytes) = studio.fetch(None).await.unwrap();
    assert!(answer.fingerprint.is_none() && bytes.is_empty());
    studio.visits.show(Some(wallpaper()));
    assert!(!studio.fetch(None).await.unwrap().1.is_empty());
}

/// Its owner removes the device while somebody types the PIN on it.
#[tokio::test]
async fn a_device_that_is_removed_while_it_types_is_sent_away() {
    let studio = Studio::new();
    let (mut channel, _, ended) = studio.call().await;
    let message = proof::pin_request(&channel, &studio.key.public());
    let request = PinRequest {
        key: studio.phone.public(),
        signature: studio.phone_device.signature(&message),
    };
    channel
        .sender
        .send_json(MessageType::PinRequest, &request)
        .unwrap();
    assert_eq!(next(&mut channel).await, Some(MessageType::PinChallenge));
    studio.devices.remove(&studio.phone.public()).unwrap();
    let reason = DenialReason::UnknownDevice;
    assert_eq!(error(ended).await, Error::Denied { reason });
}

// MARK: Limits

#[tokio::test]
async fn two_at_a_time_and_one_for_each_device() {
    let studio = Studio::new();
    let (second, third) = (SoftwareKey::new(), SoftwareKey::new());
    for key in [&second, &third] {
        studio.trust(key, key);
    }
    /// Stops after the first piece and stays.
    async fn stay(
        studio: &Studio,
        key: &SoftwareKey,
        device_key: &SoftwareKey,
    ) -> Option<(Channel, JoinHandle<Result<Opened, Error>>)> {
        let (mut channel, _, ended) = studio.call().await;
        let request = studio.request_as(key, device_key, &channel, None);
        let sent = channel
            .sender
            .send_json(MessageType::WallpaperRequest, &request);
        sent.unwrap();
        next(&mut channel).await?;
        next(&mut channel).await?;
        Some((channel, ended))
    }
    let (phone, own) = (&studio.phone, &studio.phone_device);
    let (one, ended) = stay(&studio, phone, own).await.unwrap();
    assert!(
        stay(&studio, phone, own).await.is_none(),
        "the same device twice"
    );
    let two = stay(&studio, &second, &second).await;
    assert!(two.is_some());
    assert!(
        stay(&studio, &third, &third).await.is_none(),
        "a third device"
    );
    drop(one);
    error(ended).await;
    assert!(
        stay(&studio, &third, &third).await.is_some(),
        "there is room again"
    );
}

#[tokio::test(start_paused = true)]
async fn ten_pictures_in_an_hour() {
    let studio = Studio::new();
    for _ in 0..10 {
        assert!(studio.fetch(None).await.is_some());
    }
    assert!(studio.fetch(None).await.is_none());
    let have = wallpaper().fingerprint().to_vec();
    assert!(
        studio.fetch(Some(have)).await.is_some(),
        "asking isn't a picture"
    );
    tokio::time::sleep(Duration::from_secs(3601)).await;
    assert!(studio.fetch(None).await.is_some());
}

/// Whoever confirms nothing is out after 15 seconds. Whoever is only slow has the time for one visit, not the longer one for typing
/// a PIN.
#[tokio::test(start_paused = true)]
async fn a_visit_has_its_own_time_limits() {
    let studio = Studio::new();
    for (confirms, limit) in [(false, 15), (true, 60)] {
        let mut host = studio.host();
        host.timeout = OPEN_TIMEOUT;
        let (mut channel, _, ended) = studio.call_to(host).await;
        let request = studio.request(&channel, None);
        let started = tokio::time::Instant::now();
        channel
            .sender
            .send_json(MessageType::WallpaperRequest, &request)
            .unwrap();
        let ended =
            tokio::spawn(async move { (ended.await.unwrap().err(), started.elapsed().as_secs()) });
        let mut pieces = 0;
        // Not with `next` or `error`, which wait for less than the limits.
        while let Ok((kind, _)) = channel.receiver.receive().await {
            if confirms && kind == MessageType::WallpaperData {
                tokio::time::sleep(Duration::from_secs(14)).await;
                pieces += 1;
                let ack = WallpaperAck { pieces };
                let _ = channel.sender.send_json(MessageType::WallpaperAck, &ack);
            }
        }
        assert_eq!(ended.await.unwrap(), (Some(Error::TimedOut), limit));
    }
}

/// Neither before it says who it is, nor after the question.
#[tokio::test(start_paused = true)]
async fn a_silent_computer_is_given_up_soon() {
    let studio = Studio::new();
    for says_who in [false, true] {
        let (near, far) = duplex(1 << 20);
        let key = studio.key.clone();
        let silent = tokio::spawn(async move {
            let mut channel = Channel::accept(far).await.unwrap();
            if says_who {
                let auth = HostAuth {
                    name: "Studio".into(),
                    key: key.public(),
                    look: None,
                    wallpaper: Some(true),
                    system: None,
                    signature: key.signature(&proof::host(&channel)),
                };
                channel
                    .sender
                    .send_json(MessageType::HostAuth, &auth)
                    .unwrap();
            }
            while channel.receiver.receive().await.is_ok() {}
        });
        let me = WallpaperVisitor {
            timeout: WallpaperVisitor::LONGEST,
            ..visitor(&studio.phone, &studio.phone_device)
        };
        let started = tokio::time::Instant::now();
        let news = me.visit(near, &studio.key.public(), None).await;
        assert_eq!(news, Err(Error::TimedOut));
        assert_eq!(started.elapsed().as_secs(), 15);
        silent.await.unwrap();
    }
}

#[tokio::test]
async fn confirmations_have_to_fit() {
    let studio = Studio::new();
    for pieces in [json!(0), json!(2), json!(-1), json!("1")] {
        let (channel, ended) = studio.halfway().await;
        let ack = json!({ "pieces": pieces });
        channel
            .sender
            .send_json(MessageType::WallpaperAck, &ack)
            .unwrap();
        assert_eq!(error(ended).await, malformed());
    }
    for length in [0, 31, 33] {
        let (channel, _, ended) = studio.call().await;
        let request = studio.request(&channel, Some(vec![0; length]));
        channel
            .sender
            .send_json(MessageType::WallpaperRequest, &request)
            .unwrap();
        assert_eq!(error(ended).await, malformed());
    }
}

// MARK: The device that shows it

/// A computer that was taken over: says these after a proper hostAuth and the request.
async fn visited(says: Vec<(MessageType, Vec<u8>)>, have: Vec<u8>) -> Result<WallpaperNews, Error> {
    let key = SoftwareKey::new();
    let device_key = SoftwareKey::new();
    let (near, far) = duplex(1 << 20);
    let fake = async {
        let mut channel = Channel::accept(far).await.unwrap();
        let auth = HostAuth {
            name: "Studio".into(),
            key: key.public(),
            signature: key.signature(&proof::host(&channel)),
            look: None,
            wallpaper: Some(true),
            system: None,
        };
        channel
            .sender
            .send_json(MessageType::HostAuth, &auth)
            .unwrap();
        let first = next(&mut channel).await;
        assert_eq!(first, Some(MessageType::WallpaperRequest));
        for (kind, payload) in says {
            channel.sender.send(kind, &payload).unwrap();
        }
        channel
    };
    let visitor = visitor(&SoftwareKey::new(), &device_key);
    let host = key.public();
    let (news, _channel) = tokio::join!(visitor.visit(near, &host, Some(have)), fake);
    news
}

fn visitor(key: &SoftwareKey, device_key: &Arc<SoftwareKey>) -> WallpaperVisitor {
    WallpaperVisitor {
        viewer_key: key.public(),
        device_key: device_key.clone(),
        hosts: no_devices(),
        timeout: Duration::from_secs(5),
    }
}

impl Studio {
    async fn visit_as(
        &self,
        host: HostAuthenticator,
        visitor: WallpaperVisitor,
        have: Option<Vec<u8>>,
    ) -> Result<WallpaperNews, Error> {
        let (near, far) = duplex(1 << 20);
        let key = self.key.public();
        let (news, ended) = tokio::join!(visitor.visit(near, &key, have), host.authenticate(far));
        assert!(ended.is_err(), "IT WAS OPENED");
        news
    }
}

/// The only thing about the computer that a visit changes.
#[tokio::test]
async fn a_visit_notes_the_system() {
    let studio = Studio::new();
    let hosts = no_devices();
    let known = hosts.trust(&studio.key.public(), "Studio".into(), None, None);
    let known = known.unwrap();
    let me = || WallpaperVisitor {
        hosts: hosts.clone(),
        ..visitor(&studio.phone, &studio.phone_device)
    };
    let with = |system| Peer {
        system,
        ..known.clone()
    };
    for system in [Some(HostSystem::Windows), None, Some(HostSystem::Linux)] {
        let mut host = studio.host();
        (host.name, host.look, host.system) = ("New".into(), Some("tower-cube".into()), system);
        let news = studio.visit_as(host, me(), None).await;
        assert!(matches!(news, Ok(WallpaperNews::Picture(_))));
        assert_eq!(hosts.all(), [with(system)]);
    }
    // Also when it answers no visits.
    let mut older = studio.host();
    (older.visits, older.system) = (None, Some(HostSystem::Mac));
    let news = studio.visit_as(older, me(), None).await;
    assert_eq!(news, Ok(WallpaperNews::NotOffered));
    assert_eq!(hosts.all(), [with(Some(HostSystem::Mac))]);
    // But not before it has proved who it is.
    let mut fake = studio.host();
    fake.key = Arc::new(FakeKey(studio.key.public(), |_| Ok(vec![1; 64])));
    fake.system = Some(HostSystem::Windows);
    let news = studio.visit_as(fake, me(), None).await;
    assert_eq!(news, Err(Error::HostNotGenuine));
    assert_eq!(hosts.all(), [with(Some(HostSystem::Mac))]);
}

#[tokio::test]
async fn both_sides_understand_each_other() {
    let studio = Studio::new();
    let me = || visitor(&studio.phone, &studio.phone_device);
    let news = studio.visit_as(studio.host(), me(), None).await;
    assert!(matches!(news, Ok(WallpaperNews::Picture(_))));
    // Nobody is asked, and the device key signs once.
    assert_eq!((studio.phone.used(), studio.phone_device.used()), (0, 1));
    let have = Some(wallpaper().fingerprint().to_vec());
    let news = studio.visit_as(studio.host(), me(), have).await;
    assert_eq!(
        news,
        Ok(WallpaperNews::Same {
            has_light_bar: true
        })
    );
    studio.visits.show(None);
    let news = studio.visit_as(studio.host(), me(), None).await;
    assert_eq!(news, Ok(WallpaperNews::Nothing));

    let stranger = visitor(&SoftwareKey::new(), &studio.phone_device);
    let news = studio.visit_as(studio.host(), stranger, None).await;
    assert_eq!(news, Ok(WallpaperNews::UnknownHere));
    let other = visitor(&studio.phone, &SoftwareKey::new());
    let news = studio.visit_as(studio.host(), other, None).await;
    let reason = DenialReason::BadSignature;
    assert_eq!(news, Err(Error::Denied { reason }));

    // An older version, which gets no signature either.
    let used = studio.phone_device.used();
    let mut older = studio.host();
    older.visits = None;
    let news = studio.visit_as(older, me(), None).await;
    assert_eq!(news, Ok(WallpaperNews::NotOffered));
    // Another computer in its place.
    let mut other = studio.host();
    other.key = SoftwareKey::new();
    let news = studio.visit_as(other, me(), None).await;
    assert_eq!(news, Err(Error::HostChanged));
    let mut fake = studio.host();
    fake.key = Arc::new(FakeKey(studio.key.public(), |_| Ok(vec![1; 64])));
    let news = studio.visit_as(fake, me(), None).await;
    assert_eq!(news, Err(Error::HostNotGenuine));
    assert_eq!(studio.phone_device.used(), used);
}

#[tokio::test]
async fn the_viewer_closes_on_an_answer_that_does_not_fit() {
    use MessageType::{Wallpaper, WallpaperData};
    let (have, new) = (vec![7; 32], vec![9; 32]);
    let said = |fingerprint: Option<&Vec<u8>>, more: Value| {
        let answer = WallpaperAnswer {
            fingerprint: fingerprint.cloned(),
            ..Default::default()
        };
        let mut answer = json!(answer);
        let more = more.as_object().unwrap().clone();
        answer.as_object_mut().unwrap().extend(more);
        (Wallpaper, serde_json::to_vec(&answer).unwrap())
    };
    let piece = |size| (WallpaperData, vec![0; size]);
    let five = || said(Some(&new), json!({ "size": 5 }));
    let short = vec![9; 31];
    let bad = [
        ("no size", vec![said(Some(&new), json!({}))]),
        ("size 0", vec![said(Some(&new), json!({ "size": 0 }))]),
        ("below 0", vec![said(Some(&new), json!({ "size": -1 }))]),
        (
            "too big",
            vec![said(Some(&new), json!({ "size": 524_289 }))],
        ),
        (
            "a size without a picture",
            vec![said(None, json!({ "size": 5 }))],
        ),
        (
            "a size for the same one",
            vec![said(Some(&have), json!({ "size": 5 }))],
        ),
        (
            "a big sign",
            vec![said(Some(&new), json!({ "size": 20_000, "sign": 16_385 }))],
        ),
        (
            "a sign of 0",
            vec![said(Some(&new), json!({ "size": 500, "sign": 0 }))],
        ),
        (
            "nothing but a sign",
            vec![said(Some(&new), json!({ "size": 500, "sign": 500 }))],
        ),
        (
            "a sign without a picture",
            vec![said(None, json!({ "sign": 5 }))],
        ),
        (
            "a sign for the same one",
            vec![said(Some(&have), json!({ "sign": 5 }))],
        ),
        (
            "a short fingerprint",
            vec![said(Some(&short), json!({ "size": 5 }))],
        ),
        ("a piece before the answer", vec![piece(16_384)]),
        ("answered twice", vec![five(), five()]),
        ("a short piece", vec![five(), piece(16_383)]),
        ("a long piece", vec![five(), piece(16_385)]),
    ];
    for (name, says) in bad {
        let news = visited(says, have.clone()).await;
        assert!(
            matches!(news, Err(Error::Broken { .. })),
            "{name}: {news:?}"
        );
    }
    let whole = [vec![five()], vec![piece(16_384); 4]].concat();
    let news = visited(whole, have.clone()).await;
    assert!(matches!(news, Ok(WallpaperNews::Picture(_))));

    for kind in (0..=255).filter_map(MessageType::from_byte) {
        if !matches!(kind, Wallpaper | MessageType::Denied) {
            let news = visited(vec![(kind, b"{}".to_vec())], have.clone()).await;
            assert!(is_unexpected(&news.unwrap_err(), kind), "{kind:?}");
        }
    }
}

#[tokio::test]
async fn the_viewer_takes_and_refuses_the_same_answers_as_everywhere() {
    use base64::{Engine, engine::general_purpose::STANDARD};
    let text = include_str!("../../protocol/vectors/wallpaper-v1.json");
    let answers = &serde_json::from_str::<Value>(text).unwrap()["answers"];
    let have = STANDARD.decode(answers["have"].as_str().unwrap()).unwrap();
    let news_of = async |example: &Value| {
        let answer = serde_json::to_vec(&example["answer"]).unwrap();
        let mut says = vec![(MessageType::Wallpaper, answer)];
        // One that is refused is refused before these.
        says.extend(vec![(MessageType::WallpaperData, vec![0; 16_384]); 4]);
        visited(says, have.clone()).await
    };
    let (good, refused) = (&answers["good"], &answers["refused"]);
    let (good, refused) = (good.as_array().unwrap(), refused.as_array().unwrap());
    assert!(good.len() >= 9 && refused.len() >= 13);
    for example in good {
        let (brings, bar) = match news_of(example).await.unwrap() {
            WallpaperNews::Nothing => ("nothing", None),
            WallpaperNews::Same { has_light_bar } => ("same", Some(has_light_bar)),
            WallpaperNews::Picture(arrived) => ("picture", Some(arrived.has_light_bar())),
            other => panic!("{example}: {other:?}"),
        };
        assert_eq!(example["brings"], brings, "{example}");
        assert_eq!(example["lightBar"].as_bool(), bar, "{example}");
    }
    for example in refused {
        let news = news_of(example).await;
        assert!(
            matches!(news, Err(Error::Broken { .. })),
            "{example}: {news:?}"
        );
    }
}

#[test]
fn the_signature_matches_the_published_example() {
    let text = include_str!("../../protocol/vectors/wallpaper-v1.json");
    let request = &serde_json::from_str::<Value>(text).unwrap()["request"];
    let bytes = |name: &str| {
        use base64::{Engine, engine::general_purpose::STANDARD};
        STANDARD.decode(request[name].as_str().unwrap()).unwrap()
    };
    let transcript = bytes("transcript");
    let message = [b"tiptop wallpaper v1", &transcript[..], &bytes("hostKey")].concat();
    assert_eq!(message, bytes("message"));
    assert!(is_valid(&bytes("signature"), &message, &bytes("deviceKey")));
}

// MARK: When it asks

/// Connects straight to the computer.
struct Ways {
    studio: Arc<Studio>,
    is_stuck: bool,
    reachable: std::sync::Mutex<Vec<String>>,
    reached: std::sync::atomic::AtomicUsize,
    changes: std::sync::atomic::AtomicUsize,
    /// Every connection that was made, from the computer's side.
    hosts: std::sync::Mutex<Vec<JoinHandle<Result<Opened, Error>>>>,
}

const SEQ: std::sync::atomic::Ordering = std::sync::atomic::Ordering::SeqCst;

#[async_trait::async_trait]
impl WallpaperWays for Ways {
    fn reachable(&self) -> Vec<String> {
        self.reachable.lock().unwrap().clone()
    }
    async fn reach(&self, _: &Peer) -> Result<Met, Error> {
        self.reached.fetch_add(1, SEQ);
        let (near, far) = duplex(1 << 20);
        let host = self.studio.host();
        let is_stuck = self.is_stuck;
        let task = tokio::spawn(async move {
            if !is_stuck {
                return host.authenticate(far).await;
            }
            // Offers it, gets the request, and then says nothing any more.
            let mut channel = Channel::accept(far).await?;
            let message = proof::host(&channel);
            let auth = HostAuth {
                name: host.name.clone(),
                key: host.key.public_key()?,
                signature: host.key.sign(message, SignReason::Unattended).await?,
                look: None,
                wallpaper: Some(true),
                system: None,
            };
            channel.sender.send_json(MessageType::HostAuth, &auth)?;
            loop {
                channel.receiver.receive().await?;
            }
        });
        self.hosts.lock().unwrap().push(task);
        Met::over(near).await
    }
    fn changed(&self) {
        self.changes.fetch_add(1, SEQ);
    }
}

struct Phone {
    ways: Arc<Ways>,
    hosts: Arc<PeerStore>,
    rounds: WallpaperRounds,
    id: String,
}

impl Phone {
    fn new(is_stuck: bool) -> Self {
        let studio = Studio::new();
        let files = Arc::new(Memory::default());
        let hosts = Arc::new(PeerStore::hosts(files.clone()).unwrap());
        let host = hosts.trust(&studio.key.public(), "Studio".into(), None, None);
        let id = host.unwrap().id();
        let visitor = WallpaperVisitor {
            hosts: hosts.clone(),
            ..visitor(&studio.phone, &studio.phone_device)
        };
        let ways = Arc::new(Ways {
            studio: Arc::new(studio),
            is_stuck,
            reachable: vec![id.clone()].into(),
            reached: Default::default(),
            changes: Default::default(),
            hosts: Default::default(),
        });
        let store = Arc::new(WallpaperStore::open(files, hosts.clone()));
        let rounds = WallpaperRounds::new(store, hosts.clone(), visitor, ways.clone());
        Self {
            ways,
            hosts,
            rounds,
            id,
        }
    }

    fn has_picture(&self) -> bool {
        self.rounds.store().wallpaper(&self.id).is_some()
    }

    fn reached(&self) -> usize {
        self.ways.reached.load(SEQ)
    }

    /// The first one.
    fn visit_is_over(&self) -> bool {
        self.ways.hosts.lock().unwrap()[0].is_finished()
    }
}

async fn until(what: &str, check: impl Fn() -> bool) {
    let waiting = async {
        while !check() {
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
    };
    let result = timeout(Duration::from_secs(30), waiting).await;
    assert!(result.is_ok(), "never happened: {what}");
}

async fn a_moment() {
    tokio::time::sleep(Duration::from_millis(200)).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn it_asks_only_in_front_and_while_nothing_is_open() {
    let phone = Phone::new(false);
    a_moment().await;
    assert_eq!(phone.reached(), 0, "not before the app says so");
    let busy = phone.rounds.busy().await;
    phone.rounds.set_in_use(true);
    a_moment().await;
    assert_eq!(phone.reached(), 0, "a computer is open");
    drop(busy);
    until("the picture is there", || phone.has_picture()).await;
    until("the app hears", || phone.ways.changes.load(SEQ) == 1).await;
    phone.rounds.look();
    a_moment().await;
    assert_eq!(phone.reached(), 1, "not again");

    // Turned off, it is gone; turned on, it comes at once.
    let store = phone.rounds.store();
    store.set_on_for(&phone.id, false).unwrap();
    assert!(!phone.has_picture());
    store.set_on_for(&phone.id, true).unwrap();
    phone.rounds.look();
    until("it is back", || phone.has_picture()).await;

    // Removed: deleted, also in the background.
    phone.rounds.set_in_use(false);
    let changes = phone.ways.changes.load(SEQ);
    phone.hosts.remove(&phone.ways.studio.key.public()).unwrap();
    until("the app hears", || phone.ways.changes.load(SEQ) > changes).await;
    assert!(store.fingerprint(&phone.id).is_none());
}

#[tokio::test(flavor = "multi_thread")]
async fn after_a_session_it_asks_again() {
    let phone = Phone::new(false);
    let (studio, store) = (&phone.ways.studio, phone.rounds.store());
    // Its picture came a moment ago, so there would be a day until the next visit.
    let own = WallpaperVisitor {
        hosts: phone.hosts.clone(),
        ..visitor(&studio.phone, &studio.phone_device)
    };
    let peer = phone.hosts.peer(&studio.key.public()).unwrap();
    let met = phone.ways.reach(&peer).await.unwrap();
    let news = own.ask(met, &peer.key, None).await;
    let now = std::time::UNIX_EPOCH.elapsed().unwrap().as_millis() as i64;
    store.is_asking(&phone.id, now);
    assert!(store.take(news.unwrap(), &phone.id, now));
    phone.rounds.set_in_use(true);
    a_moment().await;
    assert_eq!(phone.reached(), 1, "not yet");

    let busy = phone.rounds.busy().await;
    store.opened(&phone.id, true);
    // Its owner doesn't want it shown any more.
    studio.visits.show(None);
    a_moment().await;
    assert!(phone.reached() == 1 && phone.has_picture(), "it is open");
    // The app isn't in front when the session ends.
    phone.rounds.set_in_use(false);
    drop(busy);
    a_moment().await;
    assert_eq!(phone.reached(), 1);
    phone.rounds.set_in_use(true);
    until("the picture is gone", || !phone.has_picture()).await;
    phone.rounds.look();
    a_moment().await;
    assert_eq!(phone.reached(), 2, "once");
}

/// Every way to end a visit that is going on.
#[tokio::test(flavor = "multi_thread")]
async fn a_visit_ends_when_it_has_to() {
    for way in 0..5 {
        let phone = Phone::new(true);
        let studio = &phone.ways.studio;
        phone.rounds.set_in_use(true);
        until("it is asked", || studio.phone_device.used() > 0).await;
        a_moment().await;
        assert!(!phone.visit_is_over());
        let mut busy = None;
        match way {
            0 => phone.rounds.set_in_use(false),
            1 => busy = Some(phone.rounds.busy().await),
            2 => phone.rounds.store().set_on(false).unwrap(),
            3 => phone.hosts.remove(&studio.key.public()).unwrap(),
            _ => phone.rounds.signed_out(),
        }
        until("the visit is over", || phone.visit_is_over()).await;
        drop(busy);
    }
}
