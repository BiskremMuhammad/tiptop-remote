//! Stand-ins for what the platform supplies. Also used by `examples/peer.rs`.
#![allow(dead_code)]

use std::{
    collections::{HashMap, VecDeque},
    pin::Pin,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    },
    time::Duration,
};

use p256::ecdsa::{Signature, signature::Signer};
use tiptop_engine::*;

/// Real apps keep this in hardware.
pub struct SoftwareKey {
    key: p256::ecdsa::SigningKey,
    used: AtomicUsize,
    /// Which device the system's question named, each time it named one.
    pub named: Mutex<Vec<String>>,
    /// The person dismisses the prompt.
    pub is_dismissed: AtomicBool,
    /// Happens once, while someone is asked.
    pub meanwhile: Mutex<Option<Pin<Box<dyn Future<Output = ()> + Send>>>>,
}

impl SoftwareKey {
    pub fn new() -> Arc<Self> {
        let mut secret = [0; 32];
        getrandom::fill(&mut secret).unwrap();
        Self::from_secret(&secret)
    }
    pub fn from_secret(secret: &[u8]) -> Arc<Self> {
        Arc::new(Self {
            key: p256::ecdsa::SigningKey::from_slice(secret).unwrap(),
            used: AtomicUsize::new(0),
            named: Mutex::default(),
            is_dismissed: AtomicBool::new(false),
            meanwhile: Mutex::new(None),
        })
    }
    pub fn public(&self) -> Vec<u8> {
        self.key
            .verifying_key()
            .to_sec1_point(false)
            .as_bytes()
            .to_vec()
    }
    pub fn signature(&self, message: &[u8]) -> Vec<u8> {
        let signature: Signature = self.key.sign(message);
        signature.to_bytes().to_vec()
    }
    /// How often someone was asked.
    pub fn used(&self) -> usize {
        self.used.load(Ordering::SeqCst)
    }
}

#[async_trait::async_trait]
impl SigningKey for SoftwareKey {
    fn public_key(&self) -> Result<Vec<u8>, PlatformError> {
        Ok(self.public())
    }
    fn existing_public_key(&self) -> Result<Option<Vec<u8>>, PlatformError> {
        Ok(Some(self.public()))
    }
    async fn sign(&self, message: Vec<u8>, reason: SignReason) -> Result<Vec<u8>, PlatformError> {
        self.used.fetch_add(1, Ordering::SeqCst);
        if let SignReason::Open { device } | SignReason::Pair { device } = reason {
            self.named.lock().unwrap().push(device);
        }
        let meanwhile = self.meanwhile.lock().unwrap().take();
        if let Some(meanwhile) = meanwhile {
            meanwhile.await;
        }
        if self.is_dismissed.load(Ordering::SeqCst) {
            return Err(PlatformError::Cancelled);
        }
        Ok(self.signature(&message))
    }
}

/// What a computer with this key announces.
pub fn id_of(key: &[u8]) -> String {
    let hosts = no_devices();
    hosts.trust(key, String::new(), None, None).unwrap().id()
}

/// Knows a public key and answers with whatever the test wants.
pub struct FakeKey<F>(pub Vec<u8>, pub F);

#[async_trait::async_trait]
impl<F: Fn(Vec<u8>) -> Result<Vec<u8>, PlatformError> + Send + Sync> SigningKey for FakeKey<F> {
    fn public_key(&self) -> Result<Vec<u8>, PlatformError> {
        Ok(self.0.clone())
    }
    fn existing_public_key(&self) -> Result<Option<Vec<u8>>, PlatformError> {
        Ok(Some(self.0.clone()))
    }
    async fn sign(&self, message: Vec<u8>, _: SignReason) -> Result<Vec<u8>, PlatformError> {
        (self.1)(message)
    }
}

/// The biometric prompt was dismissed.
pub fn dismissed(key: &SoftwareKey) -> Arc<dyn SigningKey> {
    Arc::new(FakeKey(key.public(), |_| Err(PlatformError::Cancelled)))
}

#[derive(Default)]
pub struct Memory(
    pub Mutex<HashMap<String, Vec<u8>>>,
    /// The disk is full.
    pub AtomicBool,
);

impl Storage for Memory {
    fn load(&self, name: String) -> Result<Option<Vec<u8>>, PlatformError> {
        Ok(self.0.lock().unwrap().get(&name).cloned())
    }
    fn save(&self, name: String, bytes: Vec<u8>) -> Result<(), PlatformError> {
        if self.1.load(Ordering::SeqCst) {
            return Err(PlatformError::Failed { why: "full".into() });
        }
        self.0.lock().unwrap().insert(name, bytes);
        Ok(())
    }
    /// Deleting works on a full disk too.
    fn remove(&self, name: String) -> Result<(), PlatformError> {
        self.0.lock().unwrap().remove(&name);
        Ok(())
    }
}

pub fn no_devices() -> Arc<PeerStore> {
    Arc::new(PeerStore::devices(Arc::new(Memory::default())).unwrap())
}

/// The account's list has these devices: their viewer keys and device keys.
pub fn listed(devices: &[(&SoftwareKey, &SoftwareKey)]) -> Arc<PeerStore> {
    let store = no_devices();
    for (key, device_key) in devices {
        let device_key = Some(device_key.public());
        store
            .trust(&key.public(), "Listed".into(), device_key, None)
            .unwrap();
    }
    let mut peers = store.all();
    for peer in &mut peers {
        peer.from_account = true;
    }
    stored_devices(&peers)
}

/// As if they were there before.
pub fn stored_devices(peers: &[Peer]) -> Arc<PeerStore> {
    let storage = Arc::new(Memory::default());
    let saved = serde_json::to_vec(peers).unwrap();
    storage.save("devices".into(), saved).unwrap();
    Arc::new(PeerStore::devices(storage).unwrap())
}

pub fn no_pin() -> Arc<PinStore> {
    Arc::new(PinStore::open(Arc::new(Memory::default())).unwrap())
}

/// Set on a device with this viewer key. Few rounds: tests check the logic, not the slowness.
pub fn record_by(signer: &SoftwareKey, pin: &str, seconds_ago: f64) -> PinRecord {
    let once = SoftwareKey::new();
    let changed = PinRecord::now() - seconds_ago;
    let (key, change_key, started) = (signer.public(), once.public(), changed - 10.0);
    let change_signature = signer.signature(&proof::pin_change(&key, &change_key, started));
    let go_ahead = PinGoAhead {
        signer: key,
        started,
        change_key,
        change_signature,
    };
    PinRecord::new(pin, 1000, changed, go_ahead, &once.key).unwrap()
}

/// Set on some device.
pub fn quick_record(pin: &str, seconds_ago: f64) -> PinRecord {
    record_by(&SoftwareKey::new(), pin, seconds_ago)
}

/// As if it was there before.
pub fn stored(record: Option<PinRecord>) -> Arc<Memory> {
    let storage = Arc::new(Memory::default());
    let state = serde_json::json!({ "record": record, "failures": 0 });
    let bytes = serde_json::to_vec(&state).unwrap();
    storage.save("pin".into(), bytes).unwrap();
    storage
}

pub fn pins(record: PinRecord) -> Arc<PinStore> {
    Arc::new(PinStore::open(stored(Some(record))).unwrap())
}

/// Doesn't care.
pub struct Quiet;

impl SessionEvents for Quiet {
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

/// "Encodes" a number as one byte.
struct Numbers;

impl Encoder for Numbers {
    type Picture = u8;
    fn use_codec(&mut self, codec: &str) -> bool {
        codec == HEVC
    }
    fn encode(&mut self, picture: &u8, keyframe: bool) -> Option<EncodedPicture> {
        let config = message::VideoConfig {
            codec: HEVC.into(),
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

impl HostInput for Quiet {
    fn pointer(&mut self, _: message::Pointer) {}
    fn button(&mut self, _: message::Button) {}
    fn scroll(&mut self, _: message::Scroll) {}
    fn key(&mut self, _: message::Key) {}
    fn text(&mut self, _: String) {}
    fn release_all(&mut self) {}
    fn clipboard(&mut self, _: String) {}
}

/// A pretend screen that counts, until the viewer leaves.
pub async fn show_numbers(session: HostSession) {
    let video = VideoSender::start(Numbers, session.sender()).unwrap();
    let count = async {
        for number in (0..=255).cycle() {
            video.submit(number);
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    };
    let mut input = Quiet;
    tokio::select! {
        _ = session.run(&video, &mut input) => {}
        () = count => {}
    }
}

/// Answers the viewer's questions, and remembers them.
pub struct Person {
    pub codes_match: Option<bool>,
    pub thinks_for: Duration,
    pub pins: Mutex<VecDeque<PinAnswer>>,
    pub questions: Mutex<Vec<PinQuestion>>,
    pub codes: Mutex<Vec<String>>,
    /// Which computer each question was about.
    pub named: Mutex<Vec<String>>,
}

impl Person {
    /// `codes_match`: `None` never answers.
    pub fn new(codes_match: Option<bool>, pins: impl IntoIterator<Item = PinAnswer>) -> Arc<Self> {
        Arc::new(Self {
            codes_match,
            thinks_for: Duration::ZERO,
            pins: Mutex::new(pins.into_iter().collect()),
            questions: Mutex::default(),
            codes: Mutex::default(),
            named: Mutex::default(),
        })
    }
    pub fn typing(pins: &[&str]) -> Arc<Self> {
        Self::new(
            Some(false),
            pins.iter().map(|pin| PinAnswer::Pin {
                digits: pin.to_string(),
            }),
        )
    }
    pub fn questions(&self) -> Vec<PinQuestion> {
        self.questions.lock().unwrap().clone()
    }
}

#[async_trait::async_trait]
impl ViewerPrompts for Person {
    async fn ask_pin(
        &self,
        host: String,
        question: PinQuestion,
    ) -> Result<PinAnswer, PlatformError> {
        self.named.lock().unwrap().push(host);
        self.questions.lock().unwrap().push(question);
        Ok(self
            .pins
            .lock()
            .unwrap()
            .pop_front()
            .unwrap_or(PinAnswer::Cancel))
    }
    async fn confirm_code(&self, host: String, code: String) -> Result<bool, PlatformError> {
        self.named.lock().unwrap().push(host);
        self.codes.lock().unwrap().push(code);
        tokio::time::sleep(self.thinks_for).await;
        match self.codes_match {
            Some(answer) => Ok(answer),
            None => std::future::pending().await,
        }
    }
}

/// Sits at the host. Counts dialogs that were taken away before an answer.
pub struct Owner {
    pub answer: PairingAnswer,
    pub after: Duration,
    pub codes: Mutex<Vec<String>>,
    pub taken_away: AtomicUsize,
}

impl Owner {
    pub fn new(answer: PairingAnswer, after: Duration) -> Arc<Self> {
        Arc::new(Self {
            answer,
            after,
            codes: Mutex::default(),
            taken_away: AtomicUsize::new(0),
        })
    }
}

#[async_trait::async_trait]
impl HostPrompts for Owner {
    async fn approve(&self, _: String, code: String) -> Result<PairingAnswer, PlatformError> {
        struct Dialog<'a>(&'a AtomicUsize, bool);
        impl Drop for Dialog<'_> {
            fn drop(&mut self) {
                if !self.1 {
                    self.0.fetch_add(1, Ordering::SeqCst);
                }
            }
        }
        self.codes.lock().unwrap().push(code);
        let mut dialog = Dialog(&self.taken_away, false);
        tokio::time::sleep(self.after).await;
        dialog.1 = true;
        Ok(self.answer)
    }
}
