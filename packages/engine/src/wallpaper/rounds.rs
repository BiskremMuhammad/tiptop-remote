//! When a device asks. See "When a device asks" in `PROTOCOL.md`.

use std::{
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use tokio::{
    runtime::Handle,
    sync::Notify,
    task::{AbortHandle, JoinHandle, spawn_blocking},
    time::{sleep, timeout},
};

use super::{WallpaperStore, WallpaperVisitor};
use crate::{
    Met,
    error::Error,
    peers::{Peer, PeerStore},
};

/// Between two looks at whose turn it is.
const PAUSE: Duration = Duration::from_secs(60);

/// What the rounds need from the rest of the app.
#[async_trait::async_trait]
pub trait WallpaperWays: Send + Sync {
    /// Ids of the computers that can be reached now.
    fn reachable(&self) -> Vec<String>;
    /// Connects to it. Only the one with its stored key counts.
    async fn reach(&self, host: &Peer) -> Result<Met, Error>;
    /// A picture came or went. Return quickly.
    fn changed(&self);
}

/// Fetches the wallpapers of the computers on the list, one after the other, and only while nothing else is going on.
/// When each one is due is up to [`WallpaperStore`]. Until [`WallpaperRounds::set_in_use`] nothing is asked. Dropping it ends
/// everything.
pub struct WallpaperRounds {
    inner: Arc<Inner>,
    list: AbortHandle,
}

struct Inner {
    store: Arc<WallpaperStore>,
    hosts: Arc<PeerStore>,
    visitor: WallpaperVisitor,
    ways: Arc<dyn WallpaperWays>,
    runtime: Handle,
    state: Mutex<State>,
    look: Notify,
}

#[derive(Default)]
struct State {
    is_in_use: bool,
    /// Computers that are being opened or are open.
    busy: usize,
    going: Option<JoinHandle<()>>,
}

/// While it exists, no computer is asked for its wallpaper.
pub struct Busy(Arc<Inner>);

impl Drop for Busy {
    fn drop(&mut self) {
        self.0.lock().busy -= 1;
        self.0.start_or_stop();
    }
}

impl Drop for WallpaperRounds {
    fn drop(&mut self) {
        self.list.abort();
        let mut state = self.inner.lock();
        // Whoever is busy may let go later. That starts nothing any more.
        state.is_in_use = false;
        if let Some(going) = state.going.take() {
            going.abort();
        }
    }
}

impl WallpaperRounds {
    /// Must run inside a tokio runtime.
    pub fn new(
        store: Arc<WallpaperStore>,
        hosts: Arc<PeerStore>,
        visitor: WallpaperVisitor,
        ways: Arc<dyn WallpaperWays>,
    ) -> Self {
        let inner = Arc::new(Inner {
            store,
            hosts,
            visitor,
            ways,
            runtime: Handle::current(),
            state: Mutex::default(),
            look: Notify::new(),
        });
        // Deletes what belongs to a removed computer, also while the app isn't in front.
        let (own, mut listed) = (inner.clone(), inner.hosts.changes());
        let list = inner.runtime.spawn(async move {
            while listed.changed().await.is_ok() {
                let store = own.store.clone();
                let _ = spawn_blocking(move || store.remove_unwanted()).await;
                own.ways.changed();
                own.look.notify_one();
            }
        });
        Self {
            inner,
            list: list.abort_handle(),
        }
    }

    pub fn store(&self) -> &Arc<WallpaperStore> {
        &self.inner.store
    }

    /// The app is in front, and where it has a lock, that is open. A visit ends at once when it isn't any more.
    pub fn set_in_use(&self, is_in_use: bool) {
        self.inner.lock().is_in_use = is_in_use;
        self.inner.start_or_stop();
    }

    /// Before a computer is opened, and for as long as it is open. A visit is over when this returns.
    pub async fn busy(&self) -> Busy {
        let going = {
            let mut state = self.inner.lock();
            state.busy += 1;
            state.going.take()
        };
        let busy = Busy(self.inner.clone());
        if let Some(going) = going {
            going.abort();
            let _ = going.await;
        }
        busy
    }

    /// Something is different: a computer can be reached now, or a switch was moved.
    pub fn look(&self) {
        self.inner.look.notify_one();
    }

    /// This device signed out or was removed from the account.
    pub fn signed_out(&self) {
        if let Some(going) = self.inner.lock().going.take() {
            going.abort();
        }
        self.inner.store.remove_all();
        self.inner.ways.changed();
        self.inner.start_or_stop();
    }
}

impl Inner {
    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn start_or_stop(self: &Arc<Self>) {
        let mut state = self.lock();
        let may_go = state.is_in_use && state.busy == 0;
        if !may_go {
            if let Some(going) = state.going.take() {
                going.abort();
            }
        } else if state.going.is_none() {
            state.going = Some(self.runtime.spawn(self.clone().go()));
        }
    }

    async fn go(self: Arc<Self>) {
        loop {
            // Reading, checking and saving happens elsewhere, so that it never holds up the network.
            let (store, ids) = (self.store.clone(), self.ways.reachable());
            let next = spawn_blocking(move || {
                let id = store.next(&ids, now())?;
                store.is_asking(&id, now());
                let have = store.fingerprint(&id);
                Some((id, have))
            });
            let Ok(Some((id, have))) = next.await else {
                tokio::select! { () = self.look.notified() => {}, () = sleep(PAUSE) => {} }
                continue;
            };
            let news = tokio::select! {
                biased;
                () = self.store.unwanted(&id) => continue,
                news = self.visit(&id, have) => news,
            };
            // Couldn't be reached, or broke off. Its turn comes again later.
            let Ok(news) = news else { continue };
            let own = self.clone();
            // It says so even if the round ends meanwhile.
            let _ = spawn_blocking(move || {
                if own.store.take(news, &id, now()) {
                    own.ways.changed();
                }
            })
            .await;
        }
    }

    async fn visit(&self, id: &str, have: Option<Vec<u8>>) -> Result<super::WallpaperNews, Error> {
        let hosts = self.hosts.all();
        let host = hosts.iter().find(|host| host.id() == id);
        let host = host.ok_or(Error::HostChanged)?;
        // The time counts from the start of the connection.
        let news = timeout(self.visitor.timeout, async {
            let met = self.ways.reach(host).await?;
            self.visitor.ask(met, &host.key, have).await
        });
        let news = news.await.unwrap_or(Err(Error::TimedOut));
        // It may have said which system it runs, even if there is no news about the wallpaper.
        let now = self.hosts.peer(&host.key);
        if now.is_some_and(|now| now.system != host.system) {
            self.ways.changed();
        }
        news
    }
}

/// Milliseconds since 1970.
pub(crate) fn now() -> i64 {
    let since = SystemTime::now().duration_since(UNIX_EPOCH);
    since.map_or(0, |time| time.as_millis() as i64)
}
