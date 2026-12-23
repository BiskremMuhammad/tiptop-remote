//! Lets the owner's devices open this PC. Off until the owner turns it on. The same as `HostService` and `HostSession` on the Mac.

use std::{
    net::{Ipv4Addr, Ipv6Addr, SocketAddr},
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    time::{Duration, Instant},
};

use socket2::{Domain, Protocol, Socket, Type};
use tokio::{
    io::{AsyncRead, AsyncWrite},
    net::TcpListener,
    sync::oneshot,
    task::AbortHandle,
};
use windows::Win32::{
    Foundation::{CloseHandle, HANDLE},
    System::{
        Power::*,
        SystemServices::POWER_REQUEST_CONTEXT_VERSION,
        Threading::{POWER_REQUEST_CONTEXT_SIMPLE_STRING, REASON_CONTEXT, REASON_CONTEXT_0},
    },
};

use super::{
    capture::{Capture, main_screen},
    discovery::Announcement,
    encode::{ScreenEncoder, Screenshot, can_make},
    gpu::Gpu,
    input::Injector,
    start_media,
};
use crate::{
    Error, HostAuthenticator, HostPrompts, HostSession, OPEN_TIMEOUT, Opened, PairingAnswer, Peer,
    PlatformError, Sender, VideoSender,
    bindings::{Tiptop, runtime},
    tcp,
};

/// Connections that haven't proved anything yet, from one address and in all.
const STRANGERS: (usize, usize) = (3, 16);
const PAIRING_TIME: Duration = Duration::from_secs(120);

#[uniffi::export(foreign)]
pub trait HostEvents: Send + Sync {
    /// Something in `state` is different now.
    fn changed(&self) -> Result<(), PlatformError>;
    /// Text was copied on the device that is viewing this PC.
    fn clipboard(&self, text: String) -> Result<(), PlatformError>;
}

/// Everything there is to show.
#[derive(Debug, Clone, uniffi::Record)]
pub struct HostState {
    pub is_on: bool,
    pub problem: Option<String>,
    /// Who is viewing this PC.
    pub viewer: Option<String>,
    /// Paired by hand, or on the account.
    pub devices: Vec<Peer>,
    pub is_pairing: bool,
    pub request: Option<PairingRequest>,
}

/// A device wants to be added. Allow it only after the owner proved to be there.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PairingRequest {
    pub device: String,
    pub code: String,
}

#[derive(uniffi::Object)]
pub struct Host(Arc<Inner>);

struct Inner {
    tiptop: Arc<Tiptop>,
    look: String,
    events: Arc<dyn HostEvents>,
    state: Mutex<State>,
}

#[derive(Default)]
struct State {
    listening: Option<Listening>,
    problem: Option<String>,
    pairing_ends: Option<Instant>,
    asked: Option<Asked>,
    /// Oldest first.
    strangers: Vec<Stranger>,
    viewer: Option<Viewer>,
    count: u64,
}

struct Listening {
    task: AbortHandle,
    port: u16,
    _announcement: Option<Announcement>,
}

impl Drop for Listening {
    fn drop(&mut self) {
        self.task.abort();
    }
}

struct Asked {
    id: u64,
    request: PairingRequest,
    answer: oneshot::Sender<PairingAnswer>,
}

struct Stranger {
    id: u64,
    address: String,
    task: AbortHandle,
}

struct Viewer {
    id: u64,
    key: Vec<u8>,
    name: String,
    sender: Sender,
}

impl State {
    fn is_pairing(&self) -> bool {
        self.pairing_ends.is_some_and(|ends| ends > Instant::now())
    }

    fn next(&mut self) -> u64 {
        self.count += 1;
        self.count
    }
}

#[uniffi::export]
impl Host {
    /// `look`: such as `laptop-pro`, so that others can draw this PC.
    #[uniffi::constructor]
    pub fn new(tiptop: Arc<Tiptop>, look: String, events: Arc<dyn HostEvents>) -> Self {
        let inner = Arc::new(Inner {
            tiptop,
            look,
            events,
            state: Mutex::default(),
        });
        // Through the account's relay, from far away.
        let relayed = Arc::downgrade(&inner);
        inner.tiptop.on_call(move |stream| {
            if let Some(inner) = relayed.upgrade() {
                inner.welcome(stream, "relay".into());
            }
        });
        Self(inner)
    }

    pub fn state(&self) -> HostState {
        let state = self.0.lock();
        HostState {
            is_on: state.listening.is_some(),
            problem: state.problem.clone(),
            viewer: state.viewer.as_ref().map(|viewer| viewer.name.clone()),
            devices: self.0.tiptop.devices.all(),
            is_pairing: state.is_pairing(),
            request: state.asked.as_ref().map(|asked| asked.request.clone()),
        }
    }

    /// Ask for Windows Hello before the owner turns it on. `port`: the usual one, or 0 for any.
    pub fn start(&self, port: u16) {
        let inner = &self.0;
        {
            let mut state = inner.lock();
            if state.listening.is_some() {
                return;
            }
            state.problem = None;
            match inner.listen(port) {
                Ok(listening) => state.listening = Some(listening),
                Err(error) => state.problem = Some(error.to_string()),
            }
        }
        inner.changed();
    }

    /// Where it listens, once it does.
    pub fn port(&self) -> Option<u16> {
        self.0.lock().listening.as_ref().map(|own| own.port)
    }

    pub fn stop(&self) {
        {
            let mut state = self.0.lock();
            state.listening = None;
            state.pairing_ends = None;
            state.asked = None;
            for stranger in state.strangers.drain(..) {
                stranger.task.abort();
            }
        }
        self.disconnect();
        self.0.changed();
    }

    /// Sends the viewer away.
    pub fn disconnect(&self) {
        if let Some(viewer) = &self.0.lock().viewer {
            viewer.sender.close();
        }
    }

    /// Lets one new device ask, for two minutes.
    pub fn open_pairing(&self) {
        self.0.lock().pairing_ends = Some(Instant::now() + PAIRING_TIME);
        self.0.changed();
    }

    pub fn close_pairing(&self) {
        self.answer(PairingAnswer::Closed);
    }

    /// Ask for Windows Hello before `allow`: adding a device gives it lasting access.
    pub fn answer_request(&self, allow: bool) {
        self.answer(if allow {
            PairingAnswer::Allow
        } else {
            PairingAnswer::Decline
        });
    }

    pub fn remove(&self, device: Vec<u8>) -> Result<(), Error> {
        self.0.tiptop.devices.remove(&device)?;
        self.devices_changed();
        Ok(())
    }

    /// The account's list may have changed: a device that isn't on it any more has to go.
    pub fn devices_changed(&self) {
        if let Some(viewer) = &self.0.lock().viewer
            && self.0.tiptop.devices.peer(&viewer.key).is_none()
        {
            viewer.sender.close();
        }
        self.0.changed();
    }

    /// Never call it for text marked as sensitive.
    pub fn send_clipboard(&self, text: String) {
        if let Some(viewer) = &self.0.lock().viewer {
            viewer.sender.send_clipboard(text);
        }
    }
}

impl Host {
    fn answer(&self, answer: PairingAnswer) {
        {
            let mut state = self.0.lock();
            state.pairing_ends = None;
            if let Some(asked) = state.asked.take() {
                let _ = asked.answer.send(answer);
            }
        }
        self.0.changed();
    }
}

impl Drop for Host {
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
        let _ = self.events.changed();
    }

    fn listen(self: &Arc<Self>, port: u16) -> Result<Listening, Error> {
        let problem = |error: std::io::Error| Error::Platform {
            why: format!("Couldn't start: {error}"),
        };
        let runtime = runtime()?;
        let _inside = runtime.enter();
        let listener = bind(port).map_err(problem)?;
        let port = listener.local_addr().map_err(problem)?.port();
        let own = Arc::downgrade(self);
        let task = runtime.spawn(async move {
            loop {
                let Ok((stream, address)) = listener.accept().await else {
                    tokio::time::sleep(Duration::from_millis(100)).await;
                    continue;
                };
                let Some(own) = own.upgrade() else { return };
                if tcp::prepare(&stream).is_ok() {
                    own.welcome(stream, address.ip().to_string());
                }
            }
        });
        let id = crate::peers::id(&self.tiptop.device_key.public_key()?);
        Ok(Listening {
            task: task.abort_handle(),
            port,
            _announcement: Announcement::start(&self.tiptop.name, port, &id, &self.look),
        })
    }

    /// Someone is at the door. Nobody gets further than `HostAuthenticator` without proof.
    fn welcome<S>(self: &Arc<Self>, stream: S, address: String)
    where
        S: AsyncRead + AsyncWrite + Send + 'static,
    {
        let Ok(runtime) = runtime() else { return };
        let mut state = self.lock();
        if state.listening.is_none() {
            return;
        }
        // Bounds what someone on the network can tie up without proving anything.
        // The oldest gives way, so idle connections can't lock the owner out.
        let same = |stranger: &Stranger| stranger.address == address;
        let too_many = if state.strangers.iter().filter(|one| same(one)).count() >= STRANGERS.0 {
            state.strangers.iter().position(same)
        } else {
            (state.strangers.len() >= STRANGERS.1).then_some(0)
        };
        if let Some(oldest) = too_many {
            state.strangers.remove(oldest).task.abort();
        }
        let (id, own) = (state.next(), self.clone());
        // It can't run before it is on the list, because its first step needs the lock.
        let task = runtime.spawn(async move {
            let authenticator = HostAuthenticator {
                key: own.tiptop.device_key.clone(),
                name: own.tiptop.name.clone(),
                look: Some(own.look.clone()),
                devices: own.tiptop.devices.clone(),
                pin: own.tiptop.pin.clone(),
                prompts: own.clone(),
                timeout: OPEN_TIMEOUT,
            };
            let result = authenticator.authenticate(stream).await;
            own.lock().strangers.retain(|one| one.id != id);
            if let Ok(opened) = result {
                own.serve(opened).await;
            }
        });
        state.strangers.push(Stranger {
            id,
            address,
            task: task.abort_handle(),
        });
    }

    async fn serve(self: &Arc<Self>, opened: Opened) {
        let session = HostSession::new(opened);
        let id = {
            let mut state = self.lock();
            // It may have been turned off, or the device removed, in the meantime.
            if state.listening.is_none() || self.tiptop.devices.peer(&session.viewer.key).is_none()
            {
                return;
            }
            // One viewer at a time: the newest wins.
            if let Some(old) = &state.viewer {
                old.sender.close();
            }
            let id = state.next();
            state.viewer = Some(Viewer {
                id,
                key: session.viewer.key.clone(),
                name: session.viewer.name.clone(),
                sender: session.sender(),
            });
            id
        };
        self.changed();
        self.show_screen(session).await;
        {
            let mut state = self.lock();
            if state.viewer.as_ref().is_some_and(|viewer| viewer.id == id) {
                state.viewer = None;
            }
        }
        self.changed();
    }

    /// Until the viewer leaves or something breaks.
    async fn show_screen(&self, session: HostSession) {
        let sender = session.sender();
        let started = tokio::task::spawn_blocking(move || start_screen(sender)).await;
        let Ok(Ok((video, capture))) = started else {
            return;
        };
        let _awake = Awake::new(true);
        let events = self.events.clone();
        let mut input = Injector::new(move |text| {
            let _ = events.clipboard(text);
        });
        let _ = session.run(&video, &mut input).await;
        // Waits for its thread.
        let _ = tokio::task::spawn_blocking(move || drop(capture)).await;
    }
}

type Started = (Arc<VideoSender<Screenshot>>, Capture);

fn start_screen(sender: Sender) -> Result<Started, Box<dyn std::error::Error + Send + Sync>> {
    start_media()?;
    let (adapter, output) = main_screen()?;
    let gpu = Arc::new(Gpu::new(Some(&windows::core::Interface::cast(&adapter)?))?);
    let codec = if can_make("hevc") { "hevc" } else { "h264" };
    let video = Arc::new(VideoSender::start(
        ScreenEncoder::new(gpu.clone(), codec),
        sender,
    )?);
    let newest = video.clone();
    let capture = Capture::start(gpu, output, move |picture| newest.submit(picture))?;
    Ok((video, capture))
}

/// IPv6 and IPv4 at once, or only IPv4 where the other is turned off.
fn bind(port: u16) -> std::io::Result<TcpListener> {
    let open = |domain, address: SocketAddr| {
        let socket = Socket::new(domain, Type::STREAM, Some(Protocol::TCP))?;
        if domain == Domain::IPV6 {
            socket.set_only_v6(false)?;
        }
        socket.set_nonblocking(true)?;
        socket.bind(&address.into())?;
        socket.listen(16)?;
        TcpListener::from_std(socket.into())
    };
    open(Domain::IPV6, (Ipv6Addr::UNSPECIFIED, port).into())
        .or_else(|_| open(Domain::IPV4, (Ipv4Addr::UNSPECIFIED, port).into()))
}

#[async_trait::async_trait]
impl HostPrompts for Inner {
    async fn approve(&self, device: String, code: String) -> Result<PairingAnswer, PlatformError> {
        let (id, answer) = {
            let mut state = self.lock();
            if !state.is_pairing() || state.asked.is_some() {
                return Ok(PairingAnswer::Closed);
            }
            let (id, (answer, answered)) = (state.next(), oneshot::channel());
            let request = PairingRequest { device, code };
            state.asked = Some(Asked {
                id,
                request,
                answer,
            });
            (id, answered)
        };
        self.changed();
        /// The viewer may give up first. Then the question goes away.
        struct Question<'a>(&'a Inner, u64);
        impl Drop for Question<'_> {
            fn drop(&mut self) {
                let gone = {
                    let mut state = self.0.lock();
                    let own = state.asked.as_ref().is_some_and(|asked| asked.id == self.1);
                    own.then(|| state.asked.take()).is_some()
                };
                if gone {
                    self.0.changed();
                }
            }
        }
        let _question = Question(self, id);
        Ok(answer.await.unwrap_or(PairingAnswer::Closed))
    }
}

/// A sleeping PC can't be opened.
pub struct Awake(HANDLE);

unsafe impl Send for Awake {}
unsafe impl Sync for Awake {}

impl Awake {
    /// `screen`: also keeps the screen on, for while someone is viewing it.
    pub fn new(screen: bool) -> Option<Self> {
        let mut why: Vec<u16> = "Tiptop: your devices can open this PC\0"
            .encode_utf16()
            .collect();
        let context = REASON_CONTEXT {
            Version: POWER_REQUEST_CONTEXT_VERSION,
            Flags: POWER_REQUEST_CONTEXT_SIMPLE_STRING,
            Reason: REASON_CONTEXT_0 {
                SimpleReasonString: windows::core::PWSTR(why.as_mut_ptr()),
            },
        };
        unsafe {
            let own = Self(PowerCreateRequest(&context).ok()?);
            PowerSetRequest(own.0, PowerRequestSystemRequired).ok()?;
            if screen {
                PowerSetRequest(own.0, PowerRequestDisplayRequired).ok()?;
            }
            Some(own)
        }
    }
}

impl Drop for Awake {
    fn drop(&mut self) {
        // Closing it takes the requests back.
        let _ = unsafe { CloseHandle(self.0) };
    }
}

#[cfg(all(test, feature = "demo"))]
mod tests {
    use std::sync::mpsc;

    use super::*;
    use crate::{
        PinAnswer, PinQuestion, SessionEvents, ViewerPrompts,
        bindings::Session,
        windows::demo::{Memory, SoftKey},
    };

    struct News(mpsc::Sender<()>);

    impl HostEvents for News {
        fn changed(&self) -> Result<(), PlatformError> {
            let _ = self.0.send(());
            Ok(())
        }
        fn clipboard(&self, _: String) -> Result<(), PlatformError> {
            Ok(())
        }
    }

    /// Someone who says yes to the code.
    struct Person;

    #[async_trait::async_trait]
    impl ViewerPrompts for Person {
        async fn ask_pin(&self, _: String, _: PinQuestion) -> Result<PinAnswer, PlatformError> {
            Ok(PinAnswer::Cancel)
        }
        async fn confirm_code(&self, _: String, code: String) -> Result<bool, PlatformError> {
            assert_eq!(code.len(), 6);
            Ok(true)
        }
    }

    impl SessionEvents for Person {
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

    fn device(name: &str) -> Arc<Tiptop> {
        let key = || SoftKey::new(true).unwrap();
        let storage = Arc::new(Memory::default());
        Arc::new(Tiptop::new(name.into(), key(), key(), storage).unwrap())
    }

    fn open(who: &Arc<Tiptop>, port: u16, key: Option<Vec<u8>>) -> Result<Session, Error> {
        let (address, person) = ("127.0.0.1".into(), Arc::new(Person));
        runtime()?.block_on(who.open(address, port, key, person.clone(), person))
    }

    /// The whole way between two of these apps: this machine's real screen, over TCP.
    #[test]
    fn only_a_device_the_owner_allowed_sees_this_screen() {
        if start_media().is_err() || main_screen().is_err() {
            return println!("No screen here");
        }
        let (send, news) = mpsc::channel();
        let (pc, laptop) = (device("Office PC"), device("Laptop"));
        let host = Host::new(pc, "tower-classic".into(), Arc::new(News(send)));
        host.start(0);
        let port = host.port().expect("it listens");
        // Nobody opened pairing.
        assert!(open(&laptop, port, None).is_err());

        host.open_pairing();
        let session = std::thread::scope(|scope| {
            let pairing = scope.spawn(|| open(&laptop, port, None));
            while host.state().request.is_none() {
                news.recv_timeout(Duration::from_secs(10)).unwrap();
            }
            assert_eq!(host.state().request.unwrap().device, "Laptop");
            host.answer_request(true);
            pairing.join().unwrap().unwrap()
        });
        assert!(!host.state().is_pairing);
        let picture = session.next_picture().expect("a picture of this screen");
        assert!(picture.is_keyframe && picture.format.is_some());
        assert!(session.read_picture().is_some_and(|data| !data.is_empty()));
        assert_eq!(host.state().viewer.as_deref(), Some("Laptop"));

        // Opened once more, now as a known device. The newest wins, so the first one ends.
        let again = open(&laptop, port, Some(session.host().key)).unwrap();
        while session.next_picture().is_some() {}
        assert!(again.next_picture().is_some());

        // Removed: gone at once, and it can't come back.
        host.remove(host.state().devices[0].key.clone()).unwrap();
        while again.next_picture().is_some() {}
        assert!(open(&laptop, port, Some(session.host().key)).is_err());
        host.stop();
        assert!(open(&laptop, port, Some(session.host().key)).is_err());
    }
}
