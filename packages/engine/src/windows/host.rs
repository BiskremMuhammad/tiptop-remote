//! Lets the owner's devices open this PC: what Windows does its own way. Everything else is in `hosting.rs`.

use std::{
    path::PathBuf,
    sync::{Arc, Mutex, MutexGuard, PoisonError, Weak},
    thread,
    time::{Duration, Instant},
};

use tokio::time::timeout_at;
use windows::Win32::{
    Foundation::{CloseHandle, HANDLE},
    System::{
        Power::*,
        SystemServices::POWER_REQUEST_CONTEXT_VERSION,
        Threading::{POWER_REQUEST_CONTEXT_SIMPLE_STRING, REASON_CONTEXT, REASON_CONTEXT_0},
    },
};

use super::{
    capture::main_screen,
    discovery::Announcement,
    displays::{Captures, Card, seen, small_picture, text},
    encode::{ScreenEncoder, Screenshot, can_make},
    input::{Injector, wake_screen},
    start_media,
    steps::{self, answer, step},
    wallpaper::Sharing,
};
use crate::{
    Error, FileTransfers, H264, HEVC, HostPlatform, HostSession, Hosting, PairingAnswer, Peer,
    PlatformError, Previews, Screens, Seen, Sender, VideoSender, bindings::Tiptop,
};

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
pub struct Host(Hosting, Arc<Pc>, Mutex<Option<Sharing>>);

#[uniffi::export]
impl Host {
    /// `look`: such as `laptop-pro`, so that others can draw this PC.
    #[uniffi::constructor]
    pub fn new(
        tiptop: Arc<Tiptop>,
        look: String,
        events: Arc<dyn HostEvents>,
    ) -> Result<Self, Error> {
        let pc = Arc::new(Pc {
            name: tiptop.name.clone(),
            id: crate::peers::id(&tiptop.device_key.public_key()?),
            look: look.clone(),
            events,
            announcement: Mutex::default(),
            inbox: tiptop.inbox.clone(),
            files: Mutex::default(),
            previews: Previews::new(small_picture),
        });
        let hosting = tiptop.hosting(Some(look), pc.clone())?;
        Ok(Self(hosting, pc, Mutex::default()))
    }

    pub fn state(&self) -> HostState {
        let state = self.0.state();
        HostState {
            is_on: state.is_on,
            problem: state.problem,
            viewer: state.viewer,
            devices: state.devices,
            is_pairing: state.is_pairing,
            request: state
                .request
                .map(|(device, code)| PairingRequest { device, code }),
        }
    }

    /// Ask for Windows Hello before the owner turns it on. `port`: the usual one, or 0 for any.
    pub fn start(&self, port: u16) {
        self.0.start(port);
    }

    /// Where it listens, once it does.
    pub fn port(&self) -> Option<u16> {
        self.0.port()
    }

    /// Also stops looking at the wallpaper, which nobody can get any more. Say `share_wallpaper` again before the next `start`.
    pub fn stop(&self) {
        self.0.stop();
        self.share_wallpaper(false);
    }

    /// Sends the viewer away.
    pub fn disconnect(&self) {
        self.0.disconnect();
    }

    /// Lets one new device ask, for two minutes.
    pub fn open_pairing(&self) {
        self.0.open_pairing();
    }

    pub fn close_pairing(&self) {
        self.0.close_pairing();
    }

    /// `code` is the one the person compared. Ask for Windows Hello before `allow`: adding a device gives it lasting access.
    pub fn answer_request(&self, code: String, allow: bool) {
        let answer = if allow {
            PairingAnswer::Allow
        } else {
            PairingAnswer::Decline
        };
        self.0.answer(&code, answer);
    }

    /// Whether the owner's other devices get this PC's wallpaper, for its picture there. Only the wallpaper: no windows and no
    /// icons. Call it before `start`; until the first call they get no answer.
    pub fn share_wallpaper(&self, on: bool) {
        let mut sharing = self.2.lock().unwrap_or_else(PoisonError::into_inner);
        if !on {
            *sharing = None;
            self.0.show_wallpaper(None);
            // Somebody may have half of it.
            self.0.visits().end_all();
        } else if sharing.is_none() {
            *sharing = Sharing::start(self.0.visits()).ok();
        }
    }

    /// Only one that was paired by hand, and only here: it doesn't hear of it, and stays trusted by its key. An empty name changes nothing.
    /// One on the account: `AccountService::rename_device`.
    pub fn rename(&self, device: Vec<u8>, name: String) -> Result<(), Error> {
        self.0.rename(&device, &name)
    }

    /// If it is viewing this PC right now, that ends too.
    pub fn remove(&self, device: Vec<u8>) -> Result<(), Error> {
        self.0.remove(&device)
    }

    /// Never call it for text marked as sensitive.
    pub fn send_clipboard(&self, text: String) {
        self.0.send_clipboard(text);
    }

    /// These files were just copied on this PC. Whoever is viewing it can fetch them. An empty list takes that back.
    pub fn files_copied(&self, paths: Vec<String>) {
        if let Some(files) = self.1.files().upgrade() {
            files.copied(paths.into_iter().map(PathBuf::from).collect());
        }
    }
}

struct Pc {
    name: String,
    id: String,
    look: String,
    events: Arc<dyn HostEvents>,
    announcement: Mutex<Option<Announcement>>,
    inbox: Arc<Mutex<Option<PathBuf>>>,
    /// Of whoever is viewing this PC.
    files: Mutex<Weak<FileTransfers>>,
    /// For everybody who is viewing it.
    previews: Arc<Previews>,
}

impl Pc {
    fn files(&self) -> MutexGuard<'_, Weak<FileTransfers>> {
        self.files.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn start_files(&self, sender: Sender) -> Option<Arc<FileTransfers>> {
        let inbox = self.inbox.lock().unwrap_or_else(PoisonError::into_inner);
        let files = FileTransfers::start(sender, true, inbox.clone()?, |_| {});
        let files = Arc::new(files.ok()?);
        *self.files() = Arc::downgrade(&files);
        Some(files)
    }
}

#[async_trait::async_trait]
impl HostPlatform for Pc {
    fn changed(&self) {
        let _ = self.events.changed();
    }

    fn listening(&self, port: Option<u16>) {
        let mut own = self
            .announcement
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        *own = port.and_then(|port| Announcement::start(&self.name, port, &self.id, &self.look));
    }

    /// Only for a device that was let in, so nobody else can light the screen.
    async fn show(&self, mut session: HostSession) {
        steps::begin();
        // The request keeps the screen on until the session ends. It doesn't turn one on that is off.
        let _awake = Awake::new(true, "a device is viewing this PC");
        wake_screen();
        let (sender, is_over) = (session.sender(), session.is_over());
        let starting = tokio::task::spawn_blocking(move || start_screen(sender, is_over));
        let (video, screens, captures) =
            match timeout_at(session.first_picture_until(), starting).await {
                Ok(Ok(Ok(started))) => started,
                failed => {
                    step(&match failed {
                        Ok(Ok(Err(error))) => format!("FAILED to start: {}", number(&*error)),
                        Ok(_) => "FAILED to start: it broke off".into(),
                        // It can't be stopped. When it goes on, it sees that the session is over.
                        Err(_) => "FAILED to start: it takes too long".into(),
                    });
                    return session.sender().no_picture();
                }
            };
        session.files = self.start_files(session.sender());
        session.screens = Some(screens);
        session.previews = Some(self.previews.clone());
        let events = self.events.clone();
        let mut input = Injector::new(move |text| {
            let _ = events.clipboard(text);
        });
        // It closes the connection before anything else happens here.
        let why = session.run(&video, &mut input).await;
        step(&format!(
            "ended: {}, pictures: {:?}",
            kind(&why),
            video.stage()
        ));
        // Waits for its thread.
        let _ = tokio::task::spawn_blocking(move || drop(captures)).await;
    }
}

/// A viewer waits 15 seconds for the first picture, and the first encoder can take some of them.
const SCREEN_COMES: Duration = Duration::from_secs(10);

/// Until it works, or the last error once that takes too long or nobody waits any more.
fn keep_trying<T, E>(
    at_most: Duration,
    is_over: &impl Fn() -> bool,
    mut attempt: impl FnMut() -> Result<T, E>,
) -> Result<T, E> {
    let start = Instant::now();
    loop {
        match attempt() {
            Err(_) if start.elapsed() < at_most && !is_over() => {
                thread::sleep(Duration::from_millis(100))
            }
            result => return result,
        }
    }
}

/// Without its words: see `steps`.
fn number(error: &(dyn std::error::Error + 'static)) -> String {
    let own = error.downcast_ref::<windows::core::Error>();
    own.map_or("not Windows' error".into(), |error| {
        answer::<()>(&Err(error.clone()))
    })
}

/// Only which one it is, such as `Closed`. Some have words inside.
fn kind(error: &Error) -> String {
    let all = format!("{error:?}");
    all.chars()
        .take_while(char::is_ascii_alphanumeric)
        .collect()
}

type Started = (Arc<VideoSender<Screenshot>>, Arc<Screens>, Captures);

fn start_screen(
    sender: Sender,
    is_over: impl Fn() -> bool,
) -> Result<Started, Box<dyn std::error::Error + Send + Sync>> {
    step("starts Media Foundation");
    start_media()?;
    step("looks for the screen");
    // Some screens aren't there at all while they are off, and take some seconds to come back.
    let (card, place) = keep_trying(SCREEN_COMES, &is_over, || {
        let (adapter, output) = main_screen()?;
        let card = Card::new(&adapter)?;
        let (about, place) = unsafe { (adapter.GetDesc1()?, output.GetDesc()?) };
        let screen = place.DesktopCoordinates;
        step(&format!(
            "{}x{} on {}, video on the card: {}",
            screen.right - screen.left,
            screen.bottom - screen.top,
            text(&about.Description),
            card.gpu().manager.is_some()
        ));
        windows::core::Result::Ok((card, place))
    })?;
    // Every viewer can show both, or asks for the other one.
    let codec = if can_make(HEVC) { HEVC } else { H264 };
    step(&format!("chose {codec}"));
    // Not even one picture for a device that was removed meanwhile, and no list either.
    if is_over() {
        return Err("It ended before the screen was there".into());
    }
    let (name, mut all) = (text(&place.DeviceName), seen());
    if all.is_empty() {
        let at = place.DesktopCoordinates;
        all.push(Seen {
            key: None,
            handle: name.clone(),
            x: at.left,
            y: at.top,
            width: at.right.abs_diff(at.left),
            height: at.bottom.abs_diff(at.top),
        });
    }
    step(&format!("{} displays", all.len()));
    // Before the first picture.
    let screens = Screens::begin(&sender, all, &name);
    let encoder = ScreenEncoder::new(card.gpu(), codec);
    let video = Arc::new(VideoSender::start(encoder, sender)?);
    let captures = Captures::start(screens.clone(), video.clone(), card)?;
    Ok((video, screens, captures))
}

/// A sleeping PC can't be opened. Only keeps things on: see `wake_screen`.
pub struct Awake(HANDLE);

unsafe impl Send for Awake {}
unsafe impl Sync for Awake {}

impl Awake {
    /// `screen`: also keeps the screen on, for while someone looks at it. `why`: for whoever asks Windows what keeps this PC awake.
    pub fn new(screen: bool, why: &str) -> Option<Self> {
        let mut why: Vec<u16> = format!("Tiptop: {why}\0").encode_utf16().collect();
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
    use std::{sync::mpsc, time::Duration};

    use super::*;
    use crate::{
        PinAnswer, PinQuestion, SessionEvents, ViewerPrompts,
        bindings::{Session, runtime},
        message::DenialReason,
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
        fn files_copied(&self, _: u32, _: u32, _: String) -> Result<(), PlatformError> {
            Ok(())
        }
        fn displays(&self, _: Vec<crate::Display>) -> Result<(), PlatformError> {
            Ok(())
        }
        fn preview(&self, _: u32, _: Option<crate::SmallPicture>) -> Result<(), PlatformError> {
            Ok(())
        }
        fn files_moved(&self, _: crate::FileProgress) -> Result<(), PlatformError> {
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

    fn open(who: &Arc<Tiptop>, port: u16, key: Vec<u8>) -> Result<Session, Error> {
        let (address, person) = (Some("127.0.0.1".into()), Arc::new(Person));
        runtime()?.block_on(who.open_host(key, address, port, person.clone(), person))
    }

    fn pair(who: &Arc<Tiptop>, port: u16, id: &str) -> Result<Session, Error> {
        let (address, person) = ("127.0.0.1".into(), Arc::new(Person));
        runtime()?.block_on(who.pair(id.into(), address, port, person.clone(), person))
    }

    #[test]
    fn a_screen_that_comes_late_is_waited_for_but_not_for_ever() {
        let mut tries = 0;
        let late = keep_trying(Duration::from_secs(60), &|| false, || {
            tries += 1;
            if tries < 3 { Err("off") } else { Ok("on") }
        });
        assert_eq!((late, tries), (Ok("on"), 3));
        let off = || Err::<(), _>("off");
        let never = keep_trying(Duration::from_millis(50), &|| false, off);
        assert_eq!(never, Err("off"));
        // Nobody waits any more.
        let start = Instant::now();
        assert!(keep_trying(Duration::from_secs(60), &|| true, off).is_err());
        assert!(start.elapsed() < Duration::from_secs(30));
    }

    #[test]
    fn what_is_written_down_about_an_error_has_no_words() {
        let secret = Error::Platform {
            why: "C:\\Users\\Somebody".into(),
        };
        assert_eq!(kind(&secret), "Platform");
        assert_eq!(kind(&Error::Closed), "Closed");
        let own: Box<dyn std::error::Error + Send + Sync> = "C:\\Users\\Somebody".into();
        assert_eq!(number(&*own), "not Windows' error");
        use windows::Win32::Graphics::Dxgi::DXGI_ERROR_NOT_FOUND;
        assert_eq!(
            number(&windows::core::Error::from(DXGI_ERROR_NOT_FOUND)),
            "887A0002"
        );
    }

    #[test]
    fn turned_off_nothing_looks_at_the_wallpaper() {
        let (send, _news) = mpsc::channel();
        let host = Host::new(device("PC"), "tower-classic".into(), Arc::new(News(send))).unwrap();
        let is_looking = || host.2.lock().unwrap().is_some();
        for _ in 0..2 {
            host.share_wallpaper(true);
            host.start(0);
            assert!(is_looking());
            host.stop();
            assert!(!is_looking());
        }
    }

    /// The whole way between two of these apps: this machine's real screen, over TCP.
    #[test]
    fn only_a_device_the_owner_allowed_sees_this_screen() {
        if start_media().is_err() || main_screen().is_err() {
            return println!("No screen here");
        }
        let (send, news) = mpsc::channel();
        let (pc, laptop) = (device("Office PC"), device("Laptop"));
        let id = crate::peers::id(&pc.device_key.public_key().unwrap());
        let host = Host::new(pc, "tower-classic".into(), Arc::new(News(send))).unwrap();
        host.start(0);
        let port = host.port().expect("it listens");
        // Nobody opened pairing.
        let refused = pair(&laptop, port, &id).err();
        // This pretend key signs for so long that the PC may have hung up before the laptop reads the refusal.
        const CLOSED: DenialReason = DenialReason::PairingClosed;
        assert!(
            matches!(
                refused,
                Some(Error::Denied { reason: CLOSED } | Error::Closed)
            ),
            "{refused:?}"
        );

        host.open_pairing();
        let session = std::thread::scope(|scope| {
            let pairing = scope.spawn(|| pair(&laptop, port, &id));
            while host.state().request.is_none() {
                news.recv_timeout(Duration::from_secs(10)).unwrap();
            }
            let request = host.state().request.unwrap();
            assert_eq!(request.device, "Laptop");
            host.answer_request(request.code, true);
            pairing.join().unwrap().unwrap()
        });
        assert!(!host.state().is_pairing);
        let picture = session.next_picture().expect("a picture of this screen");
        assert!(picture.is_keyframe && picture.format.is_some());
        assert!(session.read_picture().is_some_and(|data| !data.is_empty()));
        assert_eq!(host.state().viewer.as_deref(), Some("Laptop"));

        // Opened once more, now as a known device. The newest wins, so the first one ends.
        let again = open(&laptop, port, session.host().key).unwrap();
        while session.next_picture().is_some() {}
        assert!(again.next_picture().is_some());

        // Removed: gone at once, and it can't come back.
        host.remove(host.state().devices[0].key.clone()).unwrap();
        while again.next_picture().is_some() {}
        assert!(open(&laptop, port, session.host().key).is_err());
        host.stop();
        assert!(open(&laptop, port, session.host().key).is_err());
    }
}
