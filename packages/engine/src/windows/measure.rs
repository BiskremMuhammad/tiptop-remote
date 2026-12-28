//! Writes down when each step of showing this PC's screen happens, when it is opened several times. For `examples/screen_timing.rs`,
//! never in a release. It runs what a device that opens this PC runs, with both ends in this program: no network and no saved keys.
//! Nothing of what is on the screen is written down. Some pictures stay in memory for a moment, to try Windows' decoder.

use std::{
    cell::RefCell,
    ffi::c_void,
    fs::File,
    io::Write,
    path::Path,
    process::Command,
    sync::{
        Arc, Mutex, MutexGuard, OnceLock, PoisonError,
        atomic::{AtomicBool, AtomicU8, AtomicU32, Ordering::Relaxed},
    },
    thread,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

use tokio::time::{interval, timeout};
use windows::{
    Win32::{
        Foundation::*,
        Graphics::{Dxgi::*, Gdi::*},
        Media::MediaFoundation::{MFT_CATEGORY_VIDEO_ENCODER, MFT_ENUM_FLAG_HARDWARE},
        System::{
            Power::{
                DEVICE_NOTIFY_SUBSCRIBE_PARAMETERS, POWERBROADCAST_SETTING,
                PowerSettingRegisterNotification,
            },
            StationsAndDesktops::*,
            SystemServices::GUID_CONSOLE_DISPLAY_STATE,
            Threading::{
                GetCurrentProcess, GetCurrentThread, GetCurrentThreadId, GetProcessTimes,
                GetThreadTimes,
            },
        },
        UI::{
            HiDpi::{DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2, SetProcessDpiAwarenessContext},
            WindowsAndMessaging::*,
        },
    },
    core::{Result as Answer, w},
};

use super::{
    decode::{Decoder, can_show, find, format},
    demo::{Memory, SoftKey},
    gpu::Gpu,
    host::{Awake, plain_pc},
    rates::{Page, compare, scrolled, use_pauses},
};
use crate::{
    Channel, Error, H264, HEVC, HostSession, Opened, PeerStore, SigningKey,
    bindings::runtime,
    channel::decode,
    message::{MessageType, VideoAck, VideoConfig, VideoRequest},
    video::{EACH, Picture},
};

/// Time to let go of the mouse.
const HANDS_OFF: Duration = Duration::from_secs(5);
const DARK: Duration = Duration::from_secs(15);
/// How long an opening waits for the graphics card's encoder.
const FOR_CARD: Duration = Duration::from_secs(45);
/// Without one there is nothing to wait for.
const WITHOUT_CARD: Duration = Duration::from_secs(6);
/// Three times still and then moving again, each within a minute of the last one: after three slow pictures like that the card's
/// encoder is given up.
const NAPS: &[(What, u64)] = &[
    (What::Nothing, 35),
    (What::Window, 3),
    (What::Nothing, 35),
    (What::Window, 3),
    (What::Nothing, 35),
    (What::Window, 3),
    (What::Pointer, 10),
];
/// Through the relay: a page scrolls and stops, and only then the repeats begin.
const STOPS: &[(What, u64)] = &[(What::Page, 3), (What::Nothing, 6), (What::Cursor, 10)];
const BETWEEN: Duration = Duration::from_secs(1);
/// All from the start of the program: nothing new begins, openings end, processes end by themselves, and are ended.
const LAST: Duration = Duration::from_secs(850);
const LEAVES: Duration = Duration::from_secs(870);
const ENDS: Duration = Duration::from_secs(880);
const IS_ENDED: Duration = Duration::from_secs(885);
/// A pause that is worth a line.
const PAUSE: Duration = Duration::from_millis(100);

/// When it began, and where it writes.
static BOOK: OnceLock<(SystemTime, Mutex<File>)> = OnceLock::new();
/// What Windows says about the screen: 0 off, 1 on, 2 dimmed.
static SCREEN: AtomicU32 = AtomicU32::new(u32::MAX);
static OWN_DEVICE: AtomicBool = AtomicBool::new(false);
/// Everything waits for the card's encoder, as before `changeover.rs`.
static CARD_ALONE: AtomicBool = AtomicBool::new(false);
/// Since when the card's encoder makes the pictures, or could.
static READY: Mutex<Option<Instant>> = Mutex::new(None);
static COPIED: Mutex<Option<Instant>> = Mutex::new(None);

thread_local! {
    /// What the encoder gave last on this thread, before anything is taken out.
    static RAW: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
    /// How long this thread took for each picture that it read back from the graphics card, in milliseconds.
    static READS: RefCell<Vec<f64>> = const { RefCell::new(Vec::new()) };
}

fn lock<T>(it: &Mutex<T>) -> MutexGuard<'_, T> {
    it.lock().unwrap_or_else(PoisonError::into_inner)
}

pub fn keep_raw(stream: &[u8]) {
    RAW.replace(stream.to_vec());
}

pub fn take_raw() -> Vec<u8> {
    RAW.take()
}

/// The card's encoder gets a Direct3D device of its own. It never takes over then.
pub fn uses_own_device() -> bool {
    OWN_DEVICE.load(Relaxed)
}

pub fn uses_card_alone() -> bool {
    CARD_ALONE.load(Relaxed)
}

/// What looking for new pictures costs.
pub struct Looks {
    began: Instant,
    worked: Duration,
    count: u32,
    slept: Duration,
    longest: Duration,
}

impl Looks {
    pub fn begin() -> Self {
        Self {
            began: Instant::now(),
            worked: worked(),
            count: 0,
            slept: Duration::ZERO,
            longest: Duration::ZERO,
        }
    }

    pub fn slept(&mut self, time: Duration) {
        self.count += 1;
        self.slept += time;
        self.longest = self.longest.max(time);
        let all = self.began.elapsed();
        if all > Duration::from_secs(5) {
            let worked = worked().saturating_sub(self.worked);
            note(&format!(
                "LOOKS: {} sleeps, {:.2} ms each, longest {:.1} ms; the thread worked {:.0} ms in {:.0} ms, {:.2} % of one core",
                self.count,
                ms(self.slept) / f64::from(self.count),
                ms(self.longest),
                ms(worked),
                ms(all),
                100.0 * worked.as_secs_f64() / all.as_secs_f64()
            ));
            *self = Self::begin();
        }
    }
}

/// How long this thread has kept a processor busy.
fn worked() -> Duration {
    let [mut made, mut ended, mut kernel, mut user] = [FILETIME::default(); 4];
    let own = unsafe { GetCurrentThread() };
    let _ = unsafe { GetThreadTimes(own, &mut made, &mut ended, &mut kernel, &mut user) };
    sum(kernel, user)
}

/// The same for the whole program.
fn all_worked() -> Duration {
    let [mut made, mut ended, mut kernel, mut user] = [FILETIME::default(); 4];
    let own = unsafe { GetCurrentProcess() };
    let _ = unsafe { GetProcessTimes(own, &mut made, &mut ended, &mut kernel, &mut user) };
    sum(kernel, user)
}

fn sum(kernel: FILETIME, user: FILETIME) -> Duration {
    let time = |it: FILETIME| u64::from(it.dwHighDateTime) << 32 | u64::from(it.dwLowDateTime);
    Duration::from_nanos((time(kernel) + time(user)) * 100)
}

pub fn card_is_ready() {
    lock(&READY).get_or_insert_with(Instant::now);
}

/// A real picture of the screen was handed on.
pub fn copied() {
    let last = lock(&COPIED).replace(Instant::now());
    if let Some(pause) = last.map(|last| last.elapsed())
        && pause > PAUSE
    {
        note(&format!("capture: no new picture for {:.0} ms", ms(pause)));
    }
}

fn ms(time: Duration) -> f64 {
    time.as_secs_f64() * 1000.0
}

pub struct Reading(Instant);

impl Reading {
    pub fn start() -> Self {
        Self(Instant::now())
    }

    /// All since the last time it was asked, on this thread.
    pub fn take() -> String {
        let all = READS.take();
        let all: Vec<_> = all.iter().map(|time| format!("{time:.1}")).collect();
        all.join(" + ")
    }
}

impl Drop for Reading {
    fn drop(&mut self) {
        READS.with_borrow_mut(|all| all.push(ms(self.0.elapsed())));
    }
}

/// Does nothing unless a measurement runs. Every line is in the file at once, so that one that hangs shows where.
pub fn note(text: &str) {
    if let Some((start, file)) = BOOK.get() {
        let mut file = file.lock().unwrap_or_else(PoisonError::into_inner);
        let time = start.elapsed().unwrap_or_default().as_secs_f64();
        let line = format!("{time:8.3} {:6} {text}\n", unsafe { GetCurrentThreadId() });
        let _ = file.write_all(line.as_bytes());
    }
}

/// Without arguments it starts itself again for each part, because the first time in a process may be another one.
pub fn screen_timing(file: &Path, arguments: &[String]) -> std::io::Result<()> {
    let [way, start] = arguments else {
        return lead(file);
    };
    let start = Duration::from_millis(start.parse().unwrap_or_default());
    open_book(file, UNIX_EPOCH + start)?;
    // Like the app: otherwise Windows tells other sizes.
    let _ = unsafe { SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2) };
    std::panic::set_hook(Box::new(|why| note(&format!("PANIC {why}"))));
    thread::spawn(|| {
        thread::sleep(left(ENDS));
        note("STOPPED: no time any more. The last lines above say how far it came.");
        std::process::exit(99);
    });
    listen_to_screen();
    let _awake = Awake::new(false, "measuring its screen");
    let seconds = Duration::from_secs;
    let look = |after| Look {
        after,
        then: &[],
        only_h264: false,
        keeps: false,
        at_most: None,
        relayed: false,
    };
    // How many repeats each new picture earns.
    match way.as_str() {
        "direct 20" => EACH.store(20, Relaxed),
        "direct pauses" => use_pauses(),
        "direct 40" => EACH.store(40, Relaxed),
        _ => {}
    }
    match way.as_str() {
        "first" => {
            let pictures = open(Look {
                keeps: true,
                ..look(seconds(10))
            });
            decode_all(&pictures);
        }
        "rates" => {
            let folder = file.parent().unwrap_or(Path::new("."));
            note(&format!("rates: {}", answer(&compare(folder))));
        }
        "relayed" => drop(open(Look {
            then: STOPS,
            relayed: true,
            ..look(seconds(2))
        })),
        "direct" | "direct 20" | "direct 40" | "direct pauses" => drop(open(Look {
            then: STOPS,
            ..look(seconds(2))
        })),
        "sleeping" => drop(open(Look {
            then: NAPS,
            ..look(seconds(2))
        })),
        "own device" => {
            OWN_DEVICE.store(true, Relaxed);
            open(look(seconds(2)));
        }
        "card alone" => {
            CARD_ALONE.store(true, Relaxed);
            open(look(seconds(5)));
        }
        "again" => {
            open(Look {
                at_most: Some(seconds(1)),
                ..look(seconds(1))
            });
            note("--- opened again at once");
            open(look(seconds(3)));
        }
        "dark" => {
            stay_dark();
            open(look(seconds(3)));
        }
        "h264 only" => drop(open(Look {
            only_h264: true,
            ..look(seconds(5))
        })),
        _ => note("nobody knows this way"),
    }
    Ok(())
}

fn lead(file: &Path) -> std::io::Result<()> {
    let start = SystemTime::now();
    File::create(file)?;
    open_book(file, start)?;
    note(&format!("cards and screens: {}", screens()));
    thread::sleep(HANDS_OFF);
    let since = start.duration_since(UNIX_EPOCH).unwrap_or_default();
    // The most useful ones first. The others were measured before.
    for way in ["rates", "first", "direct", "relayed", "direct pauses"] {
        if left(LAST).is_zero() {
            note(&format!("=== {way}: left out, no time"));
            continue;
        }
        note(&format!("=== {way}"));
        let ended = std::env::current_exe().and_then(|own| {
            let mut own = Command::new(own)
                .args([way, &since.as_millis().to_string()])
                .spawn()?;
            // A driver can also hang while the process ends.
            loop {
                if let Some(ended) = own.try_wait()? {
                    return Ok(format!("{:?}", ended.code()));
                }
                if left(IS_ENDED).is_zero() {
                    own.kill()?;
                    return Ok("STOPPED, it didn't end by itself".into());
                }
                thread::sleep(Duration::from_millis(5));
            }
        });
        note(&format!("the process is gone: {ended:?}"));
        thread::sleep(BETWEEN);
    }
    note("finished");
    Ok(())
}

/// Until this long after the start of the program.
pub fn left(until: Duration) -> Duration {
    let start = BOOK.get().map(|(start, _)| start.elapsed());
    until.saturating_sub(start.and_then(Result::ok).unwrap_or_default())
}

/// Windows' own decoder with what a viewer got, through the change of codec, as `screen::play` does it.
fn decode_all(pictures: &[Picture]) {
    let all = || -> Answer<()> {
        note(&format!(
            "decoder: Windows can show HEVC: {}",
            can_show(HEVC)
        ));
        let gpu = Gpu::new(None)?;
        let (mut decoder, mut fed, mut shown, mut slowest) = (None, 0, 0, Duration::ZERO);
        let say = |fed, shown, slowest| {
            note(&format!(
                "RESULT: decoder: {fed} pictures in, {shown} out, slowest {:.0} ms",
                ms(slowest)
            ));
        };
        for picture in pictures {
            if left(LEAVES).is_zero() {
                note("decoder: no time any more");
                break;
            }
            let mut data = Vec::new();
            if let Some(config) = &picture.config {
                if fed > 0 {
                    say(fed, shown, slowest);
                }
                (fed, shown, slowest) = (0, 0, Duration::ZERO);
                drop(decoder.take());
                let start = Instant::now();
                let made = Decoder::new(&gpu, &config.codec, (config.width, config.height));
                note(&format!(
                    "decoder: {} set up in {:.0} ms: {}",
                    config.codec,
                    ms(start.elapsed()),
                    answer(&made)
                ));
                decoder = made.ok();
                data = config.annex_b();
            }
            let Some(own) = &mut decoder else { continue };
            data.extend_from_slice(&picture.data);
            let start = Instant::now();
            let made = own.decode(&gpu, &data);
            let time = start.elapsed();
            (fed, slowest) = (fed + 1, slowest.max(time));
            match made {
                Ok(Some(_)) => {
                    shown += 1;
                    if shown == 1 {
                        note(&format!(
                            "decoder: number {fed} is the first out, {:.0} ms",
                            ms(time)
                        ));
                    }
                }
                Ok(None) => {}
                Err(error) => {
                    note(&format!("decoder: number {fed} FAILED: {}", code(&error)));
                    decoder = None;
                }
            }
        }
        say(fed, shown, slowest);
        Ok(())
    };
    if let Err(error) = super::start_media().and_then(|()| all()) {
        note(&format!("decoder: couldn't start: {}", code(&error)));
    }
}

/// Goes away by itself after a minute.
pub fn say_done() {
    thread::spawn(|| {
        let (text, title) = (w!("Done. You can use the PC again."), w!("Screen test"));
        let look = MB_ICONINFORMATION | MB_TOPMOST | MB_SETFOREGROUND;
        unsafe { MessageBoxW(None, text, title, look) };
        std::process::exit(0);
    });
    thread::sleep(Duration::from_secs(60));
}

fn open_book(file: &Path, start: SystemTime) -> std::io::Result<()> {
    let file = File::options().create(true).append(true).open(file)?;
    let _ = BOOK.set((start, Mutex::new(file)));
    Ok(())
}

/// How to look at the screen, while something moves on it.
struct Look {
    /// How long it goes on after the card's encoder took over.
    after: Duration,
    /// What moves after that, and for how many seconds.
    then: &'static [(What, u64)],
    only_h264: bool,
    /// Its pictures, for the decoder.
    keeps: bool,
    at_most: Option<Duration>,
    relayed: bool,
}

fn open(look: Look) -> Vec<Picture> {
    note(&format!("input goes to the desktop {}", input_desktop()));
    (*lock(&READY), *lock(&COPIED)) = (None, None);
    let moving = Moving::start();
    let done = runtime().and_then(|runtime| runtime.block_on(show(look, &moving)));
    done.unwrap_or_else(|error| {
        note(&format!("couldn't measure: {error}"));
        Vec::new()
    })
}

/// A part of an opening.
struct Stretch {
    name: &'static str,
    began: Instant,
    /// After `began`, and after the picture before it.
    first: Option<(Duration, Duration)>,
    longest: Duration,
    count: u32,
    bytes: usize,
    last: Duration,
    /// What the whole program had worked when it began.
    worked: Duration,
}

impl Stretch {
    fn begin(name: &'static str, began: Instant) -> Self {
        Self {
            name,
            began,
            first: None,
            longest: Duration::ZERO,
            count: 0,
            bytes: 0,
            last: Duration::ZERO,
            worked: all_worked(),
        }
    }

    fn came(&mut self, gap: Duration, bytes: usize) {
        self.count += 1;
        self.bytes += bytes;
        self.last = self.began.elapsed();
        if self.first.is_some() {
            self.longest = self.longest.max(gap);
        } else {
            self.first = Some((self.began.elapsed(), gap));
        }
    }
}

/// What `Hosting` does once a device was let in, and a viewer that confirms every picture. The pictures until a bit after the change.
async fn show(look: Look, moving: &Moving) -> Result<Vec<Picture>, Error> {
    let key = SoftKey::new(true)?.public_key()?;
    let trusted = Arc::new(PeerStore::devices(Arc::new(Memory::default()))?);
    trusted.trust(&key, "Both ends".into(), None, None)?;
    let (near, far) = tokio::io::duplex(1 << 20);
    let (viewer, pc) = tokio::join!(Channel::connect(near), Channel::accept(far));
    let (mut viewer, mut pc) = (viewer?, pc?);
    viewer.allow_large_frames();
    pc.allow_large_frames();
    if look.only_h264 {
        let codecs = vec![H264.into()];
        (viewer.sender).send_json(MessageType::VideoRequest, &VideoRequest { codecs })?;
    }
    let pc = HostSession::new(Opened {
        channel: pc,
        peer: trusted.peer(&key).ok_or(Error::Closed)?,
        offers_wallpaper: false,
        trusted: trusted.clone(),
    });
    let sender = pc.sender();
    if look.relayed {
        sender.set_relayed();
    }
    let host = tokio::spawn(async move {
        plain_pc().show(pc).await;
        sender.close();
        note("host: its side ended");
    });

    let start = Instant::now();
    let wait = look
        .at_most
        .unwrap_or(if has_card() { FOR_CARD } else { WITHOUT_CARD });
    let mut end = start + wait.min(left(LEAVES));
    let last_end = start + left(LEAVES);
    let (mut last, mut waits, mut then) = (start, true, look.then.iter());
    let mut stretches = vec![Stretch::begin("until the card is ready", start)];
    let (mut config, mut kept, mut after) = (None, Vec::new(), 0);
    let mut pings = interval(Duration::from_secs(1));
    let mut ticks = interval(Duration::from_millis(5));
    loop {
        let message = tokio::select! {
            message = viewer.receiver.receive() => match message {
                Ok(message) => Some(message),
                Err(error) => {
                    note(&format!("viewer: it ENDED: {error}"));
                    break;
                }
            },
            _ = pings.tick() => {
                let _ = viewer.sender.send(MessageType::Ping, &[0; 8]);
                None
            }
            _ = ticks.tick() => None,
        };
        let ready = *lock(&READY);
        if waits && let Some(ready) = ready {
            waits = false;
            end = last_end.min(ready + look.after);
            stretches.push(Stretch::begin("after that", ready));
            note(&format!(
                "viewer: the card is ready {:.3} s after opening",
                (ready - start).as_secs_f64()
            ));
        }
        let now = Instant::now();
        if now >= end {
            let Some((what, seconds)) = then.next().filter(|_| now < last_end) else {
                break;
            };
            waits = false;
            moving.now(*what);
            stretches.push(Stretch::begin(what.name(), now));
            note(&format!("--- {} from here", what.name()));
            end = last_end.min(now + Duration::from_secs(*seconds));
        }
        let Some((kind, payload)) = message else {
            continue;
        };
        match kind {
            MessageType::VideoConfig => {
                let new: VideoConfig = decode(&payload)?;
                note(&format!(
                    "viewer: now {} {}x{}",
                    new.codec, new.width, new.height
                ));
                config = Some(new);
            }
            MessageType::VideoFrame if payload.len() > 5 => {
                let gap = last.elapsed();
                last = Instant::now();
                let bytes = payload.len();
                let mut picture = Picture::parse(payload)?;
                let sequence = picture.sequence;
                if gap > PAUSE || picture.is_keyframe {
                    note(&format!(
                        "viewer: number {sequence}, whole {}, {bytes} bytes, {:.0} ms after the one before",
                        picture.is_keyframe,
                        ms(gap)
                    ));
                }
                if let Some(stretch) = stretches.last_mut() {
                    stretch.came(gap, bytes);
                }
                (viewer.sender).send_json(MessageType::VideoAck, &VideoAck { sequence })?;
                after += u32::from(!waits);
                if look.keeps && after < 60 {
                    picture.config = config.take();
                    kept.push(picture);
                }
            }
            _ => {}
        }
    }
    let ends = stretches[1..].iter().map(|next| (next.began, next.worked));
    let ends: Vec<_> = ends.chain([(Instant::now(), all_worked())]).collect();
    for (own, (ended, worked)) in stretches.iter().zip(ends) {
        let (time, worked) = (
            ended.saturating_duration_since(own.began),
            worked.saturating_sub(own.worked),
        );
        note(&format!(
            "PROCESSOR: {}: {:.0} ms in {:.0} ms, {:.1} % of one core, both ends and this measuring together",
            own.name,
            ms(worked),
            ms(time),
            100.0 * worked.as_secs_f64() / time.as_secs_f64().max(0.001)
        ));
        let (first, gap) = own.first.unwrap_or_default();
        note(&format!(
            "RESULT: {}: {} pictures{}, the first after {:.0} ms and {:.0} ms after the one before, then the longest gap {:.0} ms; {} bytes in all, the last one {:.0} ms after its beginning",
            own.name,
            own.count,
            if own.count == 0 { " (NONE)" } else { "" },
            ms(first),
            ms(gap),
            ms(own.longest),
            own.bytes,
            ms(own.last)
        ));
    }
    note("viewer: leaves");
    viewer.sender.close();
    drop(viewer);
    if timeout(Duration::from_secs(10), host).await.is_err() {
        note("host: it still hasn't ended after 10 seconds");
    }
    Ok(kept)
}

/// Whether this PC has an encoder on a graphics card at all.
fn has_card() -> bool {
    [HEVC, H264].into_iter().any(|codec| {
        let kind = MFT_ENUM_FLAG_HARDWARE;
        find(MFT_CATEGORY_VIDEO_ENCODER, None, format(codec), kind).is_ok_and(|all| !all.is_empty())
    })
}

// MARK: What stays

fn input_desktop() -> String {
    unsafe {
        let desktop = match OpenInputDesktop(DESKTOP_CONTROL_FLAGS(0), false, DESKTOP_READOBJECTS) {
            Ok(desktop) => desktop,
            Err(error) => return code(&error),
        };
        let mut name = [0u16; 64];
        let asked = GetUserObjectInformationW(
            HANDLE(desktop.0),
            UOI_NAME,
            Some(name.as_mut_ptr().cast()),
            size_of_val(&name) as u32,
            None,
        );
        let _ = CloseDesktop(desktop);
        asked.map_or_else(|error| code(&error), |()| text(&name))
    }
}

/// What moves on the screen.
#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
enum What {
    Window,
    Nothing,
    Pointer,
    /// The made-up page in a big window.
    Page,
    /// A cursor blinks on that page.
    Cursor,
}

impl What {
    fn name(self) -> &'static str {
        match self {
            Self::Window => "moves again",
            Self::Nothing => "still",
            Self::Pointer => "only the pointer moves",
            Self::Page => "a page scrolls",
            Self::Cursor => "a cursor blinks",
        }
    }
}

/// A small grey window that slides slowly to and fro. It moves about 30 times a second, or a pause of the pictures wouldn't show.
struct Moving {
    is_over: Arc<AtomicBool>,
    what: Arc<AtomicU8>,
    thread: Option<thread::JoinHandle<()>>,
}

impl Moving {
    fn start() -> Self {
        let is_over = Arc::new(AtomicBool::new(false));
        let what = Arc::new(AtomicU8::new(What::Window as u8));
        let (ended, now) = (is_over.clone(), what.clone());
        let thread = thread::spawn(move || unsafe {
            const SIDE: i32 = 200;
            let made = CreateWindowExW(
                WS_EX_TOPMOST | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
                w!("STATIC"),
                w!(""),
                WS_POPUP | WS_VISIBLE,
                100,
                100,
                SIDE,
                SIDE,
                None,
                None,
                None,
                None,
            );
            let Ok(window) = made else {
                return note("no window that moves");
            };
            let brush = CreateSolidBrush(COLORREF(0x80_80_80));
            let all = RECT {
                right: SIDE,
                bottom: SIDE,
                ..Default::default()
            };
            let page = Page::new();
            let mut turn = 0;
            let mut blinked = Instant::now();
            for step in (0..400).chain((0..400).rev()).cycle() {
                let (mut place, mut round) = (POINT::default(), 0i32);
                let _ = GetCursorPos(&mut place);
                while now.load(Relaxed) != What::Window as u8 && !ended.load(Relaxed) {
                    if let (Ok(page), true) = (&page, now.load(Relaxed) == What::Page as u8) {
                        let how = SWP_NOZORDER | SWP_NOACTIVATE;
                        let _ = SetWindowPos(window, None, 100, 100, 1600, 900, how);
                        let to = GetDC(Some(window));
                        let from = Some(page.paper);
                        let _ = BitBlt(to, 0, 0, 1600, 900, from, 0, scrolled(turn * 24), SRCCOPY);
                        ReleaseDC(Some(window), to);
                        turn += 1;
                    }
                    if now.load(Relaxed) == What::Cursor as u8
                        && blinked.elapsed() > Duration::from_millis(530)
                    {
                        blinked = Instant::now();
                        let to = GetDC(Some(window));
                        let cursor = RECT {
                            left: 300,
                            top: 202,
                            right: 302,
                            bottom: 218,
                        };
                        let _ = InvertRect(to, &cursor);
                        ReleaseDC(Some(window), to);
                    }
                    if now.load(Relaxed) == What::Pointer as u8 {
                        round = (round + 1) % 20;
                        let _ = SetCursorPos(place.x + (round - 10).abs(), place.y);
                    }
                    thread::sleep(Duration::from_millis(16));
                }
                if ended.load(Relaxed) {
                    break;
                }
                let mut message = MSG::default();
                while PeekMessageW(&mut message, None, 0, 0, PM_REMOVE).as_bool() {
                    DispatchMessageW(&message);
                }
                let how = SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE;
                let _ = SetWindowPos(window, None, 100 + step, 100, 0, 0, how);
                let paper = GetDC(Some(window));
                FillRect(paper, &all, brush);
                ReleaseDC(Some(window), paper);
                thread::sleep(Duration::from_millis(33));
            }
            let _ = DestroyWindow(window);
        });
        Self {
            is_over,
            what,
            thread: Some(thread),
        }
    }

    fn now(&self, what: What) {
        self.what.store(what as u8, Relaxed);
    }
}

impl Drop for Moving {
    fn drop(&mut self) {
        self.is_over.store(true, Relaxed);
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

// MARK: The screen

/// Turns it off and waits. A hand on the mouse lights it again, so it tries that twice.
fn stay_dark() {
    for _ in 0..2 {
        note("turning the screen off");
        turn_off();
        let start = Instant::now();
        let is_lit = || start.elapsed() > Duration::from_secs(3) && SCREEN.load(Relaxed) != 0;
        while start.elapsed() < DARK && !is_lit() {
            thread::sleep(Duration::from_millis(50));
        }
        if !is_lit() {
            return note("it was off long enough");
        }
        note("it is on, but should be off");
    }
}

fn turn_off() {
    const OFF: LPARAM = LPARAM(2);
    let class = w!("STATIC");
    unsafe {
        let made = CreateWindowExW(
            WINDOW_EX_STYLE(0),
            class,
            class,
            WS_OVERLAPPED,
            0,
            0,
            0,
            0,
            None,
            None,
            None,
            None,
        );
        match made {
            Ok(window) => {
                DefWindowProcW(window, WM_SYSCOMMAND, WPARAM(SC_MONITORPOWER as usize), OFF);
                let _ = DestroyWindow(window);
            }
            Err(error) => note(&format!("no window to turn it off with: {error}")),
        }
    }
}

fn listen_to_screen() {
    unsafe extern "system" fn told(_: *const c_void, _: u32, setting: *const c_void) -> u32 {
        if let Some(setting) = unsafe { setting.cast::<POWERBROADCAST_SETTING>().as_ref() }
            && setting.PowerSetting == GUID_CONSOLE_DISPLAY_STATE
        {
            let state = u32::from(setting.Data[0]);
            SCREEN.store(state, Relaxed);
            let name = ["OFF", "ON", "DIMMED"].get(state as usize);
            note(&format!("Windows: the screen is {}", name.unwrap_or(&"?")));
        }
        0
    }
    // Windows keeps using both until the program ends.
    let how = Box::leak(Box::new(DEVICE_NOTIFY_SUBSCRIBE_PARAMETERS {
        Callback: Some(told),
        Context: std::ptr::null_mut(),
    }));
    let mut handle = std::ptr::null_mut();
    let answer = unsafe {
        PowerSettingRegisterNotification(
            &GUID_CONSOLE_DISPLAY_STATE,
            DEVICE_NOTIFY_CALLBACK,
            HANDLE((how as *mut DEVICE_NOTIFY_SUBSCRIBE_PARAMETERS).cast()),
            &mut handle,
        )
    };
    note(&format!("listening to the screen's state: {answer:?}"));
}

fn screens() -> String {
    let all = || -> Answer<String> {
        let factory: IDXGIFactory1 = unsafe { CreateDXGIFactory1()? };
        let mut found = Vec::new();
        for adapter in (0..).map_while(|i| unsafe { factory.EnumAdapters1(i) }.ok()) {
            let outputs = (0..).map_while(|i| unsafe { adapter.EnumOutputs(i) }.ok());
            let outputs: Vec<_> = outputs.map(|output| screen(&output)).collect();
            found.push(format!("{}: [{}]", card(&adapter), outputs.join(", ")));
        }
        Ok(found.join("; "))
    };
    all().unwrap_or_else(|error| format!("can't list them: {}", code(&error)))
}

pub fn card(adapter: &IDXGIAdapter1) -> String {
    match unsafe { adapter.GetDesc1() } {
        Ok(it) => {
            let luid = (it.AdapterLuid.HighPart, it.AdapterLuid.LowPart);
            format!("{} {:x}:{:x}", text(&it.Description), luid.0, luid.1)
        }
        Err(error) => format!("a card without a description, {}", code(&error)),
    }
}

pub fn screen(output: &IDXGIOutput) -> String {
    match unsafe { output.GetDesc() } {
        Ok(it) => {
            let place = it.DesktopCoordinates;
            format!(
                "{} {}x{} at {},{} attached {} monitor {:?}",
                text(&it.DeviceName),
                place.right - place.left,
                place.bottom - place.top,
                place.left,
                place.top,
                it.AttachedToDesktop.as_bool(),
                it.Monitor.0
            )
        }
        Err(error) => format!("a screen without a description, {}", code(&error)),
    }
}

pub fn code(error: &windows::core::Error) -> String {
    format!("{:08X} {}", error.code().0, error.message())
}

/// "ok", or the error with its number.
pub fn answer<T>(result: &Answer<T>) -> String {
    result.as_ref().map_or_else(code, |_| "ok".into())
}

fn text(letters: &[u16]) -> String {
    let end = letters.iter().position(|letter| *letter == 0);
    String::from_utf16_lossy(&letters[..end.unwrap_or(letters.len())])
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Without turning anything off.
    #[test]
    fn every_step_is_written_down() {
        let _alone = super::super::capture::ONE_AT_A_TIME.lock();
        let file = std::env::temp_dir().join(format!("tiptop-timing-{}.txt", std::process::id()));
        open_book(&file, SystemTime::now()).unwrap();
        listen_to_screen();
        note(&screens());
        let pictures = open(Look {
            after: Duration::ZERO,
            then: &[(What::Nothing, 2), (What::Window, 1), (What::Pointer, 2)],
            keeps: true,
            only_h264: false,
            at_most: Some(Duration::from_secs(5)),
            relayed: false,
        });
        decode_all(&pictures);
        let book = std::fs::read_to_string(&file).unwrap();
        println!("{book}");
        let _ = std::fs::remove_file(&file);
        assert!(book.contains("host: its side ended"));
        if super::super::capture::main_screen().is_ok() {
            assert!(!pictures.is_empty() && book.contains("the first real picture came"));
        }
    }
}
