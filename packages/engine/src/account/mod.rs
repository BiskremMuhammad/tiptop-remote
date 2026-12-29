//! Signing in, adding devices and keeping the list of them. The same as `AccountService` in Swift.
//!
//! It decides which devices are the owner's. It never opens one: that still takes a biometric or the PIN, every time.
//! The rules are `packages/protocol/ACCOUNT.md`, and the list itself is checked by `packages/account`.

mod connection;
mod profile;
mod relay;
mod server;
mod service;
mod signin;
mod wire;

use std::{
    collections::HashSet,
    sync::{Arc, Mutex, MutexGuard, PoisonError, atomic::AtomicU64},
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use base64::{Engine, prelude::*};
use hyper::Method;
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use serde_json::{Value, json};
use tiptop_account::{
    AccountLog, Change, Entry, Hash, Id, Key, Nonce, Record, RecoveryCode, Refusal, Signature,
    delete_message, entry_message, join_code, join_commit, take_off_message, token_message,
};
use tokio::{
    runtime::Handle,
    sync::{Notify, Semaphore, watch},
    task::{AbortHandle, JoinHandle},
    time::{Instant, sleep},
};

use profile::{Introduction, Profile};
pub use relay::RelayStream;
use server::Server;
pub use service::*;
use signin::Person;
use wire::*;

use crate::{
    error::{Error, PlatformError},
    keys::{SignReason, SigningKey},
    peers::{Peer, PeerStore, Storage, device_name, save},
};

/// The name in [`Storage`].
const FILE: &str = "account";
/// How long a request may be answered. The server keeps it as long.
const JOIN_LIFE: Duration = Duration::from_secs(600);
/// Between two tries to get off the list.
const SLOWEST_LEAVING: Duration = Duration::from_secs(30);
/// A connection that stays silent for this long after a ping is dead.
const ANSWER_WITHIN: Duration = Duration::from_secs(10);
const PING_EVERY: Duration = Duration::from_secs(25);
/// Hints can get lost, and while someone waits for a code every second counts.
const LOOK_AGAIN: Duration = Duration::from_secs(2);
const LOOK_ANYWAY: Duration = Duration::from_secs(60);
const SLOWEST_RETRY: Duration = Duration::from_secs(60);
/// The server stops at 1,000, except for removing devices.
const MOST_ENTRIES: usize = 1_100;
/// Recovery codes in a row whose fate is unknown.
const MOST_UNSAVED: usize = 16;
/// More ways to sign in than there are.
const MOST_SIGN_INS: usize = 8;
/// Relay connections being opened for viewers at the same time.
const CALLS: usize = 8;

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
            Self::Refused { status: 403, code } if code == "noNewAccounts" => {
                Some(AccountProblem::NoAccountHere)
            }
            Self::Refused { status: 403, code } if code == "madeAccount" => {
                Some(AccountProblem::MadeAccount)
            }
            Self::Refused { status: 403, code } if code == "onList" => {
                Some(AccountProblem::SameAccount)
            }
            Self::Refused { code, .. } => Some(AccountProblem::Server { code }),
            Self::Lost => Some(AccountProblem::Offline),
            Self::Problem(problem) => Some(problem),
        }
    }

    /// The server may have done it anyway.
    fn is_unsure(&self) -> bool {
        matches!(
            self,
            Self::Lost
                | Self::Refused {
                    status: 408 | 500..,
                    ..
                }
        )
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

// MARK: State

/// What stays on this device. Checked again from its first signature whenever it is read.
#[derive(Serialize, Deserialize)]
struct Saved {
    server: String,
    account: Id,
    entries: Vec<Entry>,
    person: Option<String>,
    /// Public keys of recovery codes made here that nobody said they saved, oldest first.
    #[serde(
        default,
        skip_serializing_if = "Vec::is_empty",
        rename = "unsavedCodes",
        with = "crate::b64::list"
    )]
    unsaved: Vec<Vec<u8>>,
    #[serde(default)]
    profile: Profile,
    #[serde(default = "unasked", rename = "profileVersion")]
    profile_version: i64,
}

/// The version of a profile that we never asked for.
fn unasked() -> i64 {
    -1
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

/// A new recovery code whose entry was sent. It counts, and is shown, once the list says so, even if the answer got lost.
struct Held {
    sequence: usize,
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

/// Whether the person already uses the app with the other way to sign in.
struct Question {
    other_way: &'static str,
    /// What was sent. It goes out once more, with their answer in it.
    body: Value,
    person: Person,
    /// Their answer is on its way, so another press does nothing.
    is_answered: bool,
}

struct State {
    /// Goes up with every sign-out. Work that began before it has no say after it.
    era: u64,
    phase: AccountPhase,
    log: Option<AccountLog>,
    account: Option<Id>,
    person: Option<String>,
    profile: Profile,
    /// Which one the server gave us. 0 is none yet, -1 that we haven't asked.
    profile_version: i64,
    introduction: Option<Introduction>,
    presence: Vec<Presence>,
    joining: Option<Joining>,
    request_ended: bool,
    end_reason: Option<AccountProblem>,
    /// The last request that ended without this device on the account, whoever ended it. See [`Inner::take_back`].
    refused: Option<Id>,
    may_be_listed: bool,
    taking_back: Option<JoinHandle<()>>,
    is_asking_again: bool,
    /// The server said so when the person signed in.
    can_start_own: bool,
    is_starting_own: bool,
    /// Its keys were on the list of the account that isn't the person's, so they could be put there again without end.
    wants_new_keys: bool,
    /// It was on the account's list when the person signed in, without anybody here having agreed.
    was_listed: bool,
    /// The account's list or something signed in it doesn't add up, or is too new. Stays until a look at the server finds it right again,
    /// whatever else the person does meanwhile.
    warning: Option<AccountProblem>,
    /// Which way they signed in.
    provider: Option<String>,
    /// The server wants the person's answer before it does anything. Never saved, and never used for another sign-in.
    question: Option<Question>,
    is_owner_asked: bool,
    /// While the account is being recovered it doesn't matter what others say to the request to join.
    is_recovering: bool,
    held: Vec<Held>,
    request: Option<Request>,
    /// The person here said yes to a request, and it isn't done yet.
    is_adding: bool,
    /// That yes may be on its way to the server, so a no comes too late.
    is_sending: bool,
    dismissed: HashSet<Id>,
    recovery_code: Option<RecoveryCode>,
    unsaved: Vec<Vec<u8>>,
    problem: Option<AccountProblem>,
    is_connected: bool,
    last_checked: Option<i64>,
    last_looked: Option<i64>,
    /// The last look at the server didn't succeed.
    is_behind: bool,
    is_paused: bool,
    /// The person is signing out, so hearing that this device is off the account is no surprise.
    is_leaving: bool,
    connection: Option<Connection>,
    /// Goes up with every connection, so that an old one can't speak for the next.
    visit: u64,
}

impl Default for State {
    fn default() -> Self {
        Self {
            era: 0,
            phase: AccountPhase::SignedOut,
            log: None,
            account: None,
            person: None,
            profile: Profile::default(),
            profile_version: unasked(),
            introduction: None,
            presence: vec![],
            joining: None,
            request_ended: false,
            end_reason: None,
            refused: None,
            may_be_listed: false,
            taking_back: None,
            is_asking_again: false,
            can_start_own: false,
            is_starting_own: false,
            wants_new_keys: false,
            was_listed: false,
            warning: None,
            provider: None,
            question: None,
            is_owner_asked: false,
            is_recovering: false,
            held: vec![],
            request: None,
            is_adding: false,
            is_sending: false,
            dismissed: HashSet::new(),
            recovery_code: None,
            unsaved: vec![],
            problem: None,
            is_connected: false,
            last_checked: None,
            last_looked: None,
            is_behind: false,
            is_paused: false,
            is_leaving: false,
            connection: None,
            visit: 0,
        }
    }
}

/// Dropping it ends the connection.
struct Connection([AbortHandle; 2]);

impl Drop for Connection {
    fn drop(&mut self) {
        self.0.iter().for_each(AbortHandle::abort);
    }
}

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
    /// `JOIN_LIFE` in milliseconds. Tests wait for less.
    join_life: AtomicU64,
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

    /// Before something that can't be taken back.
    fn is_still(&self, era: u64) -> Result<(), Fault> {
        match self.era() == era {
            true => Ok(()),
            false => Err(Fault::Outdated),
        }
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
                    name: state.name_of(device.id, &device.record),
                    own_name: device_name(&device.record.name),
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
            request_ended: state.request_ended,
            end_reason: state.end_reason.clone(),
            is_owner_asked: state.is_owner_asked,
            recovery_code: (state.recovery_code.as_ref())
                .map(|code| code.groups().into_iter().map(Into::into).collect()),
            is_recovery_code_unsaved: state.recovery_code.is_none()
                && state.unsaved_code().is_some(),
            person: state.person.clone(),
            name: state.profile.name.clone(),
            photo: state.profile.photo.clone(),
            is_connected: state.is_connected,
            last_checked: state.last_checked,
            last_looked: state.last_looked,
            stay: state.era,
            problem: state.warning.as_ref().or(state.problem.as_ref()).cloned(),
            has_agreed: state.joining.as_ref().is_some_and(|mine| mine.agreed),
            may_be_listed: state.may_be_listed,
            is_adding: state.is_adding,
            can_start_own: state.can_start_own
                && !state.wants_new_keys
                && matches!(state.phase, AccountPhase::Waiting { .. }),
            needs_new_keys: (state.account)
                .filter(|_| state.wants_new_keys && !state.may_be_listed)
                .map(|account| account.to_string()),
            same_address: (state.question.as_ref()).map(|question| question.other_way.into()),
        }
    }

    /// Takes over a list that was checked.
    fn adopt(self: &Arc<Self>, state: &mut State, log: AccountLog) -> Result<(), Fault> {
        let is_current = |code: &RecoveryCode| Some(&code.key().public()) == log.recovery_key();
        if let Some(at) = state.held.iter().position(|held| is_current(&held.code)) {
            state.recovery_code = Some(state.held.swap_remove(at).code);
        }
        // Another of the owner's devices may have made a newer one.
        state.recovery_code.take_if(|code| !is_current(code));
        // Whatever hasn't arrived by now never will.
        state
            .held
            .retain(|held| held.sequence >= log.entries().len());
        state.account = Some(log.account());
        state.log = Some(log);
        // Codes from before the current one are of no use to anybody.
        let older = state.unsaved_code().unwrap_or(0);
        state.unsaved.drain(..older);
        let saved = self.save(state);
        if state.phase != AccountPhase::Active {
            // The list doesn't say who is online, and the server's hint may have come before this.
            self.wake.notify_one();
        }
        state.phase = AccountPhase::Active;
        (state.problem, state.warning) = (None, None);
        (state.joining, state.request_ended, state.end_reason) = (None, false, None);
        state.can_start_own = false;
        state.nothing_to_take_back();
        self.connect(state);
        // Whoever was removed is out, even if the disk is full.
        self.trust(state).and(saved)
    }

    /// After a change of our own. The look at the server that runs beside may have brought that change and a newer one already, and with an
    /// older list a device that was just removed would be trusted again. An equally long one has our change last too, so nothing is new in it.
    fn adopt_newer(self: &Arc<Self>, state: &mut State, log: AccountLog) -> Result<(), Fault> {
        let known = state.log.as_ref().map_or(0, |log| log.entries().len());
        if log.entries().len() > known {
            self.adopt(state, log)
        } else {
            Ok(())
        }
    }

    fn save(&self, state: &State) -> Result<(), Fault> {
        let saved = state.log.as_ref().map(|log| Saved {
            server: self.server.url.clone(),
            account: log.account(),
            entries: log.entries().to_vec(),
            person: state.person.clone(),
            unsaved: state.unsaved.clone(),
            profile: state.profile.clone(),
            profile_version: state.profile_version,
        });
        Ok(save(&*self.storage, FILE, &saved)?)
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
                name: state.name_of(device.id, &device.record),
                added: now(),
                device_key: None,
                look: device.record.look.clone(),
                system: DevicePlatform::from(device.record.platform).system(),
                from_account: true,
            });
        let devices = others().map(|device| Peer {
            key: device.record.viewer_key.into(),
            name: state.name_of(device.id, &device.record),
            added: now(),
            device_key: Some(device.record.device_key.into()),
            look: None,
            system: None,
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
        state.nothing_to_take_back();
        *state = State {
            era: state.era + 1,
            visit: state.visit,
            is_paused: state.is_paused,
            ..State::default()
        };
        // If this fails, the server says again next time that this device isn't on the account.
        let _ = self.save(state);
        if let Err(fault) = self.trust(state) {
            state.problem = fault.problem();
        }
    }

    /// Something that ends the work, and maybe the account on this device.
    fn fail(&self, era: u64, fault: Fault) {
        let _ = self.change(era, |state| {
            let is_out = fault == Fault::NOT_ON_ACCOUNT;
            let is_expected = is_out && state.is_leaving;
            if is_out || state.phase != AccountPhase::Active {
                // The account may have been made without our hearing of it. The next sign-in finds out.
                let held = std::mem::take(&mut state.held);
                self.forget(state);
                state.held = held;
            }
            state.warn_of(&fault);
            state.problem = fault.problem().filter(|_| !is_expected);
            Ok(())
        });
    }

    /// Nobody will add this device now. It goes on waiting, because its owner may still have the recovery code.
    /// The other device may have added this one before that, only nobody here said that the codes match.
    fn end_request(
        self: &Arc<Self>,
        era: u64,
        id: Id,
        reason: AccountProblem,
    ) -> Result<(), Fault> {
        self.change(era, |state| {
            let is_open = state.joining.as_ref().is_some_and(|mine| mine.id == id);
            if !is_open || state.is_recovering {
                return Ok(());
            }
            self.let_go_of_request(state, Some(reason));
            self.not_wanted(state, id);
            Ok(())
        })
    }

    fn let_go_of_request(&self, state: &mut State, reason: Option<AccountProblem>) {
        if let Some(joining) = state.joining.take() {
            if reason != Some(AccountProblem::Declined) {
                self.decline_later(joining.id);
            }
            // Nor is it shown here as another device that asks.
            state.dismissed.insert(joining.id);
        }
        (state.request_ended, state.end_reason) = (true, reason);
        state.phase = AccountPhase::Waiting { code: None };
    }

    /// Around a question to the owner of this device, so that the app knows when one is on the screen.
    async fn asking<T>(&self, question: impl Future<Output = T>) -> T {
        let note = |now| {
            let mut state = self.lock();
            state.is_owner_asked = now;
            self.publish(&state);
        };
        note(true);
        let answer = question.await;
        note(false);
        answer
    }

    /// The end of something the person asked for. The account stays as it is, unless this device isn't on it any more.
    fn report(&self, era: u64, result: Result<(), Fault>) {
        match result {
            Ok(()) => {}
            Err(Fault::NOT_ON_ACCOUNT) => self.fail(era, Fault::NOT_ON_ACCOUNT),
            Err(fault) => {
                let _ = self.change(era, |state| {
                    state.is_leaving = false;
                    state.warn_of(&fault);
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

    /// The rest of a list, page by page. Every page is checked as it comes. What was already verified is never replaced.
    async fn read_on(&self, era: u64, mut log: AccountLog) -> Result<AccountLog, Fault> {
        let was_on = log.device(self.id).is_some();
        loop {
            let path = match log.entries().len() {
                0 => "entries".into(),
                count => format!("entries?after={}", count - 1),
            };
            let Entries { entries } = self.ask(era, Method::GET, &path, None).await?;
            if entries.is_empty() {
                return Ok(log);
            }
            for entry in entries {
                if log.entries().len() == MOST_ENTRIES {
                    return Err(Fault::UNTRUSTED);
                }
                log.append(entry)?;
                // Even if a later one adds it again. It would know, because it has to ask for that itself.
                if was_on && log.device(self.id).is_none() {
                    return Err(Fault::NOT_ON_ACCOUNT);
                }
            }
        }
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

    /// Sends one entry. When the answer gets lost it finds out whether the entry was saved.
    async fn post(&self, era: u64, entry: &Entry) -> Result<(), Fault> {
        let body = serde_json::to_value(entry).map_err(|_| Fault::server("request"))?;
        let mut lost = 0;
        loop {
            let answer = self
                .ask::<Nothing>(era, Method::POST, "entries", Some(body.clone()))
                .await;
            match answer {
                Ok(_) => return Ok(()),
                Err(fault) if fault.is_unsure() && lost < 3 => {
                    lost += 1;
                    sleep(Duration::from_secs(1)).await;
                }
                Err(fault) if fault.is_refusal(409) && lost > 0 => {
                    let is_ours = self.head(era).await?.previous == entry.hash();
                    return if is_ours { Ok(()) } else { Err(fault) };
                }
                Err(fault) => return Err(fault),
            }
        }
    }

    /// Before sending an entry that makes a new recovery code.
    fn hold(
        &self,
        era: u64,
        sequence: usize,
        entry: &Entry,
        code: RecoveryCode,
    ) -> Result<(), Fault> {
        self.change(era, |state| {
            // The app may be gone before the answer comes. Then the next start knows that nobody saw this code.
            state.unsaved.push(code.key().public().into());
            if state.unsaved.len() > MOST_UNSAVED {
                state.unsaved.remove(0);
            }
            if state.log.is_some() {
                self.save(state)?;
            }
            let entry = entry.clone();
            state.held.push(Held {
                sequence,
                entry,
                code,
            });
            Ok(())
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

    /// `id`: the request that the person saw when they said yes.
    async fn approve(self: &Arc<Self>, era: u64, id: Id) -> Result<(), Fault> {
        let request = self.change(era, |state| {
            state.problem = None;
            let request = state.request.as_ref().filter(|request| request.id == id);
            Ok(request.and_then(|request| {
                let new = request.revealed.as_ref()?;
                Some((new.record.clone(), new.name.clone()))
            }))
        })?;
        let Some((record, device)) = request else {
            return Ok(());
        };
        let change = Change::Add { record: &record };
        let log = self
            .send(
                era,
                change,
                SignReason::AddDevice { device },
                None,
                Some(id),
            )
            .await?;
        self.change(era, |state| {
            state.dismissed.insert(id);
            state.request.take_if(|request| request.id == id);
            self.adopt_newer(state, log)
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
                let new = joins.iter().find(is_open);
                // On the question about the new device it would read like a warning.
                if new.is_some() && state.problem == Some(AccountProblem::OnlyDevice) {
                    state.problem = None;
                }
                state.request = new.map(|join| Request {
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
            Ok(device.map(|device| state.full_name_of(id, &device.record)))
        })?;
        let Some(device) = device else { return Ok(()) };
        let change = Change::Remove { device: id };
        let log = self
            .send(era, change, SignReason::RemoveDevice { device }, None, None)
            .await?;
        self.change(era, |state| self.adopt_newer(state, log))
    }

    async fn new_recovery_code(self: &Arc<Self>, era: u64) -> Result<(), Fault> {
        self.change(era, |state| {
            state.problem = None;
            Ok(())
        })?;
        let code = new_code()?;
        let recovery_key = &code.key().public();
        let change = Change::Recovery { recovery_key };
        let log = self
            .send(era, change, SignReason::NewRecoveryCode, Some(&code), None)
            .await?;
        self.change(era, |state| self.adopt_newer(state, log))
    }

    async fn sign_out(self: &Arc<Self>, era: u64) -> Result<(), Fault> {
        let is_out = self.change(era, |state| {
            state.problem = None;
            state.is_leaving = true;
            if state.log.is_none() {
                self.forget(state);
            }
            Ok(state.log.is_none())
        })?;
        if is_out {
            return Ok(());
        }
        match self
            .send(
                era,
                Change::Remove { device: self.id },
                SignReason::Unattended,
                None,
                None,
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
            state.is_leaving = true;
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

    async fn sign_ins(&self, era: u64) -> Result<Vec<AccountSignIn>, Fault> {
        let is_on = self.change(era, |state| {
            // Nobody did anything, a page was only opened. So only what this look can find out again goes.
            state.problem.take_if(|problem| {
                matches!(
                    problem,
                    AccountProblem::Offline | AccountProblem::Busy | AccountProblem::Server { .. }
                )
            });
            Ok(state.log.is_some())
        })?;
        if !is_on {
            return Ok(vec![]);
        }
        let ways = match self.ask::<SignIns>(era, Method::GET, "signins", None).await {
            // An older server.
            Err(fault) if fault.is_refusal(404) => return Ok(vec![]),
            reply => reply?.sign_ins,
        };
        let ways = ways.into_iter().filter(|way| is_provider(&way.provider));
        Ok(ways
            .take(MOST_SIGN_INS)
            .map(|Way { provider, made }| AccountSignIn { provider, made })
            .collect())
    }

    async fn take_off_sign_in(&self, era: u64, provider: &str) -> Result<(), Fault> {
        let account = self.change(era, |state| {
            state.problem = None;
            (state.log.as_ref().map(AccountLog::account)).ok_or(Fault::Cancelled)
        })?;
        // It becomes part of an address.
        if !is_provider(provider) {
            return Err(Fault::server("provider"));
        }
        let nonce = self.challenge().await?;
        let message = take_off_message(&self.server.host, &nonce, account, provider);
        let reason = SignReason::TakeOffSignIn {
            provider: provider.into(),
        };
        let signature = sign(&self.viewer_key, message, reason).await?;
        let body = json!({ "nonce": text(nonce), "signature": text(signature) });
        let path = format!("signins/{provider}");
        match self
            .ask::<Nothing>(era, Method::DELETE, &path, Some(body))
            .await
        {
            Ok(_) => Ok(()),
            // Another device was quicker.
            Err(Fault::Refused { status: 404, code }) if code == "noSignIn" => Ok(()),
            // The owner isn't asked again for something that is done.
            Err(fault) if fault.is_unsure() => match self.sign_ins(era).await {
                Ok(ways) if !ways.is_empty() && ways.iter().all(|way| way.provider != provider) => {
                    Ok(())
                }
                _ => Err(fault),
            },
            Err(fault) => Err(fault),
        }
    }

    /// Signs one change and sends it. If another device was quicker, signs once more on top of its change. Returns the new
    /// list. `code`: the recovery code this change makes the current one. `join`: the request it answers. The other side may take that
    /// back while the owner here is asked, and then nothing is sent.
    async fn send(
        self: &Arc<Self>,
        era: u64,
        change: Change<'_>,
        reason: SignReason,
        code: Option<&RecoveryCode>,
        join: Option<Id>,
    ) -> Result<AccountLog, Fault> {
        let mut sent: Vec<Entry> = vec![];
        loop {
            self.fetch_entries(era).await?;
            let mut log = self.log(era)?;
            // It was saved after all, and then someone else was quicker with the next one.
            if log.entries().iter().any(|entry| sent.contains(entry)) {
                return Ok(log);
            }
            // It has just left by itself, and that is all its owner wanted.
            if matches!(change, Change::Remove { device } if log.device(device).is_none()) {
                return Ok(log);
            }
            // Nothing could open an empty list again, except a recovery code that may never have been saved. Asked on every try,
            // because the others may leave at the same time.
            if matches!(change, Change::Remove { .. }) && log.devices().len() == 1 {
                return Err(Fault::Problem(AccountProblem::OnlyDevice));
            }
            let body = log.write(&change, now());
            // Only this device's own removal is signed without a person.
            let entry = match reason {
                SignReason::Unattended => self.device_entry(body).await?,
                _ => self.viewer_entry(body, reason.clone()).await?,
            };
            if let Some(code) = code {
                self.hold(era, log.entries().len(), &entry, code.clone())?;
            }
            log.append(entry.clone())?;
            if let Some(join) = join {
                // In one step with the look at the request, so that no "no" fits in between.
                self.change(era, |state| {
                    let is_wanted = state.request.as_ref().is_some_and(|now| now.id == join);
                    state.is_sending = is_wanted;
                    is_wanted.then_some(()).ok_or(Fault::Cancelled)
                })?;
            }
            match self.post(era, &entry).await {
                Err(fault) if fault.is_refusal(409) && sent.len() < 2 => {
                    sent.push(entry);
                    // It isn't there, and the owner is asked again.
                    self.change(era, |state| {
                        state.is_sending = false;
                        Ok(())
                    })?;
                }
                // Not on the list, says someone. Make sure, because that ends the account here.
                Err(fault) if fault.is_refusal(403) => {
                    self.check_standing(era).await?;
                    return Err(fault);
                }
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
}

fn is_provider(name: &str) -> bool {
    (1..=16).contains(&name.len()) && name.bytes().all(|byte| byte.is_ascii_lowercase())
}

impl State {
    /// Where the current code is among the unsaved ones.
    fn unsaved_code(&self) -> Option<usize> {
        let current = self.log.as_ref()?.recovery_key()?;
        self.unsaved.iter().position(|key| key[..] == current[..])
    }

    /// Only on the account: anywhere else nothing goes on with that list.
    fn warn_of(&mut self, fault: &Fault) {
        if self.phase == AccountPhase::Active
            && let Fault::Problem(
                problem @ (AccountProblem::UntrustedList | AccountProblem::NeedsUpdate),
            ) = fault
        {
            self.warning = Some(problem.clone());
        }
    }

    /// This device is on the list, or no longer signed in.
    fn nothing_to_take_back(&mut self) {
        // The old keys stay known there, also when the person asks once more to be added.
        self.was_listed |= self.wants_new_keys;
        (self.refused, self.may_be_listed, self.wants_new_keys) = (None, false, false);
        if let Some(going_on) = self.taking_back.take() {
            going_on.abort();
        }
    }

    fn disconnect(&mut self) {
        self.visit += 1;
        self.connection = None;
        self.is_connected = false;
    }
}

// MARK: Small things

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

/// What the ID token says about the person, to show who is signed in. For the eye only; the server decides who it is.
#[derive(Default, Deserialize)]
struct Claims {
    email: Option<String>,
    sub: Option<String>,
    name: Option<String>,
    picture: Option<String>,
}

impl Claims {
    fn read(id_token: &str) -> Self {
        // The test provider's isn't signed.
        if let Ok(claims) = serde_json::from_str(id_token) {
            return claims;
        }
        let payload = id_token.split('.').nth(1).unwrap_or_default();
        let payload = BASE64_URL_SAFE_NO_PAD.decode(payload.trim_end_matches('='));
        let claims = payload
            .ok()
            .and_then(|json| serde_json::from_slice(&json).ok());
        // Without an email there is nothing in it that a person would know.
        Self {
            sub: None,
            ..claims.unwrap_or_default()
        }
    }

    fn person(&self) -> Option<String> {
        let name = self.email.as_ref().or(self.sub.as_ref())?;
        Some(name.chars().take(100).collect())
    }
}
