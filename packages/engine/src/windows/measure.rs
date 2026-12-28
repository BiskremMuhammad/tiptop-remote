//! Writes down when each step of showing this PC's screen happens, when it is opened several times. For `examples/screen_timing.rs`,
//! never in a release. It runs what a device that opens this PC runs, with both ends in this program: no network, no saved keys, and
//! nothing of what is on the screen is kept, only how bright its brightest spot is.

use std::{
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

use tokio::time::{Instant as Then, timeout, timeout_at};
use windows::{
    Wdk::System::Threading::{NtQueryInformationThread, ThreadQuerySetWin32StartAddress},
    Win32::{
        Foundation::*,
        Graphics::{
            Direct3D11::*,
            Dxgi::{Common::DXGI_FORMAT_B8G8R8A8_UNORM, *},
            Gdi::*,
        },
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
    capture::{Capture, copy, main_screen},
    demo::{Memory, SoftKey},
    encode::{ScreenEncoder, can_make},
    gpu::Gpu,
    host::{Awake, plain_pc},
};
use crate::{
    Channel, Encoder, Error, FileProgress, H264, HEVC, HostSession, Opened, PeerStore,
    PlatformError, SessionEvents, SigningKey, ViewerSession, bindings::runtime,
};

/// Time to let go of the mouse.
const HANDS_OFF: Duration = Duration::from_secs(5);
const DARK: Duration = Duration::from_secs(20);
/// A viewer gives up after 15 seconds without a picture, and that belongs to it.
const OPENING: Duration = Duration::from_secs(17);
/// How long it goes on after the first picture.
const AFTER_FIRST: Duration = Duration::from_secs(3);
const BETWEEN: Duration = Duration::from_secs(3);
/// Whatever hangs, each process ends.
const AT_MOST: Duration = Duration::from_secs(160);

/// When it began, and where it writes.
static BOOK: OnceLock<(SystemTime, Mutex<File>)> = OnceLock::new();
/// What Windows says about the screen: 0 off, 1 on, 2 dimmed.
static SCREEN: AtomicU32 = AtomicU32::new(u32::MAX);
/// The way of the version before this one: one copy of the screen for the whole session, always of the same screen, and no nudge.
static EARLIER_WAY: AtomicBool = AtomicBool::new(false);
/// Tells Direct3D to really let go of what isn't used any more.
static FLUSHES: AtomicBool = AtomicBool::new(false);

pub fn is_earlier_way() -> bool {
    EARLIER_WAY.load(Relaxed)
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

/// Opens this PC's screen again and again in one process, with the screen on. If that fails, new processes try the same with one thing
/// changed each. Without arguments it is the one that starts the others. Returns the number of openings without a picture.
pub fn screen_timing(file: &Path, arguments: &[String]) -> std::io::Result<i32> {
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
    note(&format!("cards and screens: {}", screens()));
    let mut failures = 0;
    let mut openings = |count| {
        for number in 1..=count {
            note(&format!("--- opening {number} of {count}"));
            failures += i32::from(!open(OPENING));
            note(&format!("threads: {}", threads()));
            thread::sleep(BETWEEN);
        }
    };
    match way.as_str() {
        "as it is" => openings(4),
        "the earlier way" => {
            EARLIER_WAY.store(true, Relaxed);
            openings(3);
        }
        "something moves" => {
            let moving = Moving::start();
            openings(2);
            drop(moving);
        }
        "flush" => {
            FLUSHES.store(true, Relaxed);
            openings(3);
        }
        "copies first" => {
            copy_only();
            openings(1);
        }
        "encoder first" => {
            if let Err(error) = encode_only() {
                note(&format!("couldn't encode: {}", code(&error)));
            }
            openings(1);
        }
        "only copies" => copy_only(),
        "dark" => {
            thread::sleep(HANDS_OFF);
            stay_dark();
            let watcher = Watcher::start();
            openings(2);
            drop(watcher);
        }
        _ => note("nobody knows this way"),
    }
    if way == "as it is" && failures > 0 {
        note("--- another process copies the screen while this one still runs");
        run("only copies", start);
    }
    note(&format!("=== {way}: {failures} openings without a picture"));
    Ok(failures)
}

fn lead(file: &Path) -> std::io::Result<i32> {
    let start = SystemTime::now();
    File::create(file)?;
    open_book(file, start)?;
    let start = start.duration_since(UNIX_EPOCH).unwrap_or_default();
    note(&format!(
        "started at {} s of the Unix time",
        start.as_secs()
    ));
    let failures = run("as it is", start);
    if failures != 0 {
        for way in [
            "the earlier way",
            "something moves",
            "flush",
            "copies first",
            "encoder first",
        ] {
            run(way, start);
        }
    }
    note("finished");
    Ok(failures)
}

/// A new process.
fn run(way: &str, start: Duration) -> i32 {
    note(&format!("=== a new process: {way}"));
    let ended = std::env::current_exe().and_then(|own| {
        Command::new(own)
            .args([way, &start.as_millis().to_string()])
            .status()
    });
    let code = ended.map(|ended| ended.code().unwrap_or(-1));
    note(&format!("=== it ended with {code:?}"));
    code.unwrap_or(-1)
}

fn open_book(file: &Path, start: SystemTime) -> std::io::Result<()> {
    let file = File::options().create(true).append(true).open(file)?;
    let _ = BOOK.set((start, Mutex::new(file)));
    Ok(())
}

/// Copies the screen without any encoder.
fn copy_only() {
    note("--- copies only, no encoder");
    let start = || -> Answer<_> {
        let (adapter, output) = main_screen()?;
        let gpu = Arc::new(Gpu::new(Some(&adapter.cast()?))?);
        let count = AtomicU32::new(0);
        Ok(Capture::start(gpu, output, move |_| {
            if count.fetch_add(1, Relaxed) == 0 {
                note("RESULT: copies only: the first picture");
            }
        }))
    };
    match start() {
        Ok(Ok(capture)) => {
            thread::sleep(Duration::from_secs(4));
            drop(capture);
        }
        Ok(Err(error)) => note(&format!("no thread: {error}")),
        Err(error) => note(&format!("couldn't copy: {}", code(&error))),
    }
    note(&format!("threads: {}", threads()));
    thread::sleep(BETWEEN);
}

/// Encodes a painted picture without copying the screen.
fn encode_only() -> Answer<()> {
    note("--- encoder only, no copies");
    super::start_media()?;
    let (adapter, output) = main_screen()?;
    let place = unsafe { output.GetDesc()? }.DesktopCoordinates;
    let size = (
        (place.right - place.left) as u32,
        (place.bottom - place.top) as u32,
    );
    let gpu = Arc::new(Gpu::new(Some(&adapter.cast()?))?);
    let painted = gpu.texture(size, DXGI_FORMAT_B8G8R8A8_UNORM, D3D11_BIND_SHADER_RESOURCE)?;
    let codec = if can_make(HEVC) { HEVC } else { H264 };
    let (mut encoder, pool) = (ScreenEncoder::new(gpu.clone(), codec), Arc::default());
    for number in 0..5u32 {
        let pixels = vec![0xFF40_3020 + number * 16; (size.0 * size.1) as usize];
        let row = size.0 * 4;
        unsafe {
            (gpu.context).UpdateSubresource(&painted, 0, None, pixels.as_ptr().cast(), row, 0)
        };
        let is_made = encoder.encode(&copy(&gpu, &painted, &pool)?, number == 0);
        note(&format!(
            "encoder only: picture {number}: {}",
            is_made.is_some()
        ));
    }
    drop((encoder, pool, painted, gpu));
    note(&format!("threads: {}", threads()));
    thread::sleep(BETWEEN);
    Ok(())
}

/// Whether a picture came.
fn open(at_most: Duration) -> bool {
    note(&format!("input goes to the desktop {}", input_desktop()));
    let done = runtime().and_then(|runtime| runtime.block_on(show(at_most)));
    done.unwrap_or_else(|error| {
        note(&format!("couldn't measure: {error}"));
        false
    })
}

/// What `Hosting` and a viewer do once a device was let in.
async fn show(at_most: Duration) -> Result<bool, Error> {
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
    Ok(count > 0)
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

// MARK: What stays

/// Lets go of everything that isn't used any more, if this way does that.
pub fn flush(gpu: &Gpu) {
    if FLUSHES.load(Relaxed) {
        unsafe {
            gpu.context.ClearState();
            gpu.context.Flush();
        }
        thread::sleep(Duration::from_millis(100));
        note("flushed");
    }
}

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
                120,
                120,
                None,
                None,
                None,
                None,
            );
            let Ok(window) = made else {
                return note("no window that moves");
            };
            let all = RECT {
                right: 120,
                bottom: 120,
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
                thread::sleep(Duration::from_millis(50));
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
        open_book(&file, SystemTime::now()).unwrap();
        listen_to_screen();
        let watcher = Watcher::start();
        open(OPENING);
        copy_only();
        encode_only().unwrap();
        note(&format!("threads: {}", threads()));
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
