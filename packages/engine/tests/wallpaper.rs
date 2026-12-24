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
            };
            channel
                .sender
                .send_json(MessageType::HostAuth, &auth)
                .unwrap();
            assert_eq!(next(&mut channel).await, Some(MessageType::Unlock));
            channel.sender.send(kind, b"{}").unwrap();
            channel
        };
        let (opened, _channel) = tokio::join!(viewer.authenticate(near, None), fake);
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
    let file = WallpaperFile::with_sign(&picture, &sign, true).unwrap();
    studio.visits.show(Some(file));
    let (answer, bytes) = studio.fetch(None).await.unwrap();
    let (size, signs) = (answer.size.unwrap() as usize, answer.sign.unwrap() as usize);
    assert_eq!(answer.light_bar, Some(true));
    assert!(bytes[..size - signs] == *picture.data() && bytes[size - signs..size] == *sign.data());

    let other = PlainJpeg::from_pixels(blank(95).unwrap()).unwrap();
    assert!(WallpaperFile::with_sign(&picture, &other, true).is_none());
}

#[tokio::test]
async fn nothing_is_offered_before_the_file_is_ready() {
    let mut studio = Studio::new();
    let (_channel, auth, _) = studio.call().await;
    assert_eq!(auth.wallpaper, Some(true));
    studio.visits = Arc::default();
    for visits in [Some(studio.visits.clone()), None] {
        let mut host = studio.host();
        host.visits = visits;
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
    let messages: [&dyn Fn(&Channel) -> Vec<u8>; 3] = [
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

/// Whoever confirms nothing is out after the time for one visit, not after the longer one for typing a PIN.
#[tokio::test(start_paused = true)]
async fn a_visit_has_its_own_time_limit() {
    let studio = Studio::new();
    let mut host = studio.host();
    host.timeout = OPEN_TIMEOUT;
    let (mut channel, _, ended) = studio.call_to(host).await;
    let request = studio.request(&channel, None);
    let started = tokio::time::Instant::now();
    channel
        .sender
        .send_json(MessageType::WallpaperRequest, &request)
        .unwrap();
    while next(&mut channel).await == Some(MessageType::Wallpaper) {}
    assert_eq!(ended.await.unwrap().err(), Some(Error::TimedOut));
    assert_eq!(started.elapsed().as_secs(), 60);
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
