//! Signing in, adding devices and keeping the list of them. The same as `AccountService` in Swift.
//!
//! It decides which devices are the owner's. It never opens one: that still takes a biometric or the PIN, every time.
//! The rules are `packages/protocol/ACCOUNT.md`, and the list itself is checked by `packages/account`.

mod relay;
mod server;

use std::{
    collections::HashSet,
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use base64::{Engine, prelude::*};
use futures_util::{SinkExt, StreamExt};
use hyper::Method;
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use serde_json::{Value, json};
use tiptop_account::{
    AccountLog, Change, Entry, Hash, Id, Key, Nonce, Platform, Record, RecoveryCode, Refusal,
    Signature, base64_bytes, delete_message, entry_message, join_code, join_commit, signin_message,
    token_message, write_recover,
};
use tokio::{
    runtime::Handle,
    sync::{Notify, Semaphore, watch},
    task::AbortHandle,
    time::{Instant, MissedTickBehavior, interval, sleep, sleep_until, timeout},
};
use tokio_tungstenite::tungstenite::Message;

pub use relay::RelayStream;
use server::Server;

use crate::{
    error::{Error, PlatformError},
    keys::{SignReason, SigningKey},
    peers::{Peer, PeerStore, Storage, device_name, load, save},
};

/// The name in [`Storage`].
const FILE: &str = "account";
/// A join lasts this long on the server.
const JOIN_LIFE: Duration = Duration::from_secs(600);
/// A connection that stays silent for this long after a ping is dead.
const ANSWER_WITHIN: Duration = Duration::from_secs(10);
const PING_EVERY: Duration = Duration::from_secs(25);
/// Hints can get lost, and while someone waits for a code every second counts.
const LOOK_AGAIN: Duration = Duration::from_secs(2);
const LOOK_ANYWAY: Duration = Duration::from_secs(60);
const SLOWEST_RETRY: Duration = Duration::from_secs(60);
/// Relay connections being opened for viewers at the same time.
const CALLS: usize = 8;

// MARK: What an app sees

#[derive(Debug, Clone, Default, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum AccountPhase {
    #[default]
    SignedOut,
    Working,
    /// Signed in, but a device already on the account must say yes. There is no code until someone looks at the request there.
    Waiting {
        code: Option<String>,
    },
    Active,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum DevicePlatform {
    Mac,
    Windows,
    Linux,
    Ios,
    Android,
}

#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct AccountDevice {
    /// The same id a computer advertises on the local network, and as [`Peer::id`] of a host.
    pub id: String,
    pub name: String,
    pub platform: DevicePlatform,
    pub look: Option<String>,
    pub is_this: bool,
    pub is_online: bool,
    /// Remote access is on there.
    pub is_hosting: bool,
    /// Milliseconds since 1970.
    pub last_seen: Option<i64>,
}

/// Someone signed in on a new device and wants to be added.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct JoinRequest {
    pub id: String,
    /// Only the server's word: `mac`, `windows`, `linux`, `ios` or `android`.
    pub platform: String,
    /// This and the code are `None` until the person here chose to [`look`](AccountService::look).
    pub name: Option<String>,
    pub code: Option<String>,
}

/// What to tell the person. Swift's words for each are in `AccountError`.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum AccountProblem {
    #[error("the list of devices doesn't add up, so nothing was changed")]
    UntrustedList,
    #[error("another device runs a newer version; update this one")]
    NeedsUpdate,
    #[error("this device isn't on the account any more")]
    NotOnAccount,
    #[error("signing in didn't work")]
    SignInFailed,
    #[error("the request was declined")]
    Declined,
    #[error("that took too long")]
    Expired,
    #[error("that recovery code isn't right")]
    WrongRecoveryCode,
    #[error("too many tries; wait a minute")]
    Busy,
    #[error("can't reach the server")]
    Offline,
    #[error("the server had a problem: {code}")]
    Server { code: String },
    /// A key, the storage or a dialog on this device failed.
    #[error("this device failed: {why}")]
    Device { why: String },
}

/// Everything there is to show.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct AccountState {
    pub phase: AccountPhase,
    pub devices: Vec<AccountDevice>,
    pub request: Option<JoinRequest>,
    /// Five groups of five characters. Set once, right after it is made, until `recovery_code_saved`. Never write it anywhere.
    pub recovery_code: Option<Vec<String>>,
    /// Who signed in, as the provider named them. Kept on this device only.
    pub person: Option<String>,
    pub is_connected: bool,
    /// When the list was last checked, in milliseconds since 1970.
    pub last_checked: Option<i64>,
    pub problem: Option<AccountProblem>,
}

/// How the app asks Apple or Google who this is.
#[cfg_attr(feature = "uniffi", uniffi::export(foreign))]
#[async_trait::async_trait]
pub trait IdTokens: Send + Sync {
    /// Returns the ID token made for `nonce`: its `nonce` claim must be exactly this text.
    /// `Cancelled` when the person changed their mind.
    async fn ask(&self, nonce: String) -> Result<String, PlatformError>;
}

#[cfg_attr(feature = "uniffi", uniffi::export(foreign))]
pub trait AccountEvents: Send + Sync {
    /// Something in `state` is different now. Several changes may come as one.
    fn changed(&self) -> Result<(), PlatformError>;
}

/// Whether the server is one for development, on this device or this network. Only such a one takes `test_id_token`.
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn is_local_server(url: String) -> bool {
    server::safe_host(&url).is_some_and(|host| server::is_local(&host))
}

/// The ID token for the provider `test`, which lets anyone sign in as anyone on a development server.
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn test_id_token(name: String, nonce: String) -> String {
    json!({ "sub": name, "nonce": nonce }).to_string()
}

/// Whether a typed recovery code is complete and could be one, so that the button can be enabled.
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn is_recovery_code(typed: String) -> bool {
    RecoveryCode::read(&typed).is_some()
}

// MARK: Errors

/// Why a piece of work stopped.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Fault {
    /// The person signed out since it began, so it has no say any more.
    Outdated,
    Cancelled,
    /// The server said no.
    Refused {
        status: u16,
        code: String,
    },
    /// The connection broke after the request was sent, so it may or may not have arrived.
    Lost,
    Problem(AccountProblem),
}

impl Fault {
    const OFFLINE: Self = Self::Problem(AccountProblem::Offline);
    const NOT_ON_ACCOUNT: Self = Self::Problem(AccountProblem::NotOnAccount);
    const UNTRUSTED: Self = Self::Problem(AccountProblem::UntrustedList);

    fn server(code: &str) -> Self {
        Self::Problem(AccountProblem::Server { code: code.into() })
    }

    /// Nothing to tell when the person cancelled it.
    fn problem(self) -> Option<AccountProblem> {
        match self {
            Self::Outdated | Self::Cancelled => None,
            Self::Refused { status: 401, .. } => Some(AccountProblem::SignInFailed),
            Self::Refused { code, .. } => Some(AccountProblem::Server { code }),
            Self::Lost => Some(AccountProblem::Offline),
            Self::Problem(problem) => Some(problem),
        }
    }

    fn is_refusal(&self, wanted: u16) -> bool {
        matches!(self, Self::Refused { status, .. } if *status == wanted)
    }
}

impl From<PlatformError> for Fault {
    fn from(error: PlatformError) -> Self {
        match error {
            PlatformError::Cancelled => Self::Cancelled,
            PlatformError::Failed { why } => Self::Problem(AccountProblem::Device { why }),
        }
    }
}

impl From<Error> for Fault {
    fn from(error: Error) -> Self {
        Self::Problem(AccountProblem::Device {
            why: error.to_string(),
        })
    }
}

impl From<Refusal> for Fault {
    fn from(refusal: Refusal) -> Self {
        Self::Problem(if refusal.needs_update() {
            AccountProblem::NeedsUpdate
        } else {
            AccountProblem::UntrustedList
        })
    }
}

// MARK: What the server says

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Standing {
    New,
    Pending,
    Active,
}

#[derive(Deserialize)]
struct Challenge {
    #[serde(with = "base64_bytes")]
    nonce: Nonce,
}

#[derive(Deserialize)]
struct SignedIn {
    account: Id,
    state: Standing,
    token: String,
}

#[derive(Deserialize)]
struct NewToken {
    state: Standing,
    token: String,
}

#[derive(Deserialize)]
struct Head {
    sequence: u64,
    #[serde(with = "base64_bytes")]
    previous: Hash,
}

#[derive(Deserialize)]
struct Entries {
    entries: Vec<Entry>,
}

#[derive(Deserialize)]
struct Devices {
    devices: Vec<Presence>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Presence {
    id: Id,
    online: bool,
    hosting: bool,
    last_seen: Option<i64>,
}

#[derive(Deserialize)]
struct Asked {
    id: Id,
}

#[derive(Deserialize)]
struct Joins {
    joins: Vec<Join>,
}

#[derive(Deserialize)]
struct Join {
    id: Id,
    #[serde(with = "base64_bytes")]
    commit: Hash,
    #[serde(default)]
    platform: String,
    answer: Option<Answer>,
    reveal: Option<Reveal>,
    #[serde(default)]
    declined: bool,
}

#[derive(Clone, Deserialize)]
struct Answer {
    #[serde(with = "base64_bytes")]
    nonce: Nonce,
    #[serde(with = "base64_bytes")]
    head: Hash,
}

#[derive(Deserialize)]
struct Reveal {
    #[serde(with = "base64_bytes")]
    nonce: Nonce,
    #[serde(with = "base64_bytes")]
    device: Vec<u8>,
}

#[derive(Deserialize)]
struct Hint {
    changed: Option<String>,
    call: Option<Id>,
}

#[derive(Deserialize)]
struct Nothing {}

// MARK: State

/// What stays on this device. Checked again from its first signature whenever it is read.
#[derive(Serialize, Deserialize)]
struct Saved {
    server: String,
    account: Id,
    entries: Vec<Entry>,
    person: Option<String>,
}

/// This device wants to be added.
struct Joining {
    id: Id,
    nonce: Nonce,
    commit: Hash,
    head: Option<Hash>,
    agreed: bool,
    started: Instant,
}

/// The server took `entry`, which makes this the only device. What is left is reading the list and showing the new code.
struct Recovered {
    entry: Entry,
    code: RecoveryCode,
}

/// Another device wants to be added.
struct Request {
    id: Id,
    platform: String,
    commit: Hash,
    /// Ours. Made when the person here chooses to look.
    answer: Option<Answer>,
    revealed: Option<Revealed>,
}

struct Revealed {
    record: Vec<u8>,
    name: String,
    code: String,
}

#[derive(Default)]
struct State {
    /// Goes up with every sign-out. Work that began before it has no say after it.
    era: u64,
    phase: AccountPhase,
    log: Option<AccountLog>,
    account: Option<Id>,
    person: Option<String>,
    presence: Vec<Presence>,
    joining: Option<Joining>,
    recovered: Option<Recovered>,
    request: Option<Request>,
    dismissed: HashSet<Id>,
    recovery_code: Option<RecoveryCode>,
    problem: Option<AccountProblem>,
    is_connected: bool,
    last_checked: Option<i64>,
    /// The last look at the server didn't succeed.
    is_behind: bool,
    is_paused: bool,
    connection: Option<Connection>,
    /// Goes up with every connection, so that an old one can't speak for the next.
    visit: u64,
}

/// Dropping it ends the connection.
struct Connection([AbortHandle; 2]);

impl Drop for Connection {
    fn drop(&mut self) {
        self.0.iter().for_each(AbortHandle::abort);
    }
}

/// What [`AccountService::new`] needs. The stores are the ones the authenticators use.
pub struct AccountSetup {
    pub server: String,
    pub name: String,
    pub platform: DevicePlatform,
    /// Such as `laptop-pro`, to draw this device. At most 24 characters.
    pub look: Option<String>,
    /// Must need a person for every signature.
    pub key: Arc<dyn SigningKey>,
    /// Signs unattended. On a computer it is also the host key.
    pub device_key: Arc<dyn SigningKey>,
    /// Must not call back into the account.
    pub storage: Arc<dyn Storage>,
    /// Gets the owner's other computers.
    pub hosts: Arc<PeerStore>,
    /// Gets every other device of the owner.
    pub devices: Arc<PeerStore>,
    pub events: Arc<dyn AccountEvents>,
    /// Another of the owner's devices wants to open this one through the relay. Give the stream to a `HostAuthenticator`.
    pub called: Arc<dyn Fn(RelayStream) + Send + Sync>,
}

/// The owner's account, seen from this device. Make one and keep it; dropping it disconnects.
#[cfg_attr(feature = "uniffi", derive(uniffi::Object))]
pub struct AccountService(Arc<Inner>, AbortHandle);

struct Inner {
    server: Arc<Server>,
    viewer_key: Arc<dyn SigningKey>,
    device_key: Arc<dyn SigningKey>,
    viewer_public: Key,
    device_public: Key,
    record: Vec<u8>,
    id: Id,
    storage: Arc<dyn Storage>,
    hosts: Arc<PeerStore>,
    devices: Arc<PeerStore>,
    called: Arc<dyn Fn(RelayStream) + Send + Sync>,
    calls: Arc<Semaphore>,
    runtime: Handle,
    /// Also held while saving, so that what is on disk and who is trusted always go with it.
    state: Mutex<State>,
    /// What the app was last told. On its own, so that asking for it never waits.
    shown: Mutex<AccountState>,
    changed: Arc<Notify>,
    wake: Notify,
    hosting: watch::Sender<bool>,
    /// One change to the list at a time, so that two taps don't add a device twice.
    turn: tokio::sync::Mutex<()>,
}

// MARK: What an app can do

impl AccountService {
    /// Must run inside a tokio runtime, and keeps using it. Works offline: a saved account is active straight away.
    pub fn new(setup: AccountSetup) -> Result<Self, Error> {
        let broken = |why: &str| Error::Platform { why: why.into() };
        let server = Server::new(&setup.server)
            .map(Arc::new)
            .ok_or(broken("the account server's address isn't a safe one"))?;
        let public = |key: &Arc<dyn SigningKey>| -> Result<Key, Error> {
            (key.public_key()?.try_into()).map_err(|_| broken("a key has the wrong length"))
        };
        let (viewer_public, device_public) = (public(&setup.key)?, public(&setup.device_key)?);
        let record = Record {
            viewer_key: viewer_public,
            device_key: device_public,
            name: device_name(&setup.name),
            platform: setup.platform.into(),
            look: setup.look.map(|look| look.chars().take(24).collect()),
        };
        let id = record.id();
        let record = (record.write()).map_err(|_| broken("a key isn't a P-256 key"))?;

        let mut state = State::default();
        let saved = load::<Option<Saved>>(&*setup.storage, FILE)?.flatten();
        if let Some(saved) = saved.filter(|saved| saved.server == server.url)
            && let Ok(log) = AccountLog::read(saved.account, saved.entries)
            && log.device(id).is_some()
        {
            state.account = Some(saved.account);
            state.person = saved.person;
            state.log = Some(log);
            state.phase = AccountPhase::Active;
        }

        let changed = Arc::new(Notify::new());
        let inner = Arc::new(Inner {
            server,
            viewer_key: setup.key,
            device_key: setup.device_key,
            viewer_public,
            device_public,
            record,
            id,
            storage: setup.storage,
            hosts: setup.hosts,
            devices: setup.devices,
            called: setup.called,
            calls: Arc::new(Semaphore::new(CALLS)),
            runtime: Handle::try_current().map_err(|error| broken(&error.to_string()))?,
            state: Mutex::default(),
            shown: Mutex::default(),
            changed: changed.clone(),
            wake: Notify::new(),
            hosting: watch::Sender::new(false),
            turn: tokio::sync::Mutex::new(()),
        });
        // Also when there is no account: then nobody may be left over from one.
        (inner.trust(&state)).map_err(|_| broken("the trusted devices can't be saved"))?;
        *inner.shown() = inner.show(&state);
        *inner.lock() = state;

        // Never from inside other work, so the app may call anything from there.
        let events = setup.events;
        let news = inner.runtime.spawn(async move {
            loop {
                changed.notified().await;
                let _ = events.changed();
            }
        });
        let news = news.abort_handle();
        Ok(Self(inner, news))
    }

    /// Tells the owner's other devices whether this one can be opened.
    pub fn set_hosting(&self, on: bool) {
        self.0.hosting.send_replace(on);
        self.0.publish(&self.0.lock());
    }

    /// Reaches a device of the owner's that isn't on this network. Who answers still has to prove it.
    pub async fn relay(&self, device: &str) -> Result<RelayStream, Error> {
        let unreachable = |why: &str| Error::Unreachable { why: why.into() };
        let device: Id = (device.parse()).map_err(|_| unreachable("that isn't a device"))?;
        let inner = self.0.clone();
        let era = inner.era();
        match inner.relay(era, &format!("relay?to={device}")).await {
            Ok(stream) => Ok(stream),
            Err(Fault::Refused { status: 404, .. }) => Err(Error::Away),
            Err(fault) => Err(unreachable(
                &fault
                    .problem()
                    .map_or("the account changed".into(), |problem| problem.to_string()),
            )),
        }
    }

    /// Whether the server says that device can be opened right now.
    pub fn is_ready(&self, device: &str) -> bool {
        let state = self.0.shown();
        let found = state.devices.iter().find(|known| known.id == device);
        found.is_some_and(|known| known.is_online && known.is_hosting && !known.is_this)
    }

    /// Runs it to the end, even when nobody waits for the answer any more: half a sign-in helps no one.
    async fn finish(&self, work: impl Future<Output = ()> + Send + 'static) {
        let _ = self.0.runtime.spawn(work).await;
    }
}

#[cfg_attr(feature = "uniffi", uniffi::export)]
impl AccountService {
    /// A copy of everything there is to show. Never waits, so it can be called on the main thread.
    pub fn state(&self) -> AccountState {
        self.0.shown().clone()
    }

    /// Connects, once the app is ready.
    pub fn start(&self) {
        self.resume();
    }

    /// For an app that goes to the background. What the person started goes on.
    pub fn pause(&self) {
        let mut state = self.0.lock();
        state.is_paused = true;
        state.disconnect();
        self.0.publish(&state);
    }

    /// Also call it when the network changed, after `pause`: a new connection then starts at once.
    pub fn resume(&self) {
        let mut state = self.0.lock();
        state.is_paused = false;
        if matches!(
            state.phase,
            AccountPhase::Active | AccountPhase::Waiting { .. }
        ) {
            self.0.connect(&mut state);
        }
        self.0.publish(&state);
    }

    /// `provider`: `apple`, `google`, or `test` on a development server. Asks for the biometric if this is the first device.
    pub async fn sign_in(&self, provider: String, tokens: Arc<dyn IdTokens>) {
        let inner = self.0.clone();
        self.finish(async move {
            let era = {
                let mut state = inner.lock();
                if state.phase != AccountPhase::SignedOut {
                    return;
                }
                state.phase = AccountPhase::Working;
                state.problem = None;
                inner.publish(&state);
                state.era
            };
            if let Err(fault) = inner.sign_in(era, &provider, &*tokens).await {
                inner.fail(era, fault);
            }
        })
        .await;
    }

    /// The person says the other device shows the same code. Without this, a dishonest server could hand us a made-up list.
    pub fn codes_match(&self) {
        let mut state = self.0.lock();
        // Only once there was a code to compare.
        if let Some(joining) = &mut state.joining
            && joining.head.is_some()
        {
            joining.agreed = true;
            self.0.wake.notify_one();
        }
    }

    /// Every other device is lost: the code makes this the only one on the account. Asks for the biometric.
    pub async fn recover(&self, code: String) {
        let inner = self.0.clone();
        self.finish(async move {
            let _turn = inner.turn.lock().await;
            let era = inner.era();
            let result = inner.recover(era, &code).await;
            inner.report(era, result);
        })
        .await;
    }

    /// Stops waiting to be added, or gives up on signing in.
    pub fn cancel_joining(&self) {
        let mut state = self.0.lock();
        if matches!(
            state.phase,
            AccountPhase::Working | AccountPhase::Waiting { .. }
        ) {
            self.0.forget(&mut state);
            state.problem = None;
            self.0.publish(&state);
        }
    }

    /// The person here wants to see the request. Only now does this device commit to an answer.
    pub async fn look(&self, request: String) {
        let inner = self.0.clone();
        self.finish(async move {
            let era = inner.era();
            let result = inner.look(era, &request).await;
            inner.report(era, result);
        })
        .await;
    }

    /// The person here says both codes match. Asks for the biometric.
    pub async fn approve(&self) {
        let inner = self.0.clone();
        self.finish(async move {
            let _turn = inner.turn.lock().await;
            let era = inner.era();
            let result = inner.approve(era).await;
            inner.report(era, result);
        })
        .await;
    }

    pub fn decline(&self) {
        let mut state = self.0.lock();
        if let Some(request) = state.request.take() {
            state.dismissed.insert(request.id);
            self.0.decline_later(request.id);
            self.0.publish(&state);
        }
    }

    /// Takes a device off the account, and signs out when it is this one. Asks for the biometric for another one.
    pub async fn remove(&self, device: String) {
        let Ok(id) = device.parse::<Id>() else { return };
        if id == self.0.id {
            return self.sign_out().await;
        }
        let inner = self.0.clone();
        self.finish(async move {
            let _turn = inner.turn.lock().await;
            let era = inner.era();
            let result = inner.remove(era, id).await;
            inner.report(era, result);
        })
        .await;
    }

    /// The old one stops working. Asks for the biometric.
    pub async fn new_recovery_code(&self) {
        let inner = self.0.clone();
        self.finish(async move {
            let _turn = inner.turn.lock().await;
            let era = inner.era();
            let result = inner.new_recovery_code(era).await;
            inner.report(era, result);
        })
        .await;
    }

    /// The person wrote it down. It is forgotten here.
    pub fn recovery_code_saved(&self) {
        let mut state = self.0.lock();
        state.recovery_code = None;
        self.0.publish(&state);
    }

    /// The person read it.
    pub fn problem_seen(&self) {
        let mut state = self.0.lock();
        state.problem = None;
        self.0.publish(&state);
    }

    /// Takes this device off the account. The last device deletes the account instead, because nothing could open it again.
    pub async fn sign_out(&self) {
        let inner = self.0.clone();
        self.finish(async move {
            let _turn = inner.turn.lock().await;
            let era = inner.era();
            let result = inner.sign_out(era).await;
            inner.report(era, result);
        })
        .await;
    }

    /// Forgets everything on the server, for every device. Asks for the biometric.
    pub async fn delete_account(&self) {
        let inner = self.0.clone();
        self.finish(async move {
            let _turn = inner.turn.lock().await;
            let era = inner.era();
            let result = inner.delete_account(era).await;
            inner.report(era, result);
        })
        .await;
    }
}

impl Drop for AccountService {
    fn drop(&mut self) {
        self.0.lock().disconnect();
        self.1.abort();
    }
}

// MARK: How it is done

impl Inner {
    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
    fn shown(&self) -> MutexGuard<'_, AccountState> {
        self.shown.lock().unwrap_or_else(PoisonError::into_inner)
    }
    fn era(&self) -> u64 {
        self.lock().era
    }

    /// The only way that work which waited for something touches the state again.
    fn change<T>(
        &self,
        era: u64,
        work: impl FnOnce(&mut State) -> Result<T, Fault>,
    ) -> Result<T, Fault> {
        let mut state = self.lock();
        if state.era != era {
            return Err(Fault::Outdated);
        }
        let result = work(&mut state);
        self.publish(&state);
        result
    }

    /// Tells the app if there is anything new to show.
    fn publish(&self, state: &State) {
        let new = self.show(state);
        let mut shown = self.shown();
        if *shown != new {
            *shown = new;
            self.changed.notify_one();
        }
    }

    fn show(&self, state: &State) -> AccountState {
        let devices = state
            .log
            .iter()
            .flat_map(|log| log.devices())
            .map(|device| {
                let now = state.presence.iter().find(|now| now.id == device.id);
                let is_this = device.id == self.id;
                AccountDevice {
                    id: device.id.to_string(),
                    name: device_name(&device.record.name),
                    platform: device.record.platform.into(),
                    look: device.record.look.clone(),
                    is_this,
                    is_online: state.is_connected && (is_this || now.is_some_and(|now| now.online)),
                    is_hosting: if is_this {
                        *self.hosting.borrow()
                    } else {
                        now.is_some_and(|now| now.hosting)
                    },
                    last_seen: now.and_then(|now| now.last_seen),
                }
            });
        let request = state.request.as_ref().map(|request| JoinRequest {
            id: request.id.to_string(),
            platform: request.platform.clone(),
            name: request.revealed.as_ref().map(|new| new.name.clone()),
            code: request.revealed.as_ref().map(|new| new.code.clone()),
        });
        AccountState {
            phase: state.phase.clone(),
            devices: devices.collect(),
            request,
            recovery_code: (state.recovery_code.as_ref())
                .map(|code| code.groups().into_iter().map(Into::into).collect()),
            person: state.person.clone(),
            is_connected: state.is_connected,
            last_checked: state.last_checked,
            problem: state.problem.clone(),
        }
    }

    /// Takes over a list that was checked.
    fn adopt(self: &Arc<Self>, state: &mut State, log: AccountLog) -> Result<(), Fault> {
        let saved = Saved {
            server: self.server.url.clone(),
            account: log.account(),
            entries: log.entries().to_vec(),
            person: state.person.clone(),
        };
        save(&*self.storage, FILE, &Some(saved))?;
        state.account = Some(log.account());
        state.log = Some(log);
        state.phase = AccountPhase::Active;
        state.problem = None;
        state.joining = None;
        state.recovered = None;
        self.connect(state);
        self.trust(state)
    }

    /// Makes the trusted devices match the list.
    fn trust(&self, state: &State) -> Result<(), Fault> {
        let others = || {
            let devices = state.log.iter().flat_map(|log| log.devices());
            devices.filter(|device| device.id != self.id)
        };
        let hosts = others()
            .filter(|device| DevicePlatform::from(device.record.platform).can_be_opened())
            .map(|device| Peer {
                key: device.record.device_key.into(),
                name: device_name(&device.record.name),
                added: now(),
                device_key: None,
                look: device.record.look.clone(),
                from_account: true,
            });
        let devices = others().map(|device| Peer {
            key: device.record.viewer_key.into(),
            name: device_name(&device.record.name),
            added: now(),
            device_key: Some(device.record.device_key.into()),
            look: None,
            from_account: true,
        });
        // Both, even if the first can't be saved.
        let hosts = self.hosts.match_account(hosts.collect());
        self.devices.match_account(devices.collect())?;
        Ok(hosts?)
    }

    fn forget(&self, state: &mut State) {
        if let Some(joining) = &state.joining {
            self.decline_later(joining.id);
        }
        self.server.use_token(None);
        state.disconnect();
        *state = State {
            era: state.era + 1,
            visit: state.visit,
            is_paused: state.is_paused,
            ..State::default()
        };
        // If this fails, the server says again next time that this device isn't on the account.
        let _ = save(&*self.storage, FILE, &None::<Saved>);
        if let Err(fault) = self.trust(state) {
            state.problem = fault.problem();
        }
    }

    /// Something that ends the work, and maybe the account on this device.
    fn fail(&self, era: u64, fault: Fault) {
        let _ = self.change(era, |state| {
            let problem = fault.problem();
            let keeps_list = state.phase == AccountPhase::Active;
            if problem == Some(AccountProblem::NotOnAccount) || !keeps_list {
                self.forget(state);
            }
            state.problem = problem;
            Ok(())
        });
    }

    /// The end of something the person asked for. The account stays as it is, unless this device isn't on it any more.
    fn report(&self, era: u64, result: Result<(), Fault>) {
        match result {
            Ok(()) => {}
            Err(Fault::Problem(AccountProblem::NotOnAccount)) => {
                self.fail(era, Fault::NOT_ON_ACCOUNT)
            }
            Err(fault) => {
                let _ = self.change(era, |state| {
                    state.problem = fault.problem();
                    Ok(())
                });
            }
        }
    }

    /// Tells the server without making anyone wait. Uses the token of this moment, because it may be gone in the next.
    fn decline_later(&self, join: Id) {
        let (server, token) = (self.server.clone(), self.server.token());
        self.runtime.spawn(async move {
            let path = format!("joins/{join}/decline");
            let _ = server
                .call::<Nothing>(Method::POST, &path, None, token)
                .await;
        });
    }

    // MARK: Requests

    /// One request, and once more with a new token if the server doesn't take this one.
    async fn ask<T: DeserializeOwned>(
        &self,
        era: u64,
        method: Method,
        path: &str,
        body: Option<Value>,
    ) -> Result<T, Fault> {
        let token = self.change(era, |_| Ok(self.server.token()))?;
        let reply = (self.server)
            .call(method.clone(), path, body.as_ref(), token)
            .await;
        match reply {
            Err(fault) if fault.is_refusal(401) => {
                self.renew(era).await?;
                let token = self.change(era, |_| Ok(self.server.token()))?;
                self.server.call(method, path, body.as_ref(), token).await
            }
            reply => reply,
        }
    }

    async fn challenge(&self) -> Result<Nonce, Fault> {
        let reply: Challenge = (self.server)
            .call(Method::POST, "challenge", None, None)
            .await?;
        Ok(reply.nonce)
    }

    /// Gets a new token, and hears whether this device is still on the list.
    async fn renew(&self, era: u64) -> Result<Standing, Fault> {
        let nonce = self.challenge().await?;
        let message = token_message(&self.server.host, &nonce);
        let signature = sign(&self.device_key, message, SignReason::Unattended).await?;
        let body =
            json!({ "deviceId": self.id, "nonce": text(nonce), "signature": text(signature) });
        let reply = self
            .server
            .call::<NewToken>(Method::POST, "token", Some(&body), None)
            .await;
        match reply {
            Ok(NewToken { state, token }) => self.change(era, |_| {
                self.server.use_token(Some(token));
                Ok(state)
            }),
            // Only this exact answer means the server doesn't know this device. Anything else may be a broken
            // server or something in between, and must not take every device of the owner off the account.
            Err(Fault::Refused { status: 401, code }) if code == "signIn" => {
                Err(Fault::NOT_ON_ACCOUNT)
            }
            Err(fault) => Err(fault),
        }
    }

    async fn entries(&self, era: u64, after: Option<u64>) -> Result<Vec<Entry>, Fault> {
        let path = after.map_or("entries".into(), |after| format!("entries?after={after}"));
        Ok(self
            .ask::<Entries>(era, Method::GET, &path, None)
            .await?
            .entries)
    }

    async fn head(&self, era: u64) -> Result<Head, Fault> {
        self.ask(era, Method::GET, "head", None).await
    }

    async fn joins(&self, era: u64) -> Result<Vec<Join>, Fault> {
        Ok(self
            .ask::<Joins>(era, Method::GET, "joins", None)
            .await?
            .joins)
    }

    /// Sends one entry. When the reply gets lost it finds out whether the entry arrived.
    async fn post(&self, era: u64, entry: &Entry, sequence: u64) -> Result<(), Fault> {
        let body = serde_json::to_value(entry).map_err(|_| Fault::server("request"))?;
        let mut lost = 0;
        loop {
            let reply = self
                .ask::<Nothing>(era, Method::POST, "entries", Some(body.clone()))
                .await;
            match reply {
                Ok(_) => return Ok(()),
                Err(Fault::Lost) if lost < 3 => {
                    lost += 1;
                    sleep(Duration::from_secs(1)).await;
                }
                Err(fault) if fault.is_refusal(409) && lost > 0 => {
                    let there = self.entries(era, sequence.checked_sub(1)).await?;
                    return if there.first() == Some(entry) {
                        Ok(())
                    } else {
                        Err(fault)
                    };
                }
                Err(fault) => return Err(fault),
            }
        }
    }

    // MARK: Signing in

    async fn sign_in(
        self: &Arc<Self>,
        era: u64,
        provider: &str,
        tokens: &dyn IdTokens,
    ) -> Result<(), Fault> {
        let nonce = self.challenge().await?;
        let id_token = tokens.ask(text(nonce)).await.map_err(|error| match error {
            PlatformError::Cancelled => Fault::Cancelled,
            PlatformError::Failed { .. } => Fault::Problem(AccountProblem::SignInFailed),
        })?;
        let message = signin_message(&self.server.host, &nonce, &self.record);
        let signature = sign(&self.device_key, message, SignReason::Unattended).await?;
        let body = json!({
            "provider": provider, "idToken": id_token, "nonce": text(nonce),
            "device": text(&self.record), "signature": text(signature),
        });
        let reply: SignedIn = (self.server)
            .call(Method::POST, "signin", Some(&body), None)
            .await?;
        self.change(era, |state| {
            self.server.use_token(Some(reply.token));
            state.account = Some(reply.account);
            state.person = person(&id_token);
            Ok(())
        })?;
        match reply.state {
            Standing::New => self.start_account(era, reply.account).await,
            Standing::Pending => self.ask_to_join(era).await,
            Standing::Active => self.take_up(era, reply.account).await,
        }
    }

    async fn start_account(self: &Arc<Self>, era: u64, account: Id) -> Result<(), Fault> {
        let (code, mut log) = (new_code()?, AccountLog::new(account));
        let change = Change::Start {
            record: &self.record,
            recovery_key: &code.key().public(),
        };
        let entry = self
            .viewer_entry(log.write(&change, now()), SignReason::StartAccount)
            .await?;
        log.append(entry.clone())?;
        match self.post(era, &entry, 0).await {
            Ok(()) => {}
            // Another new device was quicker, so this one has to ask it.
            Err(fault) if fault.is_refusal(409) => return self.ask_to_join(era).await,
            Err(fault) => return Err(fault),
        }
        self.change(era, |state| {
            state.recovery_code = Some(code);
            self.adopt(state, log)
        })
    }

    /// The server has this device on a list that this device doesn't hold, for example because its files were lost.
    async fn take_up(self: &Arc<Self>, era: u64, account: Id) -> Result<(), Fault> {
        let turn = self.turn.lock().await;
        let log = AccountLog::read(account, self.entries(era, None).await?)?;
        if matches!(log.devices(), [only] if only.id == self.id && only.record.viewer_key == self.viewer_public)
        {
            // A list of only this device asks us to trust nobody. Leaving it would lock the owner out for good.
            self.change(era, |state| self.adopt(state, log))?;
            // The code may never have been shown, if the connection broke while the account was being made.
            return match self.new_recovery_code(era).await {
                Err(Fault::Cancelled) => Ok(()),
                result => {
                    self.report(era, result);
                    Ok(())
                }
            };
        }
        // Otherwise the server's word isn't enough: leave, and ask to be added like any new device.
        drop(turn);
        let body = log.write(&Change::Remove { device: self.id }, now());
        let entry = self.device_entry(body).await?;
        self.post(era, &entry, log.entries().len() as u64).await?;
        self.renew(era).await?;
        self.ask_to_join(era).await
    }

    // MARK: This device is new

    async fn ask_to_join(self: &Arc<Self>, era: u64) -> Result<(), Fault> {
        let nonce = random()?;
        let commit = join_commit(&nonce, &self.record);
        let body = json!({ "commit": text(commit) });
        let Asked { id } = self.ask(era, Method::POST, "joins", Some(body)).await?;
        self.change(era, |state| {
            state.joining = Some(Joining {
                id,
                nonce,
                commit,
                head: None,
                agreed: false,
                started: Instant::now(),
            });
            state.phase = AccountPhase::Waiting { code: None };
            self.connect(state);
            Ok(())
        })
    }

    async fn check_join(self: &Arc<Self>, era: u64) -> Result<(), Fault> {
        if self.finish_recovery(era).await? {
            return Ok(());
        }
        let mine = |state: &State| {
            let joining = state.joining.as_ref()?;
            Some((joining.id, joining.nonce, joining.commit))
        };
        let Some((id, nonce, commit)) = self.change(era, |state| Ok(mine(state)))? else {
            return Ok(());
        };
        let joins = self.joins(era).await?;
        let join = joins.into_iter().find(|join| join.id == id);
        if join.as_ref().is_some_and(|join| join.declined) {
            return Err(Fault::Problem(AccountProblem::Declined));
        }
        let is_new = self.change(era, |state| {
            Ok(state
                .joining
                .as_ref()
                .is_some_and(|mine| mine.head.is_none()))
        })?;
        if let Some(answer) = join.and_then(|join| join.answer)
            && is_new
        {
            let body = json!({ "nonce": text(nonce), "device": text(&self.record) });
            let path = format!("joins/{id}/reveal");
            match self
                .ask::<Nothing>(era, Method::POST, &path, Some(body))
                .await
            {
                // It got there before, but we never heard.
                Err(fault) if fault.is_refusal(409) => {}
                reply => {
                    reply?;
                }
            }
            self.change(era, |state| {
                let Some(account) = state.account else {
                    return Ok(());
                };
                if let Some(joining) = &mut state.joining
                    && joining.head.is_none()
                {
                    joining.head = Some(answer.head);
                    let (nonce, record) = (&joining.nonce, &self.record);
                    let code =
                        join_code(account, &commit, &answer.nonce, &answer.head, nonce, record);
                    state.phase = AccountPhase::Waiting { code: Some(code) };
                }
                Ok(())
            })?;
        }

        let (agreed, is_late, account) = self.change(era, |state| {
            let joining = state.joining.as_ref();
            let agreed = joining
                .filter(|mine| mine.agreed)
                .and_then(|mine| mine.head);
            let is_late = joining.is_some_and(|mine| mine.started.elapsed() > JOIN_LIFE);
            Ok((agreed, is_late, state.account))
        })?;
        let not_yet = || match is_late {
            true => Err(Fault::Problem(AccountProblem::Expired)),
            false => Ok(()),
        };
        let (Some(head), Some(account)) = (agreed, account) else {
            return not_yet();
        };
        let entries = match self.entries(era, None).await {
            // The server shows the list only to devices that are on it.
            Err(fault) if fault.is_refusal(403) => return not_yet(),
            entries => entries?,
        };
        let log = AccountLog::read(account, entries)?;
        if log.device(self.id).is_none() || !log.continues(&head, &self.record) {
            return Err(Fault::UNTRUSTED);
        }
        self.change(era, |state| self.adopt(state, log))
    }

    async fn recover(self: &Arc<Self>, era: u64, typed: &str) -> Result<(), Fault> {
        let wrong = Fault::Problem(AccountProblem::WrongRecoveryCode);
        let account = self.change(era, |state| {
            state.problem = None;
            let is_waiting = matches!(state.phase, AccountPhase::Waiting { .. });
            Ok(state
                .account
                .filter(|_| is_waiting && state.recovered.is_none()))
        })?;
        let Some(account) = account else {
            return Ok(());
        };
        let code = RecoveryCode::read(typed).ok_or(wrong.clone())?;
        // The entry is signed by the code. This only makes sure that the owner is here.
        let present = [b"tiptop present v1".as_slice(), &random::<32>()?].concat();
        sign(&self.viewer_key, present, SignReason::Recover).await?;

        let next = new_code()?;
        let Head { sequence, previous } = self.head(era).await?;
        let body = write_recover(
            account,
            sequence,
            &previous,
            &self.record,
            &next.key().public(),
            now(),
        );
        let key = code.key();
        let entry = Entry {
            signature: key.sign(&entry_message(&body)),
            signer: key.public(),
            body,
        };
        match self.post(era, &entry, sequence).await {
            Err(Fault::Refused { status: 400, .. }) => return Err(wrong),
            result => result?,
        }
        // From here on the old code is gone, so the new one must not get lost with the connection.
        self.change(era, |state| {
            state.recovered = Some(Recovered { entry, code: next });
            if let Some(joining) = &state.joining {
                self.decline_later(joining.id);
            }
            Ok(())
        })?;
        self.wake.notify_one();
        self.finish_recovery(era).await.map(|_| ())
    }

    /// `false` if this device isn't recovering an account. Tried again until it works.
    async fn finish_recovery(self: &Arc<Self>, era: u64) -> Result<bool, Fault> {
        let account = self.change(era, |state| {
            Ok(state.account.filter(|_| state.recovered.is_some()))
        })?;
        let Some(account) = account else {
            return Ok(false);
        };
        let log = AccountLog::read(account, self.entries(era, None).await?)?;
        self.change(era, |state| {
            let Some(recovered) = state.recovered.take() else {
                return Ok(true);
            };
            if log.entries().last() != Some(&recovered.entry) {
                return Err(Fault::UNTRUSTED);
            }
            state.recovery_code = Some(recovered.code);
            self.adopt(state, log).map(|()| true)
        })
    }

    // MARK: Another device is new

    async fn look(&self, era: u64, id: &str) -> Result<(), Fault> {
        let answer = self.change(era, |state| {
            let (Some(log), Some(request)) = (&state.log, &mut state.request) else {
                return Ok(None);
            };
            if request.id.to_string() != id || request.revealed.is_some() {
                return Ok(None);
            }
            // Known here before it is sent: the other device may answer before the server's reply gets here.
            if request.answer.is_none() {
                request.answer = Some(Answer {
                    nonce: random()?,
                    head: log.head(),
                });
            }
            state.problem = None;
            Ok(request.answer.clone())
        })?;
        let Some(Answer { nonce, head }) = answer else {
            return Ok(());
        };
        let body = json!({ "nonce": text(nonce), "head": text(head) });
        let path = format!("joins/{id}/answer");
        let reply = self
            .ask::<Nothing>(era, Method::POST, &path, Some(body))
            .await;
        self.wake.notify_one();
        match reply {
            // Another device is already on it, or our own answer did arrive. The next look at the list tells.
            Err(fault) if fault.is_refusal(409) => Ok(()),
            reply => reply.map(|_| ()),
        }
    }

    async fn approve(self: &Arc<Self>, era: u64) -> Result<(), Fault> {
        let request = self.change(era, |state| {
            state.problem = None;
            let request = state.request.as_ref();
            Ok(request.and_then(|request| {
                let new = request.revealed.as_ref()?;
                Some((request.id, new.record.clone(), new.name.clone()))
            }))
        })?;
        let Some((id, record, device)) = request else {
            return Ok(());
        };
        let change = Change::Add { record: &record };
        let log = self
            .send(era, change, SignReason::AddDevice { device })
            .await?;
        self.change(era, |state| {
            state.dismissed.insert(id);
            state.request.take_if(|request| request.id == id);
            self.adopt(state, log)
        })
    }

    async fn check_requests(&self, era: u64) -> Result<(), Fault> {
        let joins = self.joins(era).await?;
        self.change(era, |state| {
            let Some(account) = state.account else {
                return Ok(());
            };
            let Some(mut request) = state.request.take() else {
                let is_open = |join: &&Join| {
                    join.answer.is_none() && !join.declined && !state.dismissed.contains(&join.id)
                };
                state.request = joins.iter().find(is_open).map(|join| Request {
                    id: join.id,
                    platform: join.platform.chars().take(24).collect(),
                    commit: join.commit,
                    answer: None,
                    revealed: None,
                });
                return Ok(());
            };
            let join = joins
                .into_iter()
                .find(|join| join.id == request.id && !join.declined);
            let Some(join) = join else {
                return Ok(());
            };
            let ours = request.answer.as_ref().map(|answer| answer.nonce);
            if join.answer.is_some_and(|answer| Some(answer.nonce) != ours) {
                // Another device of the owner's is on it.
                return Ok(());
            }
            if let (Some(reveal), Some(answer), None) =
                (join.reveal, &request.answer, &request.revealed)
            {
                let record = Record::read(&reveal.device);
                let is_honest = join_commit(&reveal.nonce, &reveal.device) == request.commit;
                let Some(record) = record.ok().filter(|_| is_honest) else {
                    state.dismissed.insert(request.id);
                    self.decline_later(request.id);
                    return Ok(());
                };
                let code = join_code(
                    account,
                    &request.commit,
                    &answer.nonce,
                    &answer.head,
                    &reveal.nonce,
                    &reveal.device,
                );
                request.revealed = Some(Revealed {
                    record: reveal.device,
                    name: device_name(&record.name),
                    code,
                });
            }
            state.request = Some(request);
            Ok(())
        })
    }

    // MARK: Managing

    async fn remove(self: &Arc<Self>, era: u64, id: Id) -> Result<(), Fault> {
        let device = self.change(era, |state| {
            state.problem = None;
            let device = state.log.as_ref().and_then(|log| log.device(id));
            Ok(device.map(|device| device_name(&device.record.name)))
        })?;
        let Some(device) = device else { return Ok(()) };
        let change = Change::Remove { device: id };
        let log = self
            .send(era, change, SignReason::RemoveDevice { device })
            .await?;
        self.change(era, |state| self.adopt(state, log))
    }

    async fn new_recovery_code(self: &Arc<Self>, era: u64) -> Result<(), Fault> {
        self.change(era, |state| {
            state.problem = None;
            Ok(())
        })?;
        let code = new_code()?;
        let recovery_key = &code.key().public();
        let log = self
            .send(
                era,
                Change::Recovery { recovery_key },
                SignReason::NewRecoveryCode,
            )
            .await?;
        self.change(era, |state| {
            state.recovery_code = Some(code);
            self.adopt(state, log)
        })
    }

    async fn sign_out(self: &Arc<Self>, era: u64) -> Result<(), Fault> {
        let devices = self.change(era, |state| {
            state.problem = None;
            if state.log.is_none() {
                self.forget(state);
            }
            Ok(state.log.as_ref().map_or(0, |log| log.devices().len()))
        })?;
        match devices {
            0 => return Ok(()),
            1 => return self.delete_account(era).await,
            _ => {}
        }
        match self
            .send(
                era,
                Change::Remove { device: self.id },
                SignReason::Unattended,
            )
            .await
        {
            Ok(_) | Err(Fault::Problem(AccountProblem::NotOnAccount)) => {}
            Err(fault) => return Err(fault),
        }
        self.change(era, |state| {
            self.forget(state);
            Ok(())
        })
    }

    async fn delete_account(self: &Arc<Self>, era: u64) -> Result<(), Fault> {
        let account = self.change(era, |state| {
            state.problem = None;
            Ok(state.log.as_ref().map(AccountLog::account))
        })?;
        let Some(account) = account else {
            return Ok(());
        };
        let nonce = self.challenge().await?;
        let message = delete_message(&self.server.host, &nonce, account);
        let signature = sign(&self.viewer_key, message, SignReason::DeleteAccount).await?;
        let body = json!({ "nonce": text(nonce), "signature": text(signature) });
        match self
            .ask::<Nothing>(era, Method::DELETE, "account", Some(body))
            .await
        {
            Ok(_) | Err(Fault::Problem(AccountProblem::NotOnAccount)) => {}
            Err(fault) => return Err(fault),
        }
        self.change(era, |state| {
            self.forget(state);
            Ok(())
        })
    }

    /// Signs one change and sends it. If another device was quicker, signs once more on top of its change. Returns the new list.
    async fn send(
        self: &Arc<Self>,
        era: u64,
        change: Change<'_>,
        reason: SignReason,
    ) -> Result<AccountLog, Fault> {
        let mut tries = 0;
        loop {
            self.fetch_entries(era).await?;
            let mut log = self.log(era)?;
            let sequence = log.entries().len() as u64;
            let body = log.write(&change, now());
            // Only this device's own removal is signed without a person.
            let entry = match reason {
                SignReason::Unattended => self.device_entry(body).await?,
                _ => self.viewer_entry(body, reason.clone()).await?,
            };
            log.append(entry.clone())?;
            match self.post(era, &entry, sequence).await {
                Err(fault) if fault.is_refusal(409) && tries < 2 => tries += 1,
                Err(fault) if fault.is_refusal(403) => return Err(Fault::NOT_ON_ACCOUNT),
                result => return result.map(|()| log),
            }
        }
    }

    fn log(&self, era: u64) -> Result<AccountLog, Fault> {
        self.change(era, |state| state.log.clone().ok_or(Fault::NOT_ON_ACCOUNT))
    }

    async fn viewer_entry(&self, body: Vec<u8>, reason: SignReason) -> Result<Entry, Fault> {
        let signature = sign(&self.viewer_key, entry_message(&body), reason).await?;
        Ok(Entry {
            body,
            signer: self.viewer_public,
            signature,
        })
    }

    async fn device_entry(&self, body: Vec<u8>) -> Result<Entry, Fault> {
        let message = entry_message(&body);
        let signature = sign(&self.device_key, message, SignReason::Unattended).await?;
        Ok(Entry {
            body,
            signer: self.device_public,
            signature,
        })
    }

    // MARK: Staying up to date

    fn connect(self: &Arc<Self>, state: &mut State) {
        if state.is_paused || state.connection.is_some() {
            return;
        }
        state.visit += 1;
        let (era, visit) = (state.era, state.visit);
        let stay = self.runtime.spawn(self.clone().stay_connected(era, visit));
        let sync = self.runtime.spawn(self.clone().stay_in_sync(era));
        state.connection = Some(Connection([stay.abort_handle(), sync.abort_handle()]));
    }

    async fn stay_connected(self: Arc<Self>, era: u64, visit: u64) {
        let mut delay = Duration::from_secs(1);
        loop {
            if self.stay(era, visit, &mut delay).await == Err(Fault::NOT_ON_ACCOUNT) {
                self.fail(era, Fault::NOT_ON_ACCOUNT);
                return;
            }
            if self.connected(era, visit, false).is_err() {
                return;
            }
            // Spread out, so that a restarted server isn't hit by everyone at once.
            let spread = random::<1>().map_or(1.0, |[byte]| 0.7 + f64::from(byte) / 255.0 * 0.6);
            sleep(delay.mul_f64(spread)).await;
            delay = (delay * 2).min(SLOWEST_RETRY);
        }
    }

    fn connected(&self, era: u64, visit: u64, is_connected: bool) -> Result<(), Fault> {
        self.change(era, |state| {
            if state.visit != visit {
                return Err(Fault::Outdated);
            }
            state.is_connected = is_connected;
            Ok(())
        })
    }

    /// One connection from beginning to end.
    async fn stay(
        self: &Arc<Self>,
        era: u64,
        visit: u64,
        delay: &mut Duration,
    ) -> Result<(), Fault> {
        self.check_standing(era).await?;
        let mut socket = self.server.socket("live").await?;
        let mut hosting = self.hosting.subscribe();
        hosting.mark_changed();
        let mut pings = interval(PING_EVERY);
        pings.set_missed_tick_behavior(MissedTickBehavior::Delay);
        let mut looks = interval(LOOK_AGAIN);
        looks.set_missed_tick_behavior(MissedTickBehavior::Delay);
        let (mut greeted, mut looked) = (false, Instant::now());
        let mut answer_by: Option<Instant> = None;
        loop {
            let say = tokio::select! {
                message = socket.next() => {
                    match message {
                        Some(Ok(Message::Text(text))) => self.hear(era, &text),
                        Some(Ok(Message::Pong(_))) => {
                            answer_by = None;
                            if !greeted {
                                greeted = true;
                                *delay = Duration::from_secs(1);
                                self.connected(era, visit, true)?;
                                self.wake.notify_one();
                            }
                        }
                        Some(Ok(Message::Ping(_) | Message::Binary(_) | Message::Frame(_))) => {}
                        Some(Ok(Message::Close(_)) | Err(_)) | None => return Ok(()),
                    }
                    continue;
                }
                // A sleeping computer or a changed network leaves a dead connection behind; a ping finds out.
                _ = pings.tick() => {
                    answer_by.get_or_insert(Instant::now() + ANSWER_WITHIN);
                    Message::Ping(Default::default())
                }
                () = sleep_until(answer_by.unwrap_or_else(Instant::now)), if answer_by.is_some() => return Ok(()),
                _ = looks.tick(), if greeted => {
                    let is_waiting = self.change(era, |state| Ok(state.is_behind || state.joining.is_some() || state.request.is_some()))?;
                    if is_waiting || looked.elapsed() > LOOK_ANYWAY {
                        looked = Instant::now();
                        self.wake.notify_one();
                    }
                    continue;
                }
                _ = hosting.changed() => {
                    Message::text(json!({ "hosting": *hosting.borrow_and_update() }).to_string())
                }
            };
            if !matches!(timeout(ANSWER_WITHIN, socket.send(say)).await, Ok(Ok(()))) {
                return Ok(());
            }
        }
    }

    /// The server only gives hints. Nothing here waits, so the socket is always being read.
    fn hear(self: &Arc<Self>, era: u64, text: &str) {
        let Ok(hint) = serde_json::from_str::<Hint>(text) else {
            return;
        };
        if hint.changed.is_some() {
            self.wake.notify_one();
        }
        if let Some(call) = hint.call
            && *self.hosting.borrow()
            && let Ok(slot) = self.calls.clone().try_acquire_owned()
        {
            let inner = self.clone();
            self.runtime.spawn(async move {
                let stream = inner.relay(era, &format!("relay?call={call}")).await;
                drop(slot);
                if let Ok(stream) = stream {
                    (inner.called)(stream);
                }
            });
        }
    }

    async fn check_standing(&self, era: u64) -> Result<(), Fault> {
        let standing = self.renew(era).await?;
        self.change(era, |state| match (&state.phase, standing) {
            (AccountPhase::Active, Standing::New | Standing::Pending) => Err(Fault::NOT_ON_ACCOUNT),
            _ => Ok(()),
        })
    }

    async fn relay(&self, era: u64, path: &str) -> Result<RelayStream, Fault> {
        if !self.server.token_is_fresh() {
            self.renew(era).await?;
        }
        let socket = match self.server.socket(path).await {
            Err(fault) if fault.is_refusal(401) => {
                self.renew(era).await?;
                self.server.socket(path).await?
            }
            socket => socket?,
        };
        self.change(era, |_| Ok(relay::open(socket)))
    }

    /// Looks at the server whenever something says there may be news. One look at a time.
    async fn stay_in_sync(self: Arc<Self>, era: u64) {
        loop {
            self.wake.notified().await;
            let phase = match self.change(era, |state| Ok(state.phase.clone())) {
                Ok(phase) => phase,
                Err(_) => return,
            };
            let result = match phase {
                AccountPhase::Waiting { .. } => self.check_join(era).await,
                AccountPhase::Active => self.check_account(era).await,
                AccountPhase::SignedOut | AccountPhase::Working => Ok(()),
            };
            // Being offline or refused for a moment never throws anything away. The next look will do.
            let is_passing = matches!(
                result,
                Err(Fault::Cancelled
                    | Fault::Lost
                    | Fault::Refused { .. }
                    | Fault::Problem(
                        AccountProblem::Offline
                            | AccountProblem::Busy
                            | AccountProblem::Server { .. }
                    ))
            );
            let _ = self.change(era, |state| {
                state.is_behind = is_passing;
                Ok(())
            });
            match result {
                Err(fault) if !is_passing => self.fail(era, fault),
                _ => {}
            }
        }
    }

    async fn check_account(self: &Arc<Self>, era: u64) -> Result<(), Fault> {
        let result = async {
            self.fetch_entries(era).await?;
            let Devices { devices } = self.ask(era, Method::GET, "devices", None).await?;
            self.change(era, |state| {
                state.presence = devices;
                state.last_checked = Some(now());
                Ok(())
            })?;
            self.check_requests(era).await
        }
        .await;
        match result {
            // Not on the list, says the server. Make sure, because that ends the account here.
            Err(fault) if fault.is_refusal(403) => self.check_standing(era).await,
            result => result,
        }
    }

    async fn fetch_entries(self: &Arc<Self>, era: u64) -> Result<(), Fault> {
        let mut log = self.log(era)?;
        let known = log.entries().len();
        let new = self.entries(era, (known as u64).checked_sub(1)).await?;
        if new.is_empty() {
            return Ok(());
        }
        // Checked one by one. What was already verified is never replaced.
        for entry in new {
            log.append(entry)?;
        }
        if log.device(self.id).is_none() {
            return Err(Fault::NOT_ON_ACCOUNT);
        }
        self.change(era, |state| {
            // Someone else here may have been quicker.
            let is_next = (state.log.as_ref()).is_some_and(|now| now.entries().len() == known);
            if is_next {
                self.adopt(state, log)
            } else {
                Ok(())
            }
        })
    }
}

impl State {
    fn disconnect(&mut self) {
        self.visit += 1;
        self.connection = None;
        self.is_connected = false;
    }
}

// MARK: Small things

impl DevicePlatform {
    /// Phones only open other devices.
    pub fn can_be_opened(self) -> bool {
        matches!(self, Self::Mac | Self::Windows | Self::Linux)
    }
}

impl From<Platform> for DevicePlatform {
    fn from(platform: Platform) -> Self {
        match platform {
            Platform::Mac => Self::Mac,
            Platform::Windows => Self::Windows,
            Platform::Linux => Self::Linux,
            Platform::Ios => Self::Ios,
            Platform::Android => Self::Android,
        }
    }
}

impl From<DevicePlatform> for Platform {
    fn from(platform: DevicePlatform) -> Self {
        match platform {
            DevicePlatform::Mac => Self::Mac,
            DevicePlatform::Windows => Self::Windows,
            DevicePlatform::Linux => Self::Linux,
            DevicePlatform::Ios => Self::Ios,
            DevicePlatform::Android => Self::Android,
        }
    }
}

async fn sign(
    key: &Arc<dyn SigningKey>,
    message: Vec<u8>,
    reason: SignReason,
) -> Result<Signature, Fault> {
    let signature = key.sign(message, reason).await?;
    signature.try_into().map_err(|_| {
        Fault::Problem(AccountProblem::Device {
            why: "a signature has the wrong length".into(),
        })
    })
}

fn random<const N: usize>() -> Result<[u8; N], Fault> {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).map_err(|error| {
        Fault::Problem(AccountProblem::Device {
            why: error.to_string(),
        })
    })?;
    Ok(bytes)
}

fn new_code() -> Result<RecoveryCode, Fault> {
    Ok(RecoveryCode::new(&random()?))
}

fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |time| time.as_millis() as i64)
}

/// Bytes in JSON.
fn text(bytes: impl AsRef<[u8]>) -> String {
    BASE64_STANDARD.encode(bytes)
}

/// The email in the ID token, to show who is signed in. For the eye only; the server decides who it is.
fn person(id_token: &str) -> Option<String> {
    #[derive(Deserialize)]
    struct Claims {
        email: Option<String>,
        sub: Option<String>,
    }
    let short = |name: String| name.chars().take(100).collect();
    if let Ok(claims) = serde_json::from_str::<Claims>(id_token) {
        return claims.email.or(claims.sub).map(short);
    }
    let payload = id_token.split('.').nth(1)?;
    let payload = BASE64_URL_SAFE_NO_PAD
        .decode(payload.trim_end_matches('='))
        .ok()?;
    serde_json::from_slice::<Claims>(&payload)
        .ok()?
        .email
        .map(short)
}
