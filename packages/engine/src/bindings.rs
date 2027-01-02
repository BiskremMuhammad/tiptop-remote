//! The small interface apps in other languages see, through UniFFI. Everything it does lives in the rest of the crate.
//!
//! The simple types and the traits the app implements (`SigningKey`, `Storage`, `ViewerPrompts`, `SessionEvents`) are
//! exported where they are defined. A C interface would be a second module like this one.
//!
//! `generate-kotlin.sh` writes the Kotlin side. In short:
//!
//! ```kotlin
//! val tiptop = Tiptop("Pixel", viewerKey, deviceKey, storage)
//! val session = tiptop.openHost(host.key, address, PORT, prompts, events) // suspends; cancelling it cancels the opening
//!
//! // On the decoder's own thread:
//! while (true) {
//!     val picture = session.nextPicture() ?: break
//!     picture.format?.let { decoder.configure(it) }        // csd-0, width, height
//!     val index = codec.dequeueInputBuffer(-1)
//!     codec.getInputBuffer(index)!!.put(session.readPicture()!!)
//!     codec.queueInputBuffer(index, 0, picture.size.toInt(), time, 0)
//! }
//! session.shown()                                         // once the first one is on the screen, or the session ends
//! ```
//!
//! The owner's account, so that devices find each other without pairing:
//!
//! ```kotlin
//! val account = tiptop.account("https://api.example.com", DevicePlatform.ANDROID, null, "0.26.1229", 1061u, events) // events.changed(): read account.state()
//! account.start()                                     // pause() and resume() with the app
//! account.signIn("google", tokens)                    // tokens.ask(nonce) gets an ID token from Google
//! // state().phase is now Active on the first device. On any other it is Waiting: show its code next to the other device's, then
//! account.codesMatch()  // suspends, and asks for the biometric
//! // On a device that is on the account, state().request appears. Then
//! account.look(request.id)                            // state().request gets a name and a code
//! account.approve()                                   // after the person compared the codes
//! // Not their account? While state().canStartOwn:
//! account.startOwn("google", tokens)                  // they sign in once more, and state().phase goes on as after signIn
//! // Then state().needsNewKeys may name the other account: tiptop.forgetPairings(), delete both keys, make a new Tiptop with new ones, and on its account
//! account.startOwnAsNew(notMine, "google", tokens)
//! // On the account, account.signIns() lists the ways to sign in to it. One that didn't make it can go:
//! account.takeOffSignIn("google")                     // suspends, and asks for the biometric
//! ```
//!
//! The wallpapers of the owner's computers, for their pictures:
//!
//! ```kotlin
//! val wallpapers = tiptop.wallpapers(events)          // events.changed(): read wallpapers.wallpaper(host.id()) again
//! wallpapers.setNear(found)                           // after every change of what is on this network
//! wallpapers.setInUse(true)                           // only in front, and only once the app lock was opened. Until then it never asks
//! ```

use std::{
    collections::HashMap,
    path::PathBuf,
    sync::{
        Arc, LazyLock, Mutex, MutexGuard, PoisonError, Weak,
        atomic::{AtomicBool, Ordering},
    },
};

use tokio::runtime::{Builder, Handle, Runtime};

#[cfg(not(windows))]
use crate::FileContent;
use crate::{
    AccountEvents, AccountPhase, AccountService, AccountSetup, Busy, DevicePlatform, Error, H264,
    HEVC, HostPlatform, HostSession, HostSetup, Hosting, KeptWallpaper, Met, Newest, OPEN_TIMEOUT,
    Outgoing, Peer, PeerStore, Picked, Picture, PinChange, PinStore, PlatformError, RELAY,
    RelayStream, SessionEvents, SigningKey, Storage, Verdict, ViewerAuthenticator, ViewerPrompts,
    ViewerSession, WallpaperNews, WallpaperRounds, WallpaperStore, WallpaperVisitor, WallpaperWays,
    message::{Button, DenialReason, Key, Scroll},
    newest, reach, remove_leftovers, tcp,
};

/// Lives as long as the app. Two threads, so that a slow callback can't hold up the network.
static RUNTIME: LazyLock<Result<Runtime, String>> = LazyLock::new(|| {
    Builder::new_multi_thread()
        .worker_threads(2)
        .thread_name("tiptop")
        .enable_all()
        .build()
        .map_err(|error| error.to_string())
});

pub(crate) fn runtime() -> Result<&'static Handle, Error> {
    RUNTIME
        .as_ref()
        .map(Runtime::handle)
        .map_err(|why| Error::Platform { why: why.clone() })
}

/// Runs work on the runtime from whichever thread the app waits on. If the app stops waiting, the work is cancelled.
async fn run<T: Send + 'static>(
    work: impl Future<Output = Result<T, Error>> + Send + 'static,
) -> Result<T, Error> {
    struct CancelOnDrop(tokio::task::AbortHandle);
    impl Drop for CancelOnDrop {
        fn drop(&mut self) {
            self.0.abort();
        }
    }
    let task = runtime()?.spawn(work);
    let _cancel = CancelOnDrop(task.abort_handle());
    task.await.unwrap_or_else(|error| {
        Err(Error::Platform {
            why: error.to_string(),
        })
    })
}

/// Work that waits for the person or the disk, away from the threads the network needs.
#[cfg(windows)]
pub(crate) async fn blocking<T: Send + 'static>(
    work: impl FnOnce() -> Result<T, Error> + Send + 'static,
) -> Result<T, Error> {
    run(async move {
        tokio::task::spawn_blocking(work)
            .await
            .map_err(|error| Error::Platform {
                why: error.to_string(),
            })?
    })
    .await
}

/// The newest version of the app for this system, as our website says. It learns nothing about this device. It takes up to ten
/// seconds. Whatever isn't `Known` says nothing about whether this one is up to date.
#[uniffi::export]
pub async fn newest_version(platform: DevicePlatform) -> Newest {
    run(async move { Ok(newest(platform).await) })
        .await
        .unwrap_or(Newest::Unclear)
}

/// Brings a weekly note to the account server at `server`, as `packages/protocol/NOTE.md` has it. Once, and whatever becomes of
/// it, nobody hears. Call it only after the person's yes, and after the note was marked as sent.
#[uniffi::export]
pub async fn send_note(server: String, note: String) {
    let _ = run(async move {
        crate::note::send(&server, note).await;
        Ok(())
    })
    .await;
}

/// This device. Make one and keep it.
#[derive(uniffi::Object)]
pub struct Tiptop {
    pub(crate) name: String,
    key: Arc<dyn SigningKey>,
    pub(crate) device_key: Arc<dyn SigningKey>,
    storage: Arc<dyn Storage>,
    hosts: Arc<PeerStore>,
    devices: Arc<PeerStore>,
    pin: Arc<PinStore>,
    codecs: Mutex<Vec<String>>,
    pub(crate) inbox: Arc<Mutex<Option<PathBuf>>>,
    link: Arc<Link>,
}

/// Between the account and whatever lets others open this device. Either may come first.
#[derive(Default)]
struct Link {
    /// The one the app holds.
    account: Mutex<Weak<AccountService>>,
    is_hosting: AtomicBool,
    door: Mutex<Option<Arc<Door>>>,
    /// The ones the app holds, if it shows wallpapers.
    wallpapers: Mutex<Weak<Wallpapers>>,
}

/// Gets devices that come through the relay.
type Door = dyn Fn(RelayStream) + Send + Sync;

impl Link {
    fn account(&self) -> MutexGuard<'_, Weak<AccountService>> {
        self.account.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn set_hosting(&self, on: bool) {
        let account = self.account();
        self.is_hosting.store(on, Ordering::SeqCst);
        if let Some(account) = account.upgrade() {
            account.set_hosting(on);
        }
    }

    fn wallpapers(&self) -> Option<Arc<Wallpapers>> {
        let current = self.wallpapers.lock();
        current.unwrap_or_else(PoisonError::into_inner).upgrade()
    }

    fn door(&self) -> MutexGuard<'_, Option<Arc<Door>>> {
        self.door.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// Tells the wallpapers before the app.
struct AccountNews {
    link: Weak<Link>,
    events: Arc<dyn AccountEvents>,
    /// Also from before the app started: the first news may be that this device is out.
    was_active: AtomicBool,
}

fn is_active(account: &AccountService) -> bool {
    matches!(account.state().phase, AccountPhase::Active)
}

impl AccountEvents for AccountNews {
    fn changed(&self) -> Result<(), PlatformError> {
        if let Some(link) = self.link.upgrade() {
            let account = link.account().upgrade();
            let is_active = account.is_some_and(|account| is_active(&account));
            let wallpapers = link.wallpapers();
            if is_active {
                self.was_active.store(true, Ordering::SeqCst);
            }
            if let Some(wallpapers) = wallpapers {
                // Stays set until there is somebody to tell.
                if !is_active && self.was_active.swap(false, Ordering::SeqCst) {
                    wallpapers.rounds.signed_out();
                }
                // A computer may have come online.
                wallpapers.rounds.look();
            }
        }
        self.events.changed()
    }
}

/// Tells the account before the system.
struct Linked(Arc<Link>, Arc<dyn HostPlatform>);

#[async_trait::async_trait]
impl HostPlatform for Linked {
    fn changed(&self) {
        self.1.changed();
    }
    fn chosen(&self, on: bool) {
        self.0.set_hosting(on);
        self.1.chosen(on);
    }
    fn has_relay(&self) -> bool {
        let account = self.0.account().upgrade();
        account.is_some_and(|account| account.state().is_connected)
    }
    fn listening(&self, port: Option<u16>) {
        self.1.listening(port);
    }
    async fn show(&self, session: HostSession) {
        self.1.show(session).await;
    }
}

/// For the part that lets others open this device. It is in Rust too, because every system does it in its own way.
impl Tiptop {
    /// Everything about it except [`HostPlatform`]. The account knows when it is on, and calls through the relay arrive there.
    pub fn hosting(
        &self,
        look: Option<String>,
        platform: Arc<dyn HostPlatform>,
    ) -> Result<Hosting, Error> {
        let _runtime = runtime()?.enter();
        let hosting = Hosting::new(HostSetup {
            key: self.device_key.clone(),
            viewer_key: self.key.clone(),
            name: self.name.clone(),
            look,
            devices: self.devices.clone(),
            pin: self.pin.clone(),
            platform: Arc::new(Linked(self.link.clone(), platform)),
        });
        self.on_call(hosting.door(RELAY));
        Ok(hosting)
    }

    /// Without `hosting`: another of the owner's devices is at the door, through the relay. The last call counts.
    pub fn on_call(&self, door: impl Fn(RelayStream) + Send + Sync + 'static) {
        *self.link.door() = Some(Arc::new(door));
    }

    /// Without `hosting`: tells the account whether this device can be opened, also an account that comes later.
    pub fn set_hosting(&self, on: bool) {
        self.link.set_hosting(on);
    }
}

#[uniffi::export]
impl Tiptop {
    /// `key` must need a person for every signature. `device_key` signs unattended. Reads the storage, and fails if that fails.
    #[uniffi::constructor]
    pub fn new(
        name: String,
        key: Arc<dyn SigningKey>,
        device_key: Arc<dyn SigningKey>,
        storage: Arc<dyn Storage>,
    ) -> Result<Self, Error> {
        Ok(Self {
            name,
            key,
            device_key,
            hosts: Arc::new(PeerStore::hosts(storage.clone())?),
            devices: Arc::new(PeerStore::devices(storage.clone())?),
            pin: Arc::new(PinStore::open(storage.clone())?),
            codecs: Mutex::new(vec![HEVC.into(), H264.into()]),
            inbox: Arc::default(),
            link: Arc::default(),
            storage,
        })
    }

    /// The owner's account. Make one, keep it, and call `start` when the app is ready. `server`: such as
    /// `https://api.example.com`; plain HTTP only works on this network. `look`: such as `laptop-pro`, to draw this device.
    /// `version`: such as `0.26.1229`. `build`: the number of the build, or 0. The owner's other computers then show up in `hosts` by themselves.
    pub fn account(
        &self,
        server: String,
        platform: DevicePlatform,
        look: Option<String>,
        version: String,
        build: u64,
        events: Arc<dyn AccountEvents>,
    ) -> Result<Arc<AccountService>, Error> {
        let _runtime = runtime()?.enter();
        let link = self.link.clone();
        let news = Arc::new(AccountNews {
            link: Arc::downgrade(&link),
            events,
            was_active: AtomicBool::new(false),
        });
        let account = Arc::new(AccountService::new(AccountSetup {
            server,
            name: self.name.clone(),
            platform,
            look,
            version,
            build,
            key: self.key.clone(),
            device_key: self.device_key.clone(),
            storage: self.storage.clone(),
            hosts: self.hosts.clone(),
            devices: self.devices.clone(),
            events: news.clone(),
            called: Arc::new(move |stream| {
                let door = link.door().clone();
                if let Some(open) = door {
                    open(stream);
                }
            }),
        })?);
        {
            let mut current = self.link.account();
            account.set_hosting(self.link.is_hosting.load(Ordering::SeqCst));
            *current = Arc::downgrade(&account);
        }
        // Only now, because news before that finds no account and would count as signed out.
        if is_active(&account) {
            news.was_active.store(true, Ordering::SeqCst);
        }
        Ok(account)
    }

    /// Everything that was paired by hand knows this device by its old keys, so take it off right before you delete those, after the person
    /// agreed. All or nothing: if this fails, everything is still there. Keep the keys then, and try again. Returns whether there was
    /// anything: then the person has to pair it again. See `AccountState.needs_new_keys`.
    pub fn forget_pairings(&self) -> Result<bool, Error> {
        PeerStore::remove_paired(&self.hosts, &self.devices)
    }

    /// What this device can show, best first: `hevc`, `h264` or both, which is what it starts with. Every computer can make
    /// `h264`, so it always belongs on the list. Counts for sessions opened afterwards.
    pub fn set_codecs(&self, codecs: Vec<String>) {
        *self.codecs.lock().unwrap_or_else(PoisonError::into_inner) = codecs;
    }

    /// Where received files go, such as the Downloads folder. Call it once when the app starts: it also deletes what was only half
    /// received when the app last ended. Without it there are no files, either way.
    pub fn set_inbox(&self, folder: String) {
        let folder = PathBuf::from(folder);
        remove_leftovers(&folder);
        *self.inbox.lock().unwrap_or_else(PoisonError::into_inner) = Some(folder);
    }

    /// The computers this device may open: paired by hand, or on the account.
    pub fn hosts(&self) -> Vec<Peer> {
        self.hosts.all()
    }

    /// For one that was paired by hand. One on the account: `AccountService::rename_device`.
    pub fn rename_host(&self, host: Vec<u8>, name: String) -> Result<(), Error> {
        self.hosts.rename(&host, &name)
    }

    pub fn forget(&self, host: Vec<u8>) -> Result<(), Error> {
        self.hosts.remove(&host)?;
        match self.link.wallpapers() {
            Some(wallpapers) => wallpapers.rounds.store().forget(&crate::peers::id(&host)),
            None => Ok(()),
        }
    }

    /// The wallpapers that the computers in `hosts` really have. Make one and keep it. It asks nobody before `set_in_use`.
    pub fn wallpapers(&self, events: Arc<dyn WallpaperEvents>) -> Result<Arc<Wallpapers>, Error> {
        let _runtime = runtime()?.enter();
        let store = WallpaperStore::open(self.storage.clone(), self.hosts.clone());
        let visitor = WallpaperVisitor {
            viewer_key: self.key.public_key()?,
            device_key: self.device_key.clone(),
            hosts: self.hosts.clone(),
            timeout: WallpaperVisitor::LONGEST,
        };
        let ways = Arc::new(Ways {
            link: Arc::downgrade(&self.link),
            hosts: self.hosts.clone(),
            near: Mutex::default(),
            events,
        });
        let rounds = WallpaperRounds::new(store.into(), self.hosts.clone(), visitor, ways.clone());
        let wallpapers = Arc::new(Wallpapers { rounds, ways });
        let mut current = (self.link.wallpapers.lock()).unwrap_or_else(PoisonError::into_inner);
        *current = Arc::downgrade(&wallpapers);
        Ok(wallpapers)
    }

    pub fn has_pin(&self) -> bool {
        self.pin.is_set()
    }

    /// Asks for the biometric, for the owner's one PIN: `SetPin`, or `ChangePin` if there is one. That is the only question. Then the person
    /// types the new PIN, and `save` has to come within 5 minutes. `Cancelled` when the person said no.
    /// On Windows the key must be there first, so `prepare` comes before.
    pub async fn change_pin(&self) -> Result<Arc<PinChange>, Error> {
        let (store, key) = (self.pin.clone(), self.key.clone());
        run(async move { store.change(&*key).await.map(Arc::new) }).await
    }

    /// Too many wrong ones, so the PIN is off until the biometric.
    pub fn is_pin_locked(&self) -> bool {
        self.pin.is_locked()
    }

    /// Whether this is the owner's PIN, for the lock of the app on a phone. Checked on this device alone, and the try counts
    /// before it is checked. Whatever goes wrong is a no.
    pub async fn is_the_pin(&self, pin: String) -> Verdict {
        let store = self.pin.clone();
        run(async move {
            tokio::task::spawn_blocking(move || store.is_the_pin(&pin))
                .await
                .map_err(|error| Error::Platform {
                    why: error.to_string(),
                })
        })
        .await
        .unwrap_or(Verdict::Locked)
    }

    /// Clears the wrong tries. Only call it right after the biometric or this device's own passcode unlocked the app.
    pub fn forgive_pin(&self) -> Result<(), Error> {
        self.pin.forgive()
    }

    /// Opens one of `hosts`, and never pairs. `address`: where it was found on this network, if it was: its advertisement
    /// carries `Peer.id`. Without an address, or when it hasn't proved its key there within 3 seconds, it goes through the
    /// account's relay. All that comes before anybody is asked.
    pub async fn open_host(
        &self,
        host: Vec<u8>,
        address: Option<String>,
        port: u16,
        prompts: Arc<dyn ViewerPrompts>,
        events: Arc<dyn SessionEvents>,
    ) -> Result<Session, Error> {
        let peer = self.hosts.peer(&host).ok_or(Error::HostChanged)?;
        let account = self.link.account().upgrade();
        let way = async move {
            let id = peer.id();
            let relay = account.as_deref().map(|account| (account, id.as_str()));
            let address = address.as_deref().map(|address| (address, port));
            reach(&peer.key, address, relay).await
        };
        self.start(way, Picked::Known(host), prompts, events).await
    }

    /// Pairs with a new computer on this network. `id`: from its advertisement, and what answers there has to fit it.
    /// It never opens one of `hosts`: that is `open_host`.
    pub async fn pair(
        &self,
        id: String,
        address: String,
        port: u16,
        prompts: Arc<dyn ViewerPrompts>,
        events: Arc<dyn SessionEvents>,
    ) -> Result<Session, Error> {
        let way = async move { Met::over(tcp::connect(&address, port).await?).await };
        self.start(way, Picked::New(id), prompts, events).await
    }
}

#[uniffi::export]
impl PinChange {
    /// The new PIN reaches each device the next time one of the two opens the other with the biometric. `TimedOut` when it is too late, or this
    /// was already used or cancelled: nothing is saved then, and the person starts again with `change_pin`. After any other error too,
    /// except for a PIN that `pin_is_allowed` refuses.
    pub async fn save(self: Arc<Self>, pin: String) -> Result<(), Error> {
        run(async move {
            tokio::task::spawn_blocking(move || self.finish(&pin))
                .await
                .map_err(|error| Error::Platform {
                    why: error.to_string(),
                })?
        })
        .await
    }
}

impl Tiptop {
    async fn start(
        &self,
        way: impl Future<Output = Result<Met, Error>> + Send + 'static,
        picked: Picked,
        prompts: Arc<dyn ViewerPrompts>,
        events: Arc<dyn SessionEvents>,
    ) -> Result<Session, Error> {
        let authenticator = ViewerAuthenticator {
            key: self.key.clone(),
            device_key: self.device_key.clone(),
            name: self.name.clone(),
            hosts: self.hosts.clone(),
            devices: self.devices.clone(),
            pin: self.pin.clone(),
            prompts,
            timeout: OPEN_TIMEOUT,
        };
        let codecs = self.codecs.lock();
        let codecs = codecs.unwrap_or_else(PoisonError::into_inner).clone();
        let inbox = self.inbox.lock();
        let inbox = inbox.unwrap_or_else(PoisonError::into_inner).clone();
        let wallpapers = self.link.wallpapers();
        run(async move {
            let busy = match &wallpapers {
                Some(wallpapers) => Some(wallpapers.rounds.busy().await),
                None => None,
            };
            let opened = authenticator.open(way.await?, &picked);
            let opened = opened.await.inspect_err(|error| {
                const REASON: DenialReason = DenialReason::UnknownDevice;
                if let (Error::Denied { reason: REASON }, Some(wallpapers), Picked::Known(host)) =
                    (error, &wallpapers, &picked)
                {
                    wallpapers.is_unknown_at(host);
                }
            })?;
            if let Some(wallpapers) = wallpapers {
                let (id, offers) = (opened.peer.id(), opened.offers_wallpaper);
                let note = move || wallpapers.rounds.store().opened(&id, offers);
                let _ = tokio::task::spawn_blocking(note).await;
            }
            Ok(Session {
                busy: Mutex::new(busy),
                inner: ViewerSession::showing(opened, codecs, inbox, events),
                current: Mutex::default(),
            })
        })
        .await
    }
}

/// Return quickly.
#[uniffi::export(foreign)]
pub trait WallpaperEvents: Send + Sync {
    /// A picture came or went.
    fn changed(&self) -> Result<(), PlatformError>;
}

/// Where a computer was found on this network. `id`: from its advertisement, the same as `Peer.id`.
#[derive(uniffi::Record)]
pub struct NearHost {
    pub id: String,
    pub address: String,
    pub port: u16,
}

/// The wallpapers of the computers on the list. It fetches them by itself while `set_in_use` says so, and never asks anybody
/// anything. Reading one takes a moment, so not on the thread that draws.
#[derive(uniffi::Object)]
pub struct Wallpapers {
    rounds: WallpaperRounds,
    ways: Arc<Ways>,
}

struct Ways {
    link: Weak<Link>,
    hosts: Arc<PeerStore>,
    near: Mutex<HashMap<String, (String, u16)>>,
    events: Arc<dyn WallpaperEvents>,
}

impl Ways {
    fn near(&self) -> MutexGuard<'_, HashMap<String, (String, u16)>> {
        self.near.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn account(&self) -> Option<Arc<AccountService>> {
        self.link.upgrade()?.account().upgrade()
    }
}

#[async_trait::async_trait]
impl WallpaperWays for Ways {
    fn reachable(&self) -> Vec<String> {
        let account = self.account();
        let ids = self.hosts.all().into_iter().map(|host| host.id());
        let is_online = |id: &str| account.as_ref().is_some_and(|account| account.is_ready(id));
        ids.filter(|id| self.near().contains_key(id) || is_online(id))
            .collect()
    }

    async fn reach(&self, host: &Peer) -> Result<Met, Error> {
        let id = &host.id();
        let (near, account) = (self.near().get(id).cloned(), self.account());
        let address = near
            .as_ref()
            .map(|(address, port)| (address.as_str(), *port));
        let relay = account.as_deref().map(|account| (account, id.as_str()));
        reach(&host.key, address, relay).await
    }

    fn changed(&self) {
        let _ = self.events.changed();
    }
}

impl Wallpapers {
    /// While it was being opened, the computer said that it doesn't know this device.
    fn is_unknown_at(&self, host: &[u8]) {
        let (id, now) = (crate::peers::id(host), crate::wallpaper::now());
        if self
            .rounds
            .store()
            .take(WallpaperNews::UnknownHere, &id, now)
        {
            self.ways.changed();
        }
    }
}

#[uniffi::export]
impl Wallpapers {
    /// Say `true` only while the app is in front, and with an app lock only after that was opened. A visit ends at once on
    /// `false`. Opening a computer ends it too.
    pub fn set_in_use(&self, is_in_use: bool) {
        self.rounds.set_in_use(is_in_use);
    }

    /// All computers on this network. Others are reached through the account's relay.
    pub fn set_near(&self, computers: Vec<NearHost>) {
        let near = computers.into_iter();
        *self.ways.near() = near.map(|one| (one.id, (one.address, one.port))).collect();
        self.rounds.look();
    }

    /// `None`: show a dark screen. `id`: `Peer.id`.
    pub fn wallpaper(&self, id: String) -> Option<KeptWallpaper> {
        self.rounds.store().wallpaper(&id)
    }

    /// Whether wallpapers are shown at all. On until the person turns it off, which also deletes them.
    pub fn is_on(&self) -> bool {
        self.rounds.store().is_on()
    }

    /// If it fails, it still counts until the app ends.
    pub fn set_on(&self, on: bool) -> Result<(), Error> {
        let result = self.rounds.store().set_on(on);
        self.switched();
        result
    }

    /// The same for one computer. It is shown when both are on.
    pub fn is_on_for(&self, id: String) -> bool {
        self.rounds.store().is_on_for(&id)
    }

    pub fn set_on_for(&self, id: String, on: bool) -> Result<(), Error> {
        let result = self.rounds.store().set_on_for(&id, on);
        self.switched();
        result
    }
}

impl Wallpapers {
    fn switched(&self) {
        self.rounds.look();
        self.ways.changed();
    }
}

/// What a decoder needs to know before the picture itself.
#[derive(uniffi::Record)]
pub struct PictureInfo {
    /// Bytes `read_picture` will return.
    pub size: u32,
    pub is_keyframe: bool,
    /// Set when the decoder must be set up: on the first picture, when the size changes, and after `restart_video`.
    pub format: Option<PictureFormat>,
    /// The other computer's display that it shows. `None`: that one knows only its main one. See `Session::seen`.
    #[uniffi(default = None)]
    pub display: Option<u32>,
}

/// With start codes (Annex B).
#[derive(uniffi::Record)]
pub struct PictureFormat {
    /// `hevc` or `h264`.
    pub codec: String,
    pub width: u32,
    pub height: u32,
    /// VPS, SPS and PPS for `hevc`, which is Android's `csd-0`. SPS and PPS for `h264`, which Android also takes in one piece.
    pub parameter_sets: Vec<u8>,
}

/// One open computer. Letting go of it closes the connection; opening again asks again.
#[derive(uniffi::Object)]
pub struct Session {
    inner: ViewerSession,
    /// Announced by `next_picture`, not yet read.
    current: Mutex<Option<Picture>>,
    /// No computer is asked for its wallpaper meanwhile.
    busy: Mutex<Option<Busy>>,
}

#[uniffi::export]
impl Session {
    pub fn host(&self) -> Peer {
        self.inner.host.clone()
    }

    /// Over this network, and not through the account server's relay. For the weekly note.
    pub fn is_direct(&self) -> bool {
        self.inner.is_direct()
    }

    /// Why it ended, or `None` while it is open. Usually `Closed`. Worth telling the person: `NeedsUpdate`,
    /// `NoPicture`, also when none came for 15 seconds, and `TimedOut` when the other computer stopped answering.
    pub fn problem(&self) -> Option<Error> {
        self.inner.problem()
    }

    /// Waits for the next picture and blocks the thread meanwhile, so call it on the decoder's own thread, once the decoder
    /// has room. Skipping `read_picture` skips that picture. `None`: the session is over.
    pub fn next_picture(&self) -> Option<PictureInfo> {
        let picture = runtime().ok()?.block_on(self.inner.next_picture())?;
        let info = PictureInfo {
            size: picture.data.len() as u32,
            is_keyframe: picture.is_keyframe,
            display: picture.display,
            format: picture.config.as_ref().map(|config| PictureFormat {
                codec: config.codec.clone(),
                width: config.width,
                height: config.height,
                parameter_sets: config.annex_b(),
            }),
        };
        *self.current.lock().unwrap_or_else(PoisonError::into_inner) = Some(picture);
        Some(info)
    }

    /// The picture `next_picture` announced, with start codes. `None` if it was read already. If it can't be decoded, call
    /// `restart_video`, because the ones after it can't be either.
    pub fn read_picture(&self) -> Option<Vec<u8>> {
        let mut current = self.current.lock().unwrap_or_else(PoisonError::into_inner);
        current.take().map(|picture| picture.data.into())
    }

    /// Call it when the first picture is on the screen; again does no harm. If that takes more than 15 seconds from its
    /// arrival, the session ends with `NoPicture`.
    pub fn shown(&self) {
        self.inner.shown();
    }

    /// The decoder was reset or failed. The next picture will be a keyframe with its `format`.
    pub fn restart_video(&self) {
        self.inner.restart_video();
    }

    /// This device can't show HEVC after all. If the other computer knows H.264, that comes next, with its `format`.
    pub fn show_only_h264(&self) {
        self.inner.show_only_h264();
    }

    /// Moves the pointer. Positions are fractions of the picture, from the top left.
    pub fn pointer(&self, x: f64, y: f64) {
        self.inner.pointer(x, y);
    }

    /// `button`: 0 left, 1 right, 2 middle. `clicks`: 2 for a double click.
    /// `modifiers`: the sum of 1 shift, 2 control, 4 alt, 8 command or Windows, 16 caps lock, 32 fn.
    pub fn button(&self, x: f64, y: f64, button: u8, down: bool, clicks: u32, modifiers: u8) {
        self.inner.button(Button {
            x,
            y,
            button,
            down,
            clicks,
            modifiers,
            display: None,
        });
    }

    /// `precise`: in pixels, as from a finger. Otherwise in lines, as from a wheel.
    pub fn scroll(&self, dx: f64, dy: f64, precise: bool, modifiers: u8) {
        self.inner.scroll(Scroll {
            dx,
            dy,
            precise,
            modifiers,
            display: None,
        });
    }

    /// `usage`: USB HID keyboard page.
    pub fn key(&self, usage: u16, down: bool, is_repeat: bool, modifiers: u8) {
        self.inner.key(Key {
            usage,
            down,
            is_repeat,
            modifiers,
        });
    }

    /// Shows this one of `SessionEvents::displays`. `false`: it isn't on the last list. The old picture stays until the new one is there, and
    /// meanwhile no pointer, scroll or click goes out.
    pub fn show_display(&self, id: u32) -> bool {
        self.inner.show_display(id)
    }

    /// `true` while the person has the choice open, and the app is in front and unlocked. Then `SessionEvents::preview` brings small pictures
    /// of the other displays, one after the other.
    pub fn show_previews(&self, are_shown: bool) {
        self.inner.show_previews(are_shown);
    }

    /// Call it when the first picture of another `display` is on the screen, and then say where the pointer is. On Windows `RemoteScreen`
    /// calls it.
    pub fn seen(&self, display: u32) {
        self.inner.seen(display);
    }

    /// Seconds since the last piece of a picture, or of something else that is big, arrived. On a slow line a new display may take long: give
    /// up only when 5 seconds passed since asking and since the last piece.
    pub fn seconds_since_piece(&self) -> f64 {
        self.inner.since_piece().as_secs_f64()
    }

    /// The display in the picture that is on the screen. `None`: the other computer knows only its main one.
    pub fn shown_display(&self) -> Option<u32> {
        self.inner.shown_display()
    }

    /// After a change of the display keys and text go nowhere until a left or right click. Then a paste shouldn't send the clipboard.
    pub fn typing_waits(&self) -> bool {
        self.inner.typing_waits()
    }

    /// What an on-screen keyboard typed, in any language. Return, Tab, the space bar and shortcuts go through `key`.
    pub fn type_text(&self, text: String) {
        self.inner.type_text(&text);
    }

    /// Lets go of every key and button. Call it when the app loses focus.
    pub fn release_all(&self) {
        self.inner.release_all();
    }

    /// Never call it for text marked as sensitive. `false` if it is empty or too long to send.
    pub fn send_clipboard(&self, text: String) -> bool {
        self.inner.send_clipboard(text)
    }

    /// Ends it at once. `next_picture` then returns `None`, and `ended` is not called.
    pub fn leave(&self) {
        self.inner.leave();
        self.busy
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .take();
    }

    /// Sends files and folders to the Downloads folder over there. `SessionEvents::files_moved` tells how it goes.
    pub fn send_paths(&self, paths: Vec<String>) {
        self.send(
            paths
                .into_iter()
                .map(|path| Outgoing::Path(path.into()))
                .collect(),
        );
    }

    /// Gets what `SessionEvents::files_copied` announced with this id. It goes to the inbox. Nothing happens when something else
    /// was copied meanwhile, which is then announced too.
    pub fn fetch_files(&self, id: u32) {
        if let Some(files) = self.inner.files() {
            files.fetch(id);
        }
    }

    /// Stops the transfer with this id. Nothing of it stays, on either side.
    pub fn stop_files(&self, id: u32) {
        if let Some(files) = self.inner.files() {
            files.cancel(id);
        }
    }
}

impl Session {
    fn send(&self, things: Vec<Outgoing>) {
        if let Some(files) = self.inner.files() {
            files.send(things);
        }
    }
}

/// A file the person picked. `size` must be exactly what `content` gives.
#[cfg(not(windows))]
#[derive(uniffi::Record)]
pub struct PickedFile {
    pub name: String,
    pub size: u64,
    pub content: Arc<dyn FileContent>,
}

#[cfg(not(windows))]
#[uniffi::export]
impl Session {
    /// Like `send_paths`, for files that only the system can open.
    pub fn send_files(&self, files: Vec<PickedFile>) {
        let lent = |file: PickedFile| Outgoing::Lent {
            name: file.name,
            size: file.size,
            content: crate::Lent::new(file.content),
        };
        self.send(files.into_iter().map(lent).collect());
    }
}
