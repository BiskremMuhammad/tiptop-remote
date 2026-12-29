//! Lets the owner's devices open this computer. Off until the owner turns it on. The same as `HostService` on the Mac, without
//! what every system does its own way: [`HostPlatform`].

use std::{
    net::Ipv6Addr,
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    time::Duration,
};

use tokio::{
    io::{AsyncRead, AsyncWrite},
    runtime::Handle,
    sync::oneshot,
    task::AbortHandle,
    time::{Instant, sleep},
};

use crate::{
    HostAuthenticator, HostPrompts, HostSession, OPEN_TIMEOUT, Opened, PairingAnswer,
    channel::Sender,
    error::{Error, PlatformError},
    keys::SigningKey,
    peers::{HostSystem, Peer, PeerStore},
    pin::PinStore,
    tcp,
    wallpaper::{WallpaperFile, WallpaperVisits},
};

/// The address of everyone who comes through the server's relay.
pub const RELAY: &str = "relay";
/// Connections that haven't proved anything yet, from one address and in all.
const STRANGERS: (usize, usize) = (3, 16);
const PAIRING_TIME: Duration = Duration::from_secs(120);
/// How long until it tries to listen again, the first time and at most.
const AGAIN: Duration = Duration::from_secs(5);
const AGAIN_AT_MOST: Duration = Duration::from_secs(60);
const CALM: Duration = Duration::from_secs(3);

/// What differs from system to system.
#[async_trait::async_trait]
pub trait HostPlatform: Send + Sync {
    /// Something in [`Hosting::state`] is different now.
    fn changed(&self);
    /// Whether the owner's devices may open this computer. While it can't listen, they can still come through the relay.
    fn chosen(&self, _on: bool) {}
    /// Whether calls through the relay can arrive.
    fn has_relay(&self) -> bool {
        false
    }
    /// It listens on this port, or not any more. The place to announce it on the local network.
    fn listening(&self, port: Option<u16>);
    /// Shows this computer's screen until the viewer leaves: capture it into a [`crate::VideoSender`], and then
    /// [`HostSession::run`].
    async fn show(&self, session: HostSession);
}

pub struct HostSetup {
    /// The key that signs without a person.
    pub key: Arc<dyn SigningKey>,
    /// See [`HostAuthenticator::viewer_key`].
    pub viewer_key: Arc<dyn SigningKey>,
    pub name: String,
    /// Such as `laptop-pro`, so that others can draw this computer.
    pub look: Option<String>,
    pub devices: Arc<PeerStore>,
    pub pin: Arc<PinStore>,
    pub platform: Arc<dyn HostPlatform>,
}

/// Everything there is to show.
#[derive(Debug, Clone, PartialEq)]
pub struct HostingState {
    /// Whether devices can come, over the network or only through the relay.
    pub is_on: bool,
    /// Why they can't, or only through the relay.
    pub problem: Option<String>,
    /// Who is viewing this computer.
    pub viewer: Option<String>,
    /// Paired by hand, or on the account.
    pub devices: Vec<Peer>,
    pub is_pairing: bool,
    /// A device that wants to be added, and the code it shows.
    pub request: Option<(String, String)>,
}

/// Make one and keep it. Dropping it turns it off.
pub struct Hosting(Arc<Inner>);

struct Inner {
    setup: HostSetup,
    runtime: Handle,
    state: Mutex<State>,
    /// What the system knows: whether it is on, and the port.
    told: Mutex<(bool, Option<u16>)>,
    /// Devices that fetch this computer's wallpaper without opening it.
    visits: Arc<WallpaperVisits>,
}

#[derive(Default)]
struct State {
    /// While the owner lets devices open this computer.
    open: Option<Open>,
    pairing_ends: Option<Instant>,
    asked: Option<Asked>,
    /// Oldest first.
    strangers: Vec<Stranger>,
    /// Known devices that fetch the wallpaper. They keep nobody out.
    visitors: Vec<(u64, AbortHandle)>,
    viewer: Option<Viewer>,
    count: u64,
    /// How often it was turned off. Whoever came before that has to come again.
    turn: u64,
}

struct Open {
    door: Option<Listening>,
    /// Why there is no door.
    problem: Option<String>,
    /// Its connection comes back quickly, and the words shouldn't flicker.
    relay_seen: Option<Instant>,
    tasks: Vec<AbortHandle>,
}

impl Open {
    fn has_relay(&self) -> bool {
        self.relay_seen.is_some_and(|seen| seen.elapsed() < CALM)
    }
}

struct Listening {
    port: u16,
    task: AbortHandle,
}

struct Asked {
    id: u64,
    device: String,
    code: String,
    answer: oneshot::Sender<PairingAnswer>,
}

struct Stranger {
    id: u64,
    address: String,
    task: AbortHandle,
    /// Its device key was right, and now its owner types the PIN. It gives way last.
    device: Option<Vec<u8>>,
}

/// The places of whoever has the most. One machine can have any number of IPv6 addresses, but they start the same.
fn crowd<'a>(addresses: impl Iterator<Item = &'a str>) -> Vec<usize> {
    let network = |address: &str| match address.parse::<Ipv6Addr>() {
        Ok(ip) if ip.to_ipv4_mapped().is_none() => {
            format!("{:x?}", &ip.segments()[..4])
        }
        _ => address.to_owned(),
    };
    let networks: Vec<String> = addresses.map(network).collect();
    let count = |one: &String| networks.iter().filter(|other| *other == one).count();
    let most = networks.iter().map(count).max();
    let Some(first) = networks.iter().find(|one| Some(count(one)) == most) else {
        return vec![];
    };
    (0..networks.len())
        .filter(|place| networks[*place] == *first)
        .collect()
}

struct Viewer {
    id: u64,
    key: Vec<u8>,
    name: String,
    sender: Sender,
}

impl Drop for Listening {
    fn drop(&mut self) {
        self.task.abort();
    }
}

impl Drop for Open {
    fn drop(&mut self) {
        for task in &self.tasks {
            task.abort();
        }
    }
}

impl State {
    fn is_pairing(&self) -> bool {
        self.pairing_ends.is_some_and(|ends| ends > Instant::now())
    }

    fn port(&self) -> Option<u16> {
        self.open.as_ref()?.door.as_ref().map(|door| door.port)
    }

    /// Bounds what someone on the network can tie up without proving anything.
    /// The oldest gives way, so idle connections can't lock the owner out.
    fn make_room(&mut self, address: &str) {
        let strangers = &self.strangers;
        let same: Vec<usize> = (0..strangers.len())
            .filter(|place| strangers[*place].address == address)
            .collect();
        let places = if same.len() >= STRANGERS.0 {
            same
        } else if strangers.len() >= STRANGERS.1 {
            crowd(strangers.iter().map(|one| one.address.as_str()))
        } else {
            return;
        };
        let idle = (places.iter()).find(|place| strangers[**place].device.is_none());
        if let Some(place) = idle.or(places.first()) {
            self.strangers.remove(*place).task.abort();
        }
    }

    /// One such place for each device, or a stolen one could keep everybody else out. Its older one is closed.
    fn is_typing_pin(&mut self, id: u64, device: &[u8]) {
        self.strangers.retain(|one| {
            let is_older = one.id != id && one.device.as_deref() == Some(device);
            if is_older {
                one.task.abort();
            }
            !is_older
        });
        if let Some(one) = self.strangers.iter_mut().find(|one| one.id == id) {
            one.device = Some(device.to_vec());
        }
    }

    fn next(&mut self) -> u64 {
        self.count += 1;
        self.count
    }
}

impl Hosting {
    /// Must run inside a tokio runtime.
    pub fn new(setup: HostSetup) -> Self {
        Self(Arc::new(Inner {
            setup,
            runtime: Handle::current(),
            state: Mutex::default(),
            told: Mutex::default(),
            visits: Arc::default(),
        }))
    }

    /// What the owner's other devices get to see as this computer's wallpaper. `None`: there is none, or the owner doesn't want
    /// it shown. Others are told from the start that they can ask. Until the first call they wait 10 seconds and get no answer.
    pub fn show_wallpaper(&self, file: Option<WallpaperFile>) {
        self.0.visits.show(file);
    }

    /// For whoever keeps it up to date from a thread of its own.
    pub fn visits(&self) -> Arc<WallpaperVisits> {
        self.0.visits.clone()
    }

    pub fn state(&self) -> HostingState {
        let state = self.0.lock();
        let has_relay = state.open.as_ref().is_some_and(Open::has_relay);
        let problem = state.open.as_ref().and_then(|open| open.problem.as_ref());
        let devices = self.0.setup.devices.all();
        // Its owner may have changed the name since it came.
        let viewer = state.viewer.as_ref().map(|viewer| {
            let known = devices.iter().find(|peer| peer.key == viewer.key);
            known.map_or(&viewer.name, |peer| &peer.name).clone()
        });
        HostingState {
            is_on: state.port().is_some() || has_relay,
            problem: problem.map(|why| match has_relay {
                true => format!("Only over the internet right now: {why}"),
                false => format!("Couldn't start: {why}"),
            }),
            viewer,
            devices,
            is_pairing: state.is_pairing(),
            request: (state.asked.as_ref()).map(|asked| (asked.device.clone(), asked.code.clone())),
        }
    }

    /// Make sure that the owner is there before turning it on. `port`: [`crate::PORT`], or 0 for any.
    ///
    /// If it can't listen there, it tries again until it is turned off. Meanwhile devices can still come through the relay.
    pub fn start(&self, port: u16) {
        let inner = &self.0;
        {
            let mut state = inner.lock();
            if state.open.is_some() {
                return;
            }
            let turn = state.turn;
            let mut open = Open {
                door: None,
                problem: None,
                relay_seen: None,
                tasks: vec![inner.follow_devices()],
            };
            match inner.listen(port) {
                Ok(door) => open.door = Some(door),
                Err(why) => {
                    open.problem = Some(why.to_string());
                    open.tasks.push(inner.try_again(port, turn));
                }
            }
            state.open = Some(open);
        }
        inner.look_for_relay();
        inner.tell();
        inner.changed();
    }

    /// Turns it off, and sends the viewer and everyone at the door away.
    pub fn stop(&self) {
        let was_on = {
            let mut state = self.0.lock();
            state.turn += 1;
            state.pairing_ends = None;
            state.asked = None;
            for stranger in state.strangers.drain(..) {
                stranger.task.abort();
            }
            for (_, visit) in state.visitors.drain(..) {
                visit.abort();
            }
            state.open.take().is_some()
        };
        self.disconnect();
        if was_on {
            self.0.tell();
            self.0.changed();
        }
    }

    /// Where it listens, while it does.
    pub fn port(&self) -> Option<u16> {
        self.0.lock().port()
    }

    /// Sends the viewer away. It can come back.
    pub fn disconnect(&self) {
        if let Some(viewer) = &self.0.lock().viewer {
            viewer.sender.close();
        }
    }

    /// Lets one new device ask, for two minutes.
    pub fn open_pairing(&self) {
        let ends = Instant::now() + PAIRING_TIME;
        self.0.lock().pairing_ends = Some(ends);
        self.0.changed();
        let own = Arc::downgrade(&self.0);
        self.0.runtime.spawn(async move {
            sleep(PAIRING_TIME).await;
            let Some(own) = own.upgrade() else { return };
            let is_over = own.lock().pairing_ends.take_if(|now| *now == ends);
            if is_over.is_some() {
                own.changed();
            }
        });
    }

    pub fn close_pairing(&self) {
        self.settle(None, PairingAnswer::Closed);
    }

    /// Answers the `request` with this code. If that one is gone, nothing happens, because someone else may be asking by now.
    /// Make sure that the owner is there before allowing it: it gives that device lasting access.
    pub fn answer(&self, code: &str, answer: PairingAnswer) {
        self.settle(Some(code), answer);
    }

    fn settle(&self, code: Option<&str>, answer: PairingAnswer) {
        {
            let mut state = self.0.lock();
            let now = state.asked.as_ref().map(|asked| asked.code.as_str());
            if code.is_some() && code != now {
                return;
            }
            state.pairing_ends = None;
            if let Some(asked) = state.asked.take() {
                let _ = asked.answer.send(answer);
            }
        }
        self.0.changed();
    }

    /// Only one that was paired by hand, and only here: it doesn't hear of it, and stays trusted by its key. An empty name changes nothing.
    pub fn rename(&self, device: &[u8], name: &str) -> Result<(), Error> {
        self.0.setup.devices.rename(device, name)
    }

    /// If it is viewing this computer right now, that ends too.
    pub fn remove(&self, device: &[u8]) -> Result<(), Error> {
        self.0.setup.devices.remove(device)
    }

    /// Never call it for text a password manager marked as secret.
    pub fn send_clipboard(&self, text: String) {
        if let Some(viewer) = &self.0.lock().viewer {
            viewer.sender.send_clipboard(text);
        }
    }

    /// Someone is at the door, over this network or through the relay. Nobody gets further than [`HostAuthenticator`] without
    /// proof. `address`: where from, or [`RELAY`]. It keeps one of them from taking every place.
    pub fn welcome<S>(&self, stream: S, address: String)
    where
        S: AsyncRead + AsyncWrite + Send + 'static,
    {
        self.0.welcome(stream, address);
    }

    /// The same, for as long as this one exists. Doesn't keep it alive.
    pub fn door<S>(&self, address: &'static str) -> impl Fn(S) + Send + Sync + 'static
    where
        S: AsyncRead + AsyncWrite + Send + 'static,
    {
        let own = Arc::downgrade(&self.0);
        move |stream| {
            if let Some(own) = own.upgrade() {
                own.welcome(stream, address.into());
            }
        }
    }
}

impl Drop for Hosting {
    fn drop(&mut self) {
        self.stop();
    }
}

impl Inner {
    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Never while the state is locked: the app looks at it straight away.
    fn changed(&self) {
        self.setup.platform.changed();
    }

    /// Whoever calls it last tells the newest, so the system never hears the past.
    fn tell(&self) {
        let mut told = self.told.lock().unwrap_or_else(PoisonError::into_inner);
        let now = {
            let state = self.lock();
            (state.open.is_some(), state.port())
        };
        if told.0 != now.0 {
            self.setup.platform.chosen(now.0);
        }
        if told.1 != now.1 {
            self.setup.platform.listening(now.1);
        }
        *told = now;
    }

    fn listen(self: &Arc<Self>, port: u16) -> std::io::Result<Listening> {
        let _inside = self.runtime.enter();
        let listener = tcp::listen(port)?;
        let port = listener.local_addr()?.port();
        let own = Arc::downgrade(self);
        let door = self.runtime.spawn(async move {
            loop {
                let Ok((stream, address)) = listener.accept().await else {
                    // Such as too many open files. It passes.
                    sleep(Duration::from_millis(100)).await;
                    continue;
                };
                let Some(own) = own.upgrade() else { return };
                if tcp::prepare(&stream).is_ok() {
                    own.welcome(stream, address.ip().to_string());
                }
            }
        });
        Ok(Listening {
            port,
            task: door.abort_handle(),
        })
    }

    fn follow_devices(self: &Arc<Self>) -> AbortHandle {
        let (own, mut devices) = (Arc::downgrade(self), self.setup.devices.changes());
        let list = self.runtime.spawn(async move {
            while devices.changed().await.is_ok() {
                let Some(own) = own.upgrade() else { return };
                own.changed();
            }
        });
        list.abort_handle()
    }

    /// Maybe nobody sits at this computer. So it tries again by itself, less often each time.
    fn try_again(self: &Arc<Self>, port: u16, turn: u64) -> AbortHandle {
        let own = Arc::downgrade(self);
        let trying = self.runtime.spawn(async move {
            let mut pause = AGAIN;
            let mut due = Instant::now() + pause;
            loop {
                sleep(Duration::from_secs(1)).await;
                let Some(own) = own.upgrade() else { return };
                let mut is_new = own.look_for_relay();
                if Instant::now() >= due {
                    pause = (pause * 2).min(AGAIN_AT_MOST);
                    due = Instant::now() + pause;
                    let mut state = own.lock();
                    if state.turn != turn {
                        return;
                    }
                    let Some(open) = &mut state.open else { return };
                    let problem = match own.listen(port) {
                        Ok(door) => {
                            open.door = Some(door);
                            None
                        }
                        Err(why) => Some(why.to_string()),
                    };
                    is_new |= open.problem != problem;
                    open.problem = problem;
                }
                if is_new {
                    own.tell();
                    own.changed();
                }
                if own.lock().port().is_some() {
                    return;
                }
            }
        });
        trying.abort_handle()
    }

    /// Returns whether that made a difference.
    fn look_for_relay(&self) -> bool {
        // Never while the state is locked.
        let has_relay = self.setup.platform.has_relay();
        let mut state = self.lock();
        let Some(open) = &mut state.open else {
            return false;
        };
        let before = open.has_relay();
        if has_relay {
            open.relay_seen = Some(Instant::now());
        }
        before != open.has_relay()
            // It was forgotten since the last look.
            || (!before && open.relay_seen.take().is_some())
    }

    fn welcome<S>(self: &Arc<Self>, stream: S, address: String)
    where
        S: AsyncRead + AsyncWrite + Send + 'static,
    {
        let mut state = self.lock();
        if state.open.is_none() {
            return;
        }
        state.make_room(&address);
        let is_relayed = address == RELAY;
        let (id, own, turn) = (state.next(), self.clone(), state.turn);
        // It can't be done before it is on the list, because that needs the lock.
        let task = self.runtime.spawn(async move {
            let setup = &own.setup;
            let authenticator = HostAuthenticator {
                key: setup.key.clone(),
                viewer_key: setup.viewer_key.clone(),
                name: setup.name.clone(),
                look: setup.look.clone(),
                system: HostSystem::here(),
                devices: setup.devices.clone(),
                pin: setup.pin.clone(),
                prompts: Arc::new(AtDoor(own.clone(), id)),
                visits: Some(own.visits.clone()),
                timeout: OPEN_TIMEOUT,
            };
            let result = authenticator.authenticate(stream).await;
            // If it isn't there any more, it was sent away at the last moment.
            let is_welcome = {
                let mut state = own.lock();
                state.visitors.retain(|(visit, _)| *visit != id);
                let place = state.strangers.iter().position(|one| one.id == id);
                place.map(|place| state.strangers.remove(place)).is_some()
            };
            if let (Ok(opened), true) = (result, is_welcome) {
                if is_relayed {
                    opened.channel.sender.set_relayed();
                }
                own.serve(opened, turn).await;
            }
        });
        state.strangers.push(Stranger {
            id,
            address,
            task: task.abort_handle(),
            device: None,
        });
    }

    async fn serve(self: &Arc<Self>, opened: Opened, turn: u64) {
        let session = HostSession::new(opened);
        let id = {
            let mut state = self.lock();
            if state.open.is_none() || state.turn != turn {
                return;
            }
            let id = state.next();
            let viewer = Viewer {
                id,
                key: session.viewer.key.clone(),
                name: session.viewer.name.clone(),
                sender: session.sender(),
            };
            // One viewer at a time: the newest wins.
            if let Some(old) = state.viewer.replace(viewer) {
                old.sender.close();
            }
            id
        };
        self.changed();
        let sender = session.sender();
        self.setup.platform.show(session).await;
        // Also when it couldn't show anything.
        sender.close();
        self.lock().viewer.take_if(|viewer| viewer.id == id);
        self.changed();
    }
}

/// One of the strangers, by its number.
struct AtDoor(Arc<Inner>, u64);

#[async_trait::async_trait]
impl HostPrompts for AtDoor {
    async fn approve(&self, device: String, code: String) -> Result<PairingAnswer, PlatformError> {
        self.0.approve(device, code).await
    }

    fn is_typing_pin(&self, device: &[u8]) {
        self.0.lock().is_typing_pin(self.1, device);
    }

    /// It gives its place back: visits must not push out somebody who is typing a PIN.
    fn visit_may_go_on(&self) -> bool {
        let mut state = self.0.lock();
        let place = state.strangers.iter().position(|one| one.id == self.1);
        let Some(place) = place else {
            return false;
        };
        let visit = state.strangers.remove(place);
        state.visitors.push((visit.id, visit.task));
        true
    }
}

impl Inner {
    async fn approve(&self, device: String, code: String) -> Result<PairingAnswer, PlatformError> {
        let (id, answer) = {
            let mut state = self.lock();
            if !state.is_pairing() || state.asked.is_some() {
                return Ok(PairingAnswer::Closed);
            }
            let (id, (answer, answered)) = (state.next(), oneshot::channel());
            state.asked = Some(Asked {
                id,
                device,
                code,
                answer,
            });
            (id, answered)
        };
        self.changed();
        /// The other device may give up first. Then the question goes away.
        struct Question<'a>(&'a Inner, u64);
        impl Drop for Question<'_> {
            fn drop(&mut self) {
                let gone = (self.0.lock().asked).take_if(|asked| asked.id == self.1);
                if gone.is_some() {
                    self.0.changed();
                }
            }
        }
        let _question = Question(self, id);
        Ok(answer.await.unwrap_or(PairingAnswer::Closed))
    }
}
