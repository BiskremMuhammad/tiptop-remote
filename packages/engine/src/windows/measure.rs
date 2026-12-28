//! Writes down when each step of showing this PC's screen happens, when it is opened several times. For `examples/screen_timing.rs`,
//! never in a release. It runs what a device that opens this PC runs, with both ends in this program: no network, no saved keys, and
//! nothing of what is on the screen is kept, only how bright its brightest spot is.

use std::{
    cell::RefCell,
    ffi::c_void,
    fs::File,
    io::Write,
    path::Path,
    process::Command,
    sync::{
        Arc, Mutex, OnceLock, PoisonError,
        atomic::{AtomicBool, AtomicU32, Ordering::Relaxed},
    },
    thread,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

use tokio::time::{Instant as Then, interval, sleep_until, timeout};
use windows::{
    Wdk::System::Threading::{NtQueryInformationThread, ThreadQuerySetWin32StartAddress},
    Win32::{
        Foundation::*,
        Graphics::{Direct3D11::*, Dxgi::*, Gdi::*},
        Media::MediaFoundation::{IMFActivate, MFT_FRIENDLY_NAME_Attribute},
        System::{
            Com::CoTaskMemFree,
            Diagnostics::ToolHelp::*,
            LibraryLoader::*,
            Power::{
                DEVICE_NOTIFY_SUBSCRIBE_PARAMETERS, POWERBROADCAST_SETTING,
                PowerSettingRegisterNotification,
            },
            StationsAndDesktops::*,
            SystemServices::GUID_CONSOLE_DISPLAY_STATE,
            Threading::{
                GetCurrentProcessId, GetCurrentThreadId, GetThreadDescription, OpenThread,
                THREAD_QUERY_INFORMATION,
            },
        },
        UI::{
            HiDpi::{DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2, SetProcessDpiAwarenessContext},
            WindowsAndMessaging::*,
        },
    },
    core::{IUnknown_Vtbl, Interface, PCWSTR, PWSTR, Result as Answer, w},
};

use super::{
    demo::{Memory, SoftKey},
    gpu::Gpu,
    host::{Awake, plain_pc},
};
use crate::{
    Channel, Error, H264, HEVC, HostSession, Opened, PeerStore, SigningKey,
    bindings::runtime,
    channel::decode,
    message::{MessageType, VideoAck, VideoConfig},
};

/// Time to let go of the mouse.
const HANDS_OFF: Duration = Duration::from_secs(5);
const DARK: Duration = Duration::from_secs(15);
/// How long each opening is looked at.
const LONG: Duration = Duration::from_secs(20);
const SHORT: Duration = Duration::from_secs(12);
const BETWEEN: Duration = Duration::from_secs(1);
/// No process begins after this.
const LAST: Duration = Duration::from_secs(300);
/// Whatever hangs, each process ends.
const AT_MOST: Duration = Duration::from_secs(50);

/// When it began, and where it writes.
static BOOK: OnceLock<(SystemTime, Mutex<File>)> = OnceLock::new();
/// What Windows says about the screen: 0 off, 1 on, 2 dimmed.
static SCREEN: AtomicU32 = AtomicU32::new(u32::MAX);
thread_local! {
    /// How long this thread took for each picture that it read back from the graphics card, in milliseconds.
    static READS: RefCell<Vec<f64>> = const { RefCell::new(Vec::new()) };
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
        let time = self.0.elapsed().as_secs_f64() * 1000.0;
        READS.with_borrow_mut(|all| all.push(time));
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
        thread::sleep(AT_MOST);
        note("STOPPED: something hangs. The last lines above say where.");
        std::process::exit(99);
    });
    listen_to_screen();
    let _awake = Awake::new(false, "measuring its screen");
    match way.as_str() {
        "moving" => {
            let moving = Moving::start();
            open(LONG);
            drop(moving);
        }
        "still" => open(LONG),
        "dark" => {
            stay_dark();
            open(SHORT);
        }
        "again" => {
            let moving = Moving::start();
            open(Duration::from_secs(1));
            note("--- opened again at once");
            open(SHORT);
            drop(moving);
        }
        "quit" => {
            thread::spawn(|| {
                thread::sleep(Duration::from_secs(1));
                note("quits now");
                std::process::exit(0);
            });
            open(SHORT);
        }
        "h264 alone" => alone(H264),
        "hevc alone" => alone(HEVC),
        _ => note("nobody knows this way"),
    }
    note(&format!("threads: {}", threads()));
    Ok(())
}

fn lead(file: &Path) -> std::io::Result<()> {
    let start = SystemTime::now();
    File::create(file)?;
    open_book(file, start)?;
    note(&format!("cards and screens: {}", screens()));
    thread::sleep(HANDS_OFF);
    let since = start.duration_since(UNIX_EPOCH).unwrap_or_default();
    // The most useful ones first.
    for way in [
        "moving",
        "still",
        "dark",
        "moving",
        "again",
        "quit",
        "h264 alone",
        "hevc alone",
        "h264 alone",
        "hevc alone",
        "moving",
        "h264 alone",
        "hevc alone",
    ] {
        if start.elapsed().unwrap_or_default() > LAST {
            note(&format!("=== {way}: left out, no time"));
            continue;
        }
        note(&format!("=== {way}"));
        let ended = std::env::current_exe().and_then(|own| {
            let mut own = Command::new(own)
                .args([way, &since.as_millis().to_string()])
                .spawn()?;
            // A driver can also hang while the process ends.
            let start = Instant::now();
            loop {
                if let Some(ended) = own.try_wait()? {
                    return Ok(format!("{:?}", ended.code()));
                }
                if start.elapsed() > AT_MOST + Duration::from_secs(5) {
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

fn alone(codec: &'static str) {
    let start = || -> Answer<bool> {
        super::start_media()?;
        let (adapter, output) = super::capture::main_screen()?;
        let place = unsafe { output.GetDesc()? }.DesktopCoordinates;
        let size = (
            (place.right - place.left) as u32,
            (place.bottom - place.top) as u32,
        );
        let gpu = Arc::new(Gpu::new(Some(&adapter.cast()?))?);
        Ok(super::encode::card_alone(gpu, codec, size))
    };
    let begin = Instant::now();
    match start() {
        Ok(works) => note(&format!(
            "RESULT: {codec} alone works: {works}, {:.3} s in all",
            begin.elapsed().as_secs_f64()
        )),
        Err(error) => note(&format!("couldn't start: {}", code(&error))),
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

fn open(how_long: Duration) {
    note(&format!("input goes to the desktop {}", input_desktop()));
    let done = runtime().and_then(|runtime| runtime.block_on(show(how_long)));
    if let Err(error) = done {
        note(&format!("couldn't measure: {error}"));
    }
}

/// What `Hosting` does once a device was let in, and a viewer that confirms every picture.
async fn show(how_long: Duration) -> Result<(), Error> {
    let key = SoftKey::new(true)?.public_key()?;
    let trusted = Arc::new(PeerStore::devices(Arc::new(Memory::default()))?);
    trusted.trust(&key, "Both ends".into(), None, None)?;
    let (near, far) = tokio::io::duplex(1 << 20);
    let (viewer, pc) = tokio::join!(Channel::connect(near), Channel::accept(far));
    let (mut viewer, mut pc) = (viewer?, pc?);
    viewer.allow_large_frames();
    pc.allow_large_frames();
    let pc = HostSession::new(Opened {
        channel: pc,
        peer: trusted.peer(&key).ok_or(Error::Closed)?,
        offers_wallpaper: false,
        trusted: trusted.clone(),
    });
    let sender = pc.sender();
    let host = tokio::spawn(async move {
        plain_pc().show(pc).await;
        sender.close();
        note("host: its side ended");
    });

    let start = Then::now();
    let end = start + how_long;
    let (mut codec, mut last) = (String::new(), start);
    let mut all = Vec::new();
    let mut pings = interval(Duration::from_secs(1));
    loop {
        let (kind, payload) = tokio::select! {
            message = viewer.receiver.receive() => match message {
                Ok(message) => message,
                Err(error) => {
                    note(&format!("viewer: it ended: {error}"));
                    break;
                }
            },
            _ = pings.tick() => {
                let _ = viewer.sender.send(MessageType::Ping, &[0; 8]);
                continue;
            }
            () = sleep_until(end) => break,
        };
        match kind {
            MessageType::VideoConfig => {
                let config: VideoConfig = decode(&payload)?;
                if config.codec != codec {
                    note(&format!(
                        "viewer: now {} {}x{}",
                        config.codec, config.width, config.height
                    ));
                    codec.clone_from(&config.codec);
                    all.push((codec.clone(), Shows::default()));
                }
            }
            MessageType::VideoFrame if payload.len() > 5 => {
                let sequence = u32::from_be_bytes([payload[0], payload[1], payload[2], payload[3]]);
                let gap = last.elapsed();
                last = Then::now();
                let since = start.elapsed().as_secs_f64();
                note(&format!(
                    "viewer: {codec} {sequence}, whole {}, {} bytes, {since:.3} s after opening, gap {:.0} ms",
                    payload[4] & 1 != 0,
                    payload.len(),
                    gap.as_secs_f64() * 1000.0
                ));
                // The first gap of a kind is the wait for it, or the change.
                if let Some((_, shows)) = all.last_mut() {
                    if shows.count == 0 {
                        (shows.first, shows.wait) = (since, gap);
                    } else {
                        shows.longest = shows.longest.max(gap);
                    }
                    shows.count += 1;
                }
                (viewer.sender).send_json(MessageType::VideoAck, &VideoAck { sequence })?;
            }
            _ => {}
        }
    }
    if all.is_empty() {
        note("RESULT: NO PICTURE");
    }
    for (codec, shows) in all {
        note(&format!(
            "RESULT: {codec}: the first after {:.3} s, {:.0} ms after the one before; then {} pictures, longest gap {:.0} ms",
            shows.first,
            shows.wait.as_secs_f64() * 1000.0,
            shows.count,
            shows.longest.as_secs_f64() * 1000.0
        ));
    }
    viewer.sender.close();
    drop(viewer);
    if timeout(Duration::from_secs(10), host).await.is_err() {
        note("host: it still hasn't ended after 10 seconds");
    }
    Ok(())
}

/// What a viewer got in one codec.
#[derive(Default)]
struct Shows {
    first: f64,
    wait: Duration,
    count: u32,
    longest: Duration,
}

// MARK: What stays

/// How many hold it, this one included.
pub fn holders<T: Interface>(it: &T) -> u32 {
    let one_more = it.clone().into_raw();
    unsafe {
        let calls = *one_more.cast::<*const IUnknown_Vtbl>();
        ((*calls).Release)(one_more)
    }
}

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

/// Every thread of this process: its number, its name, and the module it began in.
fn threads() -> String {
    let mut found = Vec::new();
    unsafe {
        let Ok(list) = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0) else {
            return "can't list them".into();
        };
        let mut one = THREADENTRY32 {
            dwSize: size_of::<THREADENTRY32>() as u32,
            ..Default::default()
        };
        let mut more = Thread32First(list, &mut one);
        while more.is_ok() {
            if one.th32OwnerProcessID == GetCurrentProcessId() {
                found.push(format!("{} {}", one.th32ThreadID, began(one.th32ThreadID)));
            }
            more = Thread32Next(list, &mut one);
        }
        let _ = CloseHandle(list);
    }
    format!("{}: {}", found.len(), found.join(", "))
}

unsafe fn began(id: u32) -> String {
    unsafe {
        let Ok(thread) = OpenThread(THREAD_QUERY_INFORMATION, false, id) else {
            return "?".into();
        };
        let name = GetThreadDescription(thread).map_or(String::new(), |name| {
            let copy = name.to_string().unwrap_or_default();
            let _ = LocalFree(Some(HLOCAL(name.0.cast())));
            copy
        });
        let mut address: *const c_void = std::ptr::null();
        let _ = NtQueryInformationThread(
            thread,
            ThreadQuerySetWin32StartAddress,
            (&raw mut address).cast(),
            size_of_val(&address) as u32,
            std::ptr::null_mut(),
        );
        let _ = CloseHandle(thread);
        let (mut module, mut file) = (HMODULE::default(), [0u16; 512]);
        let flags =
            GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT;
        let place = if GetModuleHandleExW(flags, PCWSTR(address.cast()), &mut module).is_ok() {
            GetModuleFileNameW(Some(module), &mut file);
            // Only the last part: the folders could name a person.
            let file = text(&file);
            let file = file.rsplit('\\').next().unwrap_or_default();
            format!("{file}+{:x}", address as usize - module.0 as usize)
        } else {
            "no module".into()
        };
        format!("[{name}] {place}")
    }
}

/// A small square that changes its colour all the time.
struct Moving(Arc<AtomicBool>, Option<thread::JoinHandle<()>>);

impl Moving {
    fn start() -> Self {
        let over = Arc::new(AtomicBool::new(false));
        let ended = over.clone();
        let thread = thread::spawn(move || unsafe {
            let made = CreateWindowExW(
                WS_EX_TOPMOST | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
                w!("STATIC"),
                w!(""),
                WS_POPUP | WS_VISIBLE,
                100,
                100,
                400,
                400,
                None,
                None,
                None,
                None,
            );
            let Ok(window) = made else {
                return note("no window that moves");
            };
            let all = RECT {
                right: 400,
                bottom: 400,
                ..Default::default()
            };
            let brushes = [0x40_60_90, 0x60_90_C0].map(|colour| CreateSolidBrush(COLORREF(colour)));
            for brush in brushes.iter().cycle() {
                if ended.load(Relaxed) {
                    break;
                }
                let mut message = MSG::default();
                while PeekMessageW(&mut message, None, 0, 0, PM_REMOVE).as_bool() {
                    DispatchMessageW(&message);
                }
                let paper = GetDC(Some(window));
                FillRect(paper, &all, *brush);
                ReleaseDC(Some(window), paper);
                // About 30 times a second.
                thread::sleep(Duration::from_millis(33));
            }
            let _ = DestroyWindow(window);
        });
        Self(over, Some(thread))
    }
}

impl Drop for Moving {
    fn drop(&mut self) {
        self.0.store(true, Relaxed);
        if let Some(thread) = self.1.take() {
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

/// Whether the graphics card still works for this program.
pub fn health(gpu: &Gpu) -> String {
    answer(&unsafe { gpu.device.GetDeviceRemovedReason() })
}

/// The brightest spot, 0 to 255. 0: all black.
pub fn brightest(gpu: &Gpu, picture: &ID3D11Texture2D) -> Answer<u8> {
    // Windows' own picture is a shared one, which can't be read directly.
    let plain = super::capture::copy(gpu, picture, &Arc::default())?;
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
        open_book(&file, SystemTime::now()).unwrap();
        listen_to_screen();
        note(&format!("{}; threads: {}", screens(), threads()));
        open(Duration::from_secs(5));
        let book = std::fs::read_to_string(&file).unwrap();
        println!("{book}");
        let _ = std::fs::remove_file(&file);
        assert!(book.contains("threads: ") && book.contains("host: its side ended"));
        if super::super::capture::main_screen().is_ok() {
            assert!(book.contains("RESULT: h264: the first"));
        }
    }
}
