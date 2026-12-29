//! What an app sees of the account, and what it can do.

use std::{
    sync::{
        Arc, Mutex,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};

use hyper::Method;
use serde_json::{Value, json};
use tiptop_account::{AccountLog, Id, Key, Platform, Record, RecoveryCode};
use tokio::{
    runtime::Handle,
    sync::{Notify, Semaphore, watch},
    task::AbortHandle,
};

use super::{
    CALLS, FILE, Fault, Inner, JOIN_LIFE, RelayStream, Saved, Server, State, server, text,
    wire::Nothing,
};
use crate::{
    error::{Error, PlatformError},
    keys::SigningKey,
    peers::{HostSystem, PeerStore, Storage, device_name, load},
};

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
    /// What the owner calls it, on all their devices.
    pub name: String,
    /// What it calls itself, which is signed. Show it too where it matters which device is meant, such as before removing one.
    pub own_name: String,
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
    /// The others have left, maybe just now. This one can only go together with the account, and that is its owner's choice.
    #[error("this is the only device on the account")]
    OnlyDevice,
    /// Only as an `end_reason`: this is the only device on the list, but with a viewer key that it no longer has, or it isn't known that the
    /// account is the person's. Nobody can add it, so `ask_again` doesn't help. Show the page for the recovery code, and the link of
    /// `can_start_own` where that is set.
    #[error("only the recovery code helps now")]
    NeedsRecoveryCode,
    #[error("too many tries; wait a minute")]
    Busy,
    #[error("can't reach the server")]
    Offline,
    #[error("this server doesn't pass on what Apple says")]
    NoAppleHere,
    /// The server takes no new people. Trying again doesn't help, but another way to sign in may.
    #[error("nobody has an account here with this sign-in")]
    NoAccountHere,
    /// The person signed in with the one that started the account. It can neither leave it nor be taken off.
    #[error("this sign-in made the account and stays with it")]
    MadeAccount,
    /// After `start_own`: the server didn't do it, and nothing has changed.
    #[error("starting an own account didn't work")]
    SameAccount,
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
    /// This device still waits, but nobody can add it any more. The recovery code still works, and `ask_again` makes a new request.
    pub request_ended: bool,
    /// `Declined`, `Expired` or `NeedsRecoveryCode`. Not a `problem`, because it stays true whatever goes wrong afterwards. `None` with `request_ended`:
    /// this device took it back itself.
    pub end_reason: Option<AccountProblem>,
    /// This device asks its owner something right now. Leaving can wait until they answered.
    pub is_owner_asked: bool,
    /// Five groups of five characters. Set once, right after it is made, until `recovery_code_saved`. Never write it anywhere.
    pub recovery_code: Option<Vec<String>>,
    /// The person may never have seen the current code, and it can't be shown any more: offer `new_recovery_code`.
    pub is_recovery_code_unsaved: bool,
    /// Who signed in, as the provider named them. Kept on this device only.
    pub person: Option<String>,
    /// The owner's name and picture, the same on all their devices. The picture is a small JPEG from the server: check its size
    /// before decoding it.
    pub name: Option<String>,
    pub photo: Option<Vec<u8>>,
    pub is_connected: bool,
    /// When the list was last checked, in milliseconds since 1970.
    pub last_checked: Option<i64>,
    pub problem: Option<AccountProblem>,
    /// The person here has said that the codes are the same. Now the other device has to say yes.
    #[cfg_attr(feature = "uniffi", uniffi(default = false))]
    pub has_agreed: bool,
    /// After a request ended: it isn't known yet that this device is off the account's list. It goes on trying. Say that it wasn't
    /// added only with `request_ended` and without this.
    #[cfg_attr(feature = "uniffi", uniffi(default = false))]
    pub may_be_listed: bool,
    /// `approve` runs, from the yes to its end. A no may come too late then, so don't offer it.
    #[cfg_attr(feature = "uniffi", uniffi(default = false))]
    pub is_adding: bool,
    /// While this device waits: the person may say that this isn't their account, and `start_own`.
    #[cfg_attr(feature = "uniffi", uniffi(default = false))]
    pub can_start_own: bool,
    /// After `start_own`: the other account had added this device. It is off again, or the only one left there. That account knows its
    /// keys and could add them again, so they have to go. Nothing happens by itself, and this stays for as long as the person thinks about it.
    /// If anything was paired by hand, say first that it has to be paired again, and let them stop: a dishonest server could cause this.
    /// They may go back, and `ask_again` works as ever. `can_start_own` is false meanwhile, so show the link for either of the two.
    ///
    /// After their yes: `pause` this service and never `resume` it, or it could overwrite what the new one saved. Then `forget_pairings`,
    /// delete both keys, make new ones and a new `AccountService`, and call `start_own_as_new` with this, never `sign_in`. The old keys must
    /// be gone for good before the new ones are used, also when the app is closed in the middle.
    #[cfg_attr(feature = "uniffi", uniffi(default = None))]
    pub needs_new_keys: Option<String>,
    /// On the account: when the last look at the server began that got all the way through, in milliseconds since 1970, also over the
    /// requests. `last_checked` says that only of the list. After a tap on a notification, call `look_again` and decide once, at the first
    /// look that counts: at or after the tap. Not again later, because after a "no" `request` is empty for a moment although another one waits.
    #[cfg_attr(feature = "uniffi", uniffi(default = None))]
    pub last_looked: Option<i64>,
    /// Another number once this device has left the account, also when it comes back to the same one. The server forgets the address of
    /// `set_push` then. Only for as long as the app runs: each start begins anew.
    #[cfg_attr(feature = "uniffi", uniffi(default = 0))]
    pub stay: u64,
    /// `apple` or `google`: ask the person whether they already use Tiptop on another device, signed in with that. Show nothing else
    /// meanwhile, and never say that an account was found. `phase` is `Working`, and `sign_in` has returned. Then `answer_same_address`,
    /// only when they press Yes or No. Stays until the result is there. With the `problem` `Offline` their answer wasn't sent, and they can
    /// press again. `cancel_joining` works all the time: they are signed out, as after a restart, and nothing is sent any more.
    #[cfg_attr(feature = "uniffi", uniffi(default = None))]
    pub same_address: Option<String>,
}

/// What became of `set_push` or `unset_push`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum PushAnswer {
    Yes,
    /// This server can't notify such a device. The app has to tell its owner itself.
    NotHere,
    /// Not known, or refused. The server may have done it all the same when only the answer got lost.
    Failed,
}

/// One way to sign in to the account. Only the server's word.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct AccountSignIn {
    /// `apple`, `google`, or `test`.
    pub provider: String,
    /// It made the account, so it can't be taken off.
    pub made: bool,
}

/// How the app asks Apple or Google who this is.
#[cfg_attr(feature = "uniffi", uniffi::export(foreign))]
#[async_trait::async_trait]
pub trait IdTokens: Send + Sync {
    /// Returns the ID token made for `nonce`: its `nonce` claim must be exactly this text.
    /// `Cancelled` when the person changed their mind.
    async fn ask(&self, nonce: String) -> Result<String, PlatformError>;
}

/// How the browser finds the way back to this app.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum AppleWay {
    /// An App Link.
    Android,
    /// The app already listens on this port of 127.0.0.1.
    Windows {
        port: u16,
    },
    Linux {
        port: u16,
    },
}

/// The person's own browser, for signing in with Apple where there is no button of Apple's.
#[cfg_attr(feature = "uniffi", uniffi::export(foreign))]
#[async_trait::async_trait]
pub trait AppleBrowser: Send + Sync {
    /// Opens `page` and waits until the browser comes back with this `state`. Returns the address that led back, or its end from `/` on.
    /// Any program can send an address, so it ignores all others, also a "no" without that `state`, and goes on waiting. See [`is_apple_answer`].
    /// `Cancelled` when the person changed their mind.
    async fn ask(&self, page: String, state: String) -> Result<String, PlatformError>;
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
            && let Some(listed) = log.device(id)
        {
            if listed.record.viewer_key == viewer_public {
                state.account = Some(saved.account);
                state.person = saved.person;
                state.unsaved = saved.unsaved;
                state.profile = saved.profile;
                state.profile_version = saved.profile_version;
                state.log = Some(log);
                state.phase = AccountPhase::Active;
            } else {
                // Its viewer key was made anew, such as after Windows Hello was set up again. With that one it can neither open the
                // others nor sign for them, so it has to be added again. The file stays, in case the old key comes back.
                state.problem = Some(AccountProblem::NotOnAccount);
            }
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
            join_life: AtomicU64::new(JOIN_LIFE.as_millis() as u64),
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

    /// Only for tests: how long a request may be answered, for this device.
    #[doc(hidden)]
    pub fn set_join_life(&self, life: Duration) {
        let life = u64::try_from(life.as_millis()).unwrap_or(u64::MAX);
        self.0.join_life.store(life, Ordering::Relaxed);
    }

    /// Runs it to the end, even when nobody waits for the answer any more: half a sign-in helps no one.
    async fn finish<T: Send + 'static>(
        &self,
        work: impl Future<Output = T> + Send + 'static,
    ) -> Option<T> {
        self.0.runtime.spawn(work).await.ok()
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

    /// Looks at the server now, on the connection there is, or tries to when there is none. A look that runs already is followed by another
    /// one. `last_looked` says when it got through, also when nothing is new. Nothing happens while paused or signed out.
    pub fn look_again(&self) {
        self.0.wake.notify_one();
    }

    /// Where Google reaches this device: the Firebase installation ID. Only while this device is on the account. Never shows a `problem`,
    /// because nobody pressed a button.
    /// Wait for the answer before calling this or `unset_push` again: two at once may arrive in the wrong order, and cancelling the call
    /// here doesn't stop it. To turn it off, call `unset_push` whatever the answer was.
    pub async fn set_push(&self, address: String) -> PushAnswer {
        let body = json!({ "service": "google", "address": text(address) });
        self.push(Method::PUT, Some(body)).await
    }

    /// Takes the address back. Never shows a `problem` either.
    pub async fn unset_push(&self) -> PushAnswer {
        self.push(Method::DELETE, None).await
    }

    /// `provider`: `apple`, `google`, or `test` on a development server. Asks for the biometric if this is the first device.
    pub async fn sign_in(&self, provider: String, tokens: Arc<dyn IdTokens>) {
        self.sign_in_with(Asking::Tokens { provider, tokens }, None)
            .await;
    }

    /// Apple in the person's browser, by way of our server. `NoAppleHere` before the browser opens if the server doesn't do this.
    pub async fn sign_in_with_apple(&self, way: AppleWay, browser: Arc<dyn AppleBrowser>) {
        self.sign_in_with(Asking::Apple { way, browser }, None)
            .await;
    }

    /// The person's answer while `same_address` asks. Yes: this device waits to be added there. No: it gets an account of its own. Goes on
    /// like `sign_in`, without another look at Apple's or Google's page. While one answer is on its way, another press does nothing. When
    /// it comes too late, or nobody knows whether it arrived, they are signed out, and the next time they may be asked again.
    pub async fn answer_same_address(&self, waits: bool) {
        let inner = self.0.clone();
        // At once, so that of two presses the first one counts.
        let (era, body) = {
            let mut state = inner.lock();
            let question = state.question.as_mut();
            let Some(question) = question.filter(|question| !question.is_answered) else {
                return;
            };
            question.is_answered = true;
            let body = question.body.clone();
            state.problem = None;
            inner.publish(&state);
            (state.era, body)
        };
        self.finish(async move {
            if let Err(fault) = inner.answer(era, body, waits).await {
                inner.fail(era, fault);
            }
        })
        .await;
    }

    /// "Not your account? Start your own", while `can_start_own`. The person signs in once more. The request to the other account ends at
    /// once, as after `refuse`, also when they change their mind in the middle. Then goes on like `sign_in`: with an account of their own.
    /// `SignedOut` with a problem: the answer got lost, and they have to sign in again.
    pub async fn start_own(&self, provider: String, tokens: Arc<dyn IdTokens>) {
        (self.start_own_with(Asking::Tokens { provider, tokens })).await;
    }

    /// The same by way of `sign_in_with_apple`.
    pub async fn start_own_with_apple(&self, way: AppleWay, browser: Arc<dyn AppleBrowser>) {
        (self.start_own_with(Asking::Apple { way, browser })).await;
    }

    /// The second half of `start_own`, when `needs_new_keys` asked for it. `not_mine`: what it said. Signs in from `SignedOut`, but never
    /// to that account. When it didn't work, call it again.
    pub async fn start_own_as_new(
        &self,
        not_mine: String,
        provider: String,
        tokens: Arc<dyn IdTokens>,
    ) {
        if let Ok(account) = not_mine.parse() {
            let asking = Asking::Tokens { provider, tokens };
            self.sign_in_with(asking, Some(account)).await;
        }
    }

    /// The same by way of `sign_in_with_apple`.
    pub async fn start_own_as_new_with_apple(
        &self,
        not_mine: String,
        way: AppleWay,
        browser: Arc<dyn AppleBrowser>,
    ) {
        if let Ok(account) = not_mine.parse() {
            self.sign_in_with(Asking::Apple { way, browser }, Some(account))
                .await;
        }
    }

    /// The ways to sign in to this account. Ask each time they are shown. Empty when the server is older and can't say. `None` when it didn't work: see `problem`.
    pub async fn sign_ins(&self) -> Option<Vec<AccountSignIn>> {
        let inner = self.0.clone();
        let work = async move {
            let era = inner.era();
            match inner.sign_ins(era).await {
                Ok(found) => Some(found),
                Err(fault) => {
                    inner.report(era, Err(fault));
                    None
                }
            }
        };
        self.finish(work).await.flatten()
    }

    /// Nobody gets to this account by that sign-in any more. The devices stay. Asks for the biometric. Returns whether it is off.
    pub async fn take_off_sign_in(&self, provider: String) -> bool {
        let inner = self.0.clone();
        let work = async move {
            let _turn = inner.turn.lock().await;
            let era = inner.era();
            let result = inner.take_off_sign_in(era, &provider).await;
            let is_off = result.is_ok();
            inner.report(era, result);
            is_off
        };
        self.finish(work).await.unwrap_or(false)
    }

    /// The person says the other device shows the same code. Without this, a dishonest server could hand us a made-up list.
    /// Asks for the biometric. Returns false when it didn't come to that, so that they can try again.
    pub async fn codes_match(&self) -> bool {
        let inner = self.0.clone();
        let work = async move {
            let _turn = inner.turn.lock().await;
            let era = inner.era();
            let result = inner.codes_match(era).await;
            let has_agreed = matches!(result, Ok(true));
            inner.report(era, result.map(|_| ()));
            has_agreed
        };
        self.finish(work).await.unwrap_or(false)
    }

    /// Every other device is lost: the code makes this the only one on the account. Asks for the biometric.
    pub async fn recover(&self, code: String) {
        let inner = self.0.clone();
        self.finish(async move {
            let _turn = inner.turn.lock().await;
            let era = inner.era();
            let recovers = |now| {
                let _ = inner.change(era, |state| {
                    state.is_recovering = now;
                    Ok(())
                });
            };
            recovers(true);
            // This looks after the list by itself.
            inner.stop_taking_back().await;
            let result = inner.recover(era, &code).await;
            recovers(false);
            inner.report(era, result);
            let _ = inner.change(era, |state| {
                inner.take_back(state);
                Ok(())
            });
            // Whatever came meanwhile and didn't count.
            inner.wake.notify_one();
        })
        .await;
    }

    /// The person here says no to this request: the codes differ, or they changed their mind. Only the request ends. This device stays
    /// signed in, and can ask again or use the recovery code.
    pub fn refuse(&self) {
        let mut state = self.0.lock();
        self.0.refuse(&mut state);
        self.0.publish(&state);
    }

    /// A new request with a new code, after the last one ended. Nobody has to sign in again for it. Asks for the biometric only if
    /// all other devices have left meanwhile.
    pub async fn ask_again(&self) {
        let inner = self.0.clone();
        self.finish(async move {
            let era = {
                let mut state = inner.lock();
                if !state.can_ask_again() || state.is_asking_again {
                    return;
                }
                state.is_asking_again = true;
                state.problem = None;
                inner.publish(&state);
                state.era
            };
            let _turn = inner.turn.lock().await;
            let result = inner.ask_again(era).await;
            inner.report(era, result);
            let _ = inner.change(era, |state| {
                state.is_asking_again = false;
                // It didn't come to a new request, so the old one still has to be taken back.
                inner.take_back(state);
                Ok(())
            });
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

    /// The person here says both codes match. Asks for the biometric. Sends nothing if the other side took its request back until then.
    pub async fn approve(&self) {
        let inner = self.0.clone();
        self.finish(async move {
            let (era, id) = {
                let mut state = inner.lock();
                let request = state.request.as_ref();
                let Some(id) = request
                    .filter(|new| new.revealed.is_some())
                    .map(|new| new.id)
                else {
                    return;
                };
                state.is_adding = true;
                inner.publish(&state);
                (state.era, id)
            };
            let _turn = inner.turn.lock().await;
            let result = inner.approve(era, id).await;
            inner.report(era, result);
            let _ = inner.change(era, |state| {
                (state.is_adding, state.is_sending) = (false, false);
                Ok(())
            });
        })
        .await;
    }

    /// No to the request that the person saw, by its id. Does nothing when that one is over, or once the yes to it is on its way: see
    /// `is_adding`. The next one that waits comes by itself.
    pub fn decline(&self, request: String) {
        let mut state = self.0.lock();
        let shown = state.request.as_ref().map(|request| request.id);
        let Some(id) = shown.filter(|id| id.to_string() == request && !state.is_sending) else {
            return;
        };
        state.request = None;
        state.dismissed.insert(id);
        self.0.decline_later(id);
        // Another one may wait, and the no may not get through.
        self.0.wake.notify_one();
        self.0.publish(&state);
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

    /// The owner's own name, on all their devices. An empty one takes it away.
    pub async fn set_name(&self, name: String) {
        let inner = self.0.clone();
        self.finish(async move {
            let era = inner.era();
            let result = inner.rename(era, &name).await;
            inner.report(era, result);
        })
        .await;
    }

    /// The owner's picture: a square JPEG of 256 pixels, at most 64 KiB, made anew by the app so that nothing else is in the file.
    /// `None` takes it away.
    pub async fn set_photo(&self, photo: Option<Vec<u8>>) {
        let inner = self.0.clone();
        self.finish(async move {
            let era = inner.era();
            let result = inner.set_photo(era, photo).await;
            inner.report(era, result);
        })
        .await;
    }

    /// Changes what the owner's devices call it, everywhere. An empty name gives it back its own.
    pub async fn rename_device(&self, device: String, name: String) {
        let Ok(id) = device.parse::<Id>() else { return };
        let inner = self.0.clone();
        self.finish(async move {
            let era = inner.era();
            let result = inner.rename_device(era, id, &name).await;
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
        if let Some(at) = state.unsaved_code() {
            state.unsaved.drain(..=at);
        }
        // If this fails, the app merely asks again after a restart.
        let _ = self.0.save(&state);
        self.0.publish(&state);
    }

    /// The person read it.
    pub fn problem_seen(&self) {
        let mut state = self.0.lock();
        (state.problem, state.warning) = (None, None);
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
        let mut state = self.0.lock();
        state.disconnect();
        state.nothing_to_take_back();
        self.1.abort();
    }
}

impl DevicePlatform {
    /// Phones only open other devices.
    pub fn can_be_opened(self) -> bool {
        self.system().is_some()
    }

    pub(super) fn system(self) -> Option<HostSystem> {
        match self {
            Self::Mac => Some(HostSystem::Mac),
            Self::Windows => Some(HostSystem::Windows),
            Self::Linux => Some(HostSystem::Linux),
            Self::Ios | Self::Android => None,
        }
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

/// Whether this address, or its end from `/` on, answers the sign-in with this `state`: with a yes or a no.
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn is_apple_answer(address: String, state: String) -> bool {
    tiptop_account::pickup_code(&address, &state).is_ok()
}

/// Whom to ask who the person is.
pub(super) enum Asking {
    Tokens {
        provider: String,
        tokens: Arc<dyn IdTokens>,
    },
    Apple {
        way: AppleWay,
        browser: Arc<dyn AppleBrowser>,
    },
}

impl AccountService {
    /// Nothing of what went wrong is passed on: the address must not end up in an error or a log.
    async fn push(&self, method: Method, body: Option<Value>) -> PushAnswer {
        let inner = self.0.clone();
        let era = inner.era();
        let work = async move {
            let is_active = inner.change(era, |state| Ok(state.phase == AccountPhase::Active));
            if is_active != Ok(true) {
                return PushAnswer::Failed;
            }
            match inner.ask::<Nothing>(era, method, "push", body).await {
                Ok(_) => PushAnswer::Yes,
                Err(fault) if fault.is_refusal(404) => PushAnswer::NotHere,
                Err(_) => PushAnswer::Failed,
            }
        };
        self.finish(work).await.unwrap_or(PushAnswer::Failed)
    }

    async fn sign_in_with(&self, asking: Asking, instead_of: Option<Id>) {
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
            if let Err(fault) = inner.sign_in(era, &asking, instead_of).await {
                inner.fail(era, fault);
            }
        })
        .await;
    }

    async fn start_own_with(&self, asking: Asking) {
        let inner = self.0.clone();
        self.finish(async move {
            let era = {
                let mut state = inner.lock();
                if !state.can_start_own || state.is_starting_own || state.wants_new_keys {
                    return;
                }
                state.is_starting_own = true;
                // Their "no" counts from here on, before anything that takes time or can fail.
                if !state.is_recovering {
                    inner.let_go_for_good(&mut state);
                    inner.publish(&state);
                }
                state.era
            };
            let _turn = inner.turn.lock().await;
            let result = inner.start_own(era, &asking).await;
            inner.report(era, result);
            let _ = inner.change(era, |state| {
                state.is_starting_own = false;
                // It may still be on the list there.
                inner.take_back(state);
                Ok(())
            });
        })
        .await;
    }
}
