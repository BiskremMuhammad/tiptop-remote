//! Writes down when each step of showing this PC's screen happens, after the screen was off. For `examples/screen_timing.rs`, never
//! in a release. It runs what a device that opens this PC runs, with both ends in this program: no network, no saved keys, and
//! nothing of what is on the screen is kept, only how bright its brightest spot is.

use std::{
    ffi::c_void,
    fs::File,
    io::Write,
    path::Path,
    sync::{
        Arc, Mutex, OnceLock, PoisonError,
        atomic::{AtomicBool, AtomicU32, Ordering::Relaxed},
    },
    thread,
    time::{Duration, Instant},
};

use tokio::time::{Instant as Then, timeout, timeout_at};
use windows::{
    Win32::{
        Foundation::{HANDLE, LPARAM, WPARAM},
        Graphics::{Direct3D11::ID3D11Texture2D, Dxgi::*},
        Media::MediaFoundation::{IMFActivate, MFT_FRIENDLY_NAME_Attribute},
        System::{
            Com::CoTaskMemFree,
            Power::{
                DEVICE_NOTIFY_SUBSCRIBE_PARAMETERS, POWERBROADCAST_SETTING,
                PowerSettingRegisterNotification,
            },
            SystemServices::GUID_CONSOLE_DISPLAY_STATE,
        },
        UI::{
            HiDpi::{DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2, SetProcessDpiAwarenessContext},
            WindowsAndMessaging::*,
        },
    },
    core::{PWSTR, Result as Answer, w},
};

use super::{
    capture::copy,
    demo::{Memory, SoftKey},
    gpu::Gpu,
    host::{Awake, plain_pc},
};
use crate::{
    Channel, Error, FileProgress, H264, HEVC, HostSession, Opened, PeerStore, PlatformError,
    SessionEvents, SigningKey, ViewerSession, bindings::runtime,
};

const ROUNDS: u32 = 3;
/// Time to let go of the mouse.
const HANDS_OFF: Duration = Duration::from_secs(5);
const DARK: Duration = Duration::from_secs(20);
/// A viewer gives up after 15 seconds without a picture, and that belongs to it.
const DARK_OPENING: Duration = Duration::from_secs(17);
const LIT_OPENING: Duration = Duration::from_secs(5);
/// How long it goes on after the first picture.
const AFTER_FIRST: Duration = Duration::from_secs(4);
/// Whatever hangs, the program ends.
const AT_MOST: Duration = Duration::from_secs(210);

static BOOK: OnceLock<(Instant, Mutex<File>)> = OnceLock::new();
/// What Windows says about the screen: 0 off, 1 on, 2 dimmed.
static SCREEN: AtomicU32 = AtomicU32::new(u32::MAX);

/// Does nothing unless a measurement runs. Every line is in the file at once, so that one that hangs shows where.
pub fn note(text: &str) {
    if let Some((start, file)) = BOOK.get() {
        let mut file = file.lock().unwrap_or_else(PoisonError::into_inner);
        let _ = writeln!(file, "{:8.3}  {text}", start.elapsed().as_secs_f64());
    }
}

/// Turns the screen off by itself, three times. Takes about two minutes.
pub fn screen_timing(file: &Path) -> std::io::Result<()> {
    open_book(file)?;
    // Like the app: otherwise Windows tells other sizes.
    let _ = unsafe { SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2) };
    std::panic::set_hook(Box::new(|why| note(&format!("PANIC {why}"))));
    thread::spawn(|| {
        thread::sleep(AT_MOST);
        note("STOPPED: something hangs. The last lines above say where.");
        std::process::exit(1);
    });
    listen_to_screen();
    let _awake = Awake::new(false, "measuring its screen");
    note(&format!("at the start: {}", screens()));
    thread::sleep(HANDS_OFF);
    for round in 1..=ROUNDS {
        note(&format!("=== round {round} of {ROUNDS}"));
        stay_dark();
        // Looking so often may change something by itself, so the last round goes without it.
        let watcher = (round < ROUNDS).then(Watcher::start);
        note("--- opened while the screen is off");
        open(DARK_OPENING);
        note("--- opened again at once, the screen is on");
        open(LIT_OPENING);
        drop(watcher);
    }
    note("finished");
    Ok(())
}

fn open_book(file: &Path) -> std::io::Result<()> {
    let _ = BOOK.set((Instant::now(), Mutex::new(File::create(file)?)));
    Ok(())
}

fn open(at_most: Duration) {
    let done = runtime().and_then(|runtime| runtime.block_on(show(at_most)));
    if let Err(error) = done {
        note(&format!("couldn't measure: {error}"));
    }
}

/// What `Hosting` and a viewer do once a device was let in.
async fn show(at_most: Duration) -> Result<(), Error> {
    let key = SoftKey::new(true)?.public_key()?;
    let trusted = Arc::new(PeerStore::devices(Arc::new(Memory::default()))?);
    trusted.trust(&key, "Both ends".into(), None, None)?;
    let opened = |mut channel: Channel| {
        channel.allow_large_frames();
        Ok::<_, Error>(Opened {
            channel,
            peer: trusted.peer(&key).ok_or(Error::Closed)?,
            offers_wallpaper: false,
            trusted: trusted.clone(),
        })
    };
    let (near, far) = tokio::io::duplex(1 << 20);
    let (viewer, pc) = tokio::join!(Channel::connect(near), Channel::accept(far));
    let (viewer, pc) = (opened(viewer?)?, HostSession::new(opened(pc?)?));

    let codecs = vec![HEVC.into(), H264.into()];
    let viewer = ViewerSession::showing(viewer, codecs, None, Arc::new(Nobody));
    let sender = pc.sender();
    let host = tokio::spawn(async move {
        plain_pc().show(pc).await;
        sender.close();
        note("host: its side ended");
    });
    let start = Then::now();
    let (mut end, mut count) = (start + at_most, 0);
    loop {
        match timeout_at(end, viewer.next_picture()).await {
            Err(_) => break,
            Ok(None) => {
                note(&format!("viewer: it ended: {:?}", viewer.problem()));
                break;
            }
            Ok(Some(picture)) => {
                count += 1;
                if count == 1 {
                    viewer.shown();
                    end = end.min(Then::now() + AFTER_FIRST);
                }
                if count <= 5 || picture.config.is_some() {
                    let size = picture.config.as_ref();
                    let size =
                        size.map(|new| format!("{} {}x{}", new.codec, new.width, new.height));
                    note(&format!(
                        "viewer: picture {count}, number {}, whole {}, {} bytes, set up {size:?}, {:.3} s after opening",
                        picture.sequence,
                        picture.is_keyframe,
                        picture.data.len(),
                        start.elapsed().as_secs_f64()
                    ));
                }
            }
        }
    }
    note(&format!("RESULT: the viewer got {count} pictures"));
    drop(viewer);
    if timeout(Duration::from_secs(10), host).await.is_err() {
        note("host: it still hasn't ended after 10 seconds");
    }
    Ok(())
}

struct Nobody;

impl SessionEvents for Nobody {
    fn clipboard(&self, _: String) -> Result<(), PlatformError> {
        Ok(())
    }
    fn round_trip(&self, _: f64) -> Result<(), PlatformError> {
        Ok(())
    }
    fn files_copied(&self, _: u32, _: u32, _: String) -> Result<(), PlatformError> {
        Ok(())
    }
    fn files_moved(&self, _: FileProgress) -> Result<(), PlatformError> {
        Ok(())
    }
    fn ended(&self) -> Result<(), PlatformError> {
        Ok(())
    }
}

// MARK: The screen

/// Turns it off and waits. A hand on the mouse lights it again, so it tries that three times.
fn stay_dark() {
    for _ in 0..3 {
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

/// Notes each change of cards and screens.
struct Watcher(Arc<AtomicBool>, Option<thread::JoinHandle<()>>);

impl Watcher {
    fn start() -> Self {
        let over = Arc::new(AtomicBool::new(false));
        let ended = over.clone();
        let thread = thread::spawn(move || {
            let mut last = String::new();
            while !ended.load(Relaxed) {
                let now = screens();
                if now != last {
                    note(&format!("screens: {now}"));
                    last = now;
                }
                thread::sleep(Duration::from_millis(200));
            }
        });
        Self(over, Some(thread))
    }
}

impl Drop for Watcher {
    fn drop(&mut self) {
        self.0.store(true, Relaxed);
        if let Some(thread) = self.1.take() {
            let _ = thread.join();
        }
    }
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

/// Whether the graphics card still works for this program.
pub fn health(gpu: &Gpu) -> String {
    answer(&unsafe { gpu.device.GetDeviceRemovedReason() })
}

/// The brightest spot, 0 to 255. 0: all black.
pub fn brightest(gpu: &Gpu, picture: &ID3D11Texture2D) -> Answer<u8> {
    // Windows' own picture is a shared one, which can't be read directly.
    let plain = copy(gpu, picture, &Arc::default())?;
    let ((width, _), mut brightest) = (plain.size, 0);
    gpu.read(&plain.texture, &gpu.readable(&plain.texture)?, |_, row| {
        for pixel in row[..width as usize * 4].as_chunks::<4>().0 {
            brightest = brightest.max(pixel[0]).max(pixel[1]).max(pixel[2]);
        }
    })?;
    Ok(brightest)
}

pub fn encoder_name(activate: &IMFActivate) -> String {
    let (mut name, mut length) = (PWSTR::null(), 0);
    unsafe {
        let asked =
            activate.GetAllocatedString(&MFT_FRIENDLY_NAME_Attribute, &mut name, &mut length);
        if asked.is_err() || name.is_null() {
            return "without a name".into();
        }
        let copy = name.to_string().unwrap_or_default();
        CoTaskMemFree(Some(name.0.cast()));
        copy
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Without turning anything off.
    #[test]
    fn every_step_is_written_down() {
        let _alone = super::super::capture::ONE_AT_A_TIME.lock();
        let file = std::env::temp_dir().join(format!("tiptop-timing-{}.txt", std::process::id()));
        open_book(&file).unwrap();
        listen_to_screen();
        let watcher = Watcher::start();
        open(LIT_OPENING);
        drop(watcher);
        let book = std::fs::read_to_string(&file).unwrap();
        println!("{book}");
        let _ = std::fs::remove_file(&file);
        assert!(book.contains("screens: ") && book.contains("RESULT: "));
        if super::super::capture::main_screen().is_ok() {
            assert!(book.contains("viewer: picture 1,"));
        }
    }
}
