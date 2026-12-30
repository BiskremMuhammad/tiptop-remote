//! This PC's own wallpaper, for its picture on the owner's other devices.
//!
//! It comes from the copy that Windows keeps, never from the original, which may be on another computer, and never from the
//! screen. There is no Start sign with it: Windows offers its own one in no documented way. Whether the taskbar is light goes
//! along.

use std::{
    fs,
    os::windows::ffi::OsStrExt,
    path::{Path, PathBuf},
    sync::{Arc, Mutex, PoisonError, mpsc},
    thread,
    time::{Duration, Instant, SystemTime},
};

use windows::{
    Win32::{
        Foundation::{ERROR_SUCCESS, RECT},
        Graphics::Imaging::*,
        Storage::FileSystem::GetDriveTypeW,
        System::{
            Com::{
                CLSCTX_ALL, CLSCTX_INPROC_SERVER, COINIT_MULTITHREADED, CoCreateInstance,
                CoInitializeEx, CoTaskMemFree, CoUninitialize,
            },
            Registry::{HKEY_CURRENT_USER, RRF_RT_REG_BINARY, RRF_RT_REG_DWORD, RegGetValueW},
            RemoteDesktop::*,
            StationsAndDesktops::{CloseDesktop, DESKTOP_READOBJECTS, OpenInputDesktop},
        },
        UI::Shell::*,
    },
    core::{GUID, HSTRING, PWSTR, w},
};

use crate::{
    WallpaperVisits,
    wallpaper::{
        Pixels, PlainJpeg, WallpaperFile,
        keeper::Keeper,
        layout::{Area, Layout, Position},
    },
};

/// Windows tells windows about a new wallpaper, but not reliably about the next one of a slideshow.
const PAUSE: Duration = Duration::from_secs(30);
const LARGEST_COPY: u64 = 200 * 1024 * 1024;

/// Keeps what the owner's devices get up to date, until it is dropped.
pub struct Sharing {
    is_over: Arc<Mutex<bool>>,
    _wake: mpsc::Sender<()>,
}

impl Drop for Sharing {
    fn drop(&mut self) {
        *self.is_over.lock().unwrap_or_else(PoisonError::into_inner) = true;
    }
}

impl Sharing {
    pub fn start(visits: Arc<WallpaperVisits>) -> std::io::Result<Self> {
        // Whoever asks before the first picture is made waits a little for it.
        visits.prepare();
        let is_over = Arc::new(Mutex::new(false));
        let (wake, over) = mpsc::channel::<()>();
        let ended = is_over.clone();
        // Under the lock, so that nothing is shown after it was turned off.
        let shown = visits.clone();
        let show = move |file: Option<WallpaperFile>| {
            let is_over = ended.lock().unwrap_or_else(PoisonError::into_inner);
            if !*is_over {
                shown.show(file);
            }
        };
        thread::Builder::new()
            .name("tiptop-wallpaper".into())
            .spawn(move || {
                let _com = Com::start();
                let mut keeper = Keeper::default();
                loop {
                    // First, so that it is there when the picture is.
                    visits.show_bar(has_light_bar());
                    // While it is locked, the last one stays.
                    if !is_locked()
                        && let Some(file) = keeper.look(look(), Instant::now(), Look::make)
                    {
                        show(file);
                    }
                    if over.recv_timeout(PAUSE) != Err(mpsc::RecvTimeoutError::Timeout) {
                        return;
                    }
                }
            })?;
        Ok(Self {
            is_over,
            _wake: wake,
        })
    }
}

struct Com(bool);

impl Com {
    fn start() -> Self {
        Self(unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) }.is_ok())
    }
}

impl Drop for Com {
    fn drop(&mut self) {
        if self.0 {
            unsafe { CoUninitialize() };
        }
    }
}

/// Or Windows asks for an administrator.
pub(super) fn is_locked() -> bool {
    session_is_locked()
        || match unsafe { OpenInputDesktop(Default::default(), false, DESKTOP_READOBJECTS) } {
            Ok(desktop) => {
                let _ = unsafe { CloseDesktop(desktop) };
                false
            }
            Err(_) => true,
        }
}

/// What Windows itself says about the person who is signed in here. `false` when it says nothing.
fn session_is_locked() -> bool {
    let (mut about, mut size) = (PWSTR::null(), 0);
    let asked = unsafe {
        WTSQuerySessionInformationW(
            None,
            WTS_CURRENT_SESSION,
            WTSSessionInfoEx,
            &mut about,
            &mut size,
        )
    };
    if asked.is_err() || about.is_null() {
        return false;
    }
    let is_whole = size as usize >= size_of::<WTSINFOEXW>();
    let is_locked = is_whole && {
        let about = unsafe { about.0.cast::<WTSINFOEXW>().read_unaligned() };
        about.Level == 1
            && unsafe { about.Data.WTSInfoExLevel1 }.SessionFlags == WTS_SESSIONSTATE_LOCK as i32
    };
    unsafe { WTSFreeMemory(about.0.cast()) };
    is_locked
}

/// Everything that the picture depends on. When it is the same, so is the picture.
#[derive(Debug, Clone, PartialEq)]
struct Look {
    main: Area,
    all: Area,
    colour: [u8; 3],
    position: Position,
    /// `None` when it is a plain colour.
    copy: Option<Copy>,
}

#[derive(Debug, Clone, PartialEq)]
struct Copy {
    file: PathBuf,
    /// Where the original is. Only compared, never opened.
    original: String,
    changed: Option<SystemTime>,
    size: u64,
}

/// `None` when it can't be found out right now.
fn look() -> Option<Look> {
    let desktop: IDesktopWallpaper =
        unsafe { CoCreateInstance(&DesktopWallpaper, None, CLSCTX_ALL) }.ok()?;
    let mut screens = vec![];
    for index in 0..unsafe { desktop.GetMonitorDevicePathCount() }.ok()? {
        // Windows also remembers screens that aren't there now.
        let Some(id) = text(unsafe { desktop.GetMonitorDevicePathAt(index) }) else {
            continue;
        };
        let id = HSTRING::from(id);
        if let Ok(rect) = unsafe { desktop.GetMonitorRECT(&id) }
            && rect.right > rect.left
            && rect.bottom > rect.top
        {
            screens.push((id, rect));
        }
    }
    let is_main = |(_, rect): &&(HSTRING, RECT)| (rect.left, rect.top) == (0, 0);
    let (id, main) = screens.iter().find(is_main)?;
    let colour = unsafe { desktop.GetBackgroundColor() }
        .ok()?
        .0
        .to_le_bytes();
    let original = text(unsafe { desktop.GetWallpaper(id) })?;
    let copy = if original.is_empty() {
        None
    } else {
        Some(copy_of(original, screens.len() == 1)?)
    };
    #[allow(non_upper_case_globals)]
    let position = match unsafe { desktop.GetPosition() }.ok()? {
        DWPOS_CENTER => Position::Center,
        DWPOS_TILE => Position::Tile,
        DWPOS_STRETCH => Position::Stretch,
        DWPOS_FIT => Position::Fit,
        DWPOS_SPAN => Position::Span,
        _ => Position::Fill,
    };
    let around = screens.iter().fold(*main, |all, (_, one)| RECT {
        left: all.left.min(one.left),
        top: all.top.min(one.top),
        right: all.right.max(one.right),
        bottom: all.bottom.max(one.bottom),
    });
    Some(Look {
        main: area(main),
        all: area(&around),
        colour: [colour[0], colour[1], colour[2]],
        position,
        copy,
    })
}

fn area(rect: &RECT) -> Area {
    let side = |from: i32, to: i32| to.saturating_sub(from).max(0) as u32;
    let (width, height) = (side(rect.left, rect.right), side(rect.top, rect.bottom));
    (rect.left, rect.top, width, height)
}

/// Windows lent it to us.
fn text(lent: windows::core::Result<PWSTR>) -> Option<String> {
    let lent = lent.ok().filter(|lent| !lent.is_null())?;
    let text = unsafe { lent.to_string() }.ok();
    unsafe { CoTaskMemFree(Some(lent.as_ptr().cast())) };
    text
}

/// The copy that Windows made of this picture when it became the wallpaper. With different pictures on several screens there are
/// several, and the registry says which is which.
fn copy_of(original: String, is_only_screen: bool) -> Option<Copy> {
    let folder = PathBuf::from(std::env::var_os("APPDATA")?).join(r"Microsoft\Windows\Themes");
    if !is_here(&folder) {
        return None;
    }
    let is_of = |value: &str| {
        let kept = original_in(&registry(value)?)?;
        (kept.to_lowercase() == original.to_lowercase()).then_some(())
    };
    let numbered = (0..16).map(|number| {
        let value = format!("TranscodedImageCache_{number:03}");
        (value, format!("Transcoded_{number:03}"))
    });
    let common = ("TranscodedImageCache".into(), "TranscodedWallpaper".into());
    let found = std::iter::once(common)
        .chain(numbered)
        .find(|(value, _)| is_of(value).is_some());
    let name = match found {
        Some((_, name)) => name,
        None if is_only_screen => "TranscodedWallpaper".into(),
        // Better none than the one of another screen.
        None => return None,
    };
    let file = folder.join(name);
    let about = fs::symlink_metadata(&file).ok()?;
    (about.is_file() && (1..=LARGEST_COPY).contains(&about.len())).then(|| Copy {
        file,
        original,
        changed: about.modified().ok(),
        size: about.len(),
    })
}

/// Companies may keep a person's folders on a server.
fn is_here(folder: &Path) -> bool {
    const REMOTE: u32 = 4;
    let start: Vec<u16> = folder.as_os_str().encode_wide().take(3).collect();
    let [drive, b, c] = start[..] else {
        return false;
    };
    let is_drive = (b, c) == (b':'.into(), b'\\'.into());
    let root = HSTRING::from_wide(&[drive, b, c]);
    is_drive && unsafe { GetDriveTypeW(&root) } != REMOTE
}

fn registry(value: &str) -> Option<Vec<u8>> {
    let mut bytes = vec![0; 64 * 1024];
    let mut size = bytes.len() as u32;
    let result = unsafe {
        RegGetValueW(
            HKEY_CURRENT_USER,
            w!(r"Control Panel\Desktop"),
            &HSTRING::from(value),
            RRF_RT_REG_BINARY,
            None,
            Some(bytes.as_mut_ptr().cast()),
            Some(&mut size),
        )
    };
    bytes.truncate(size as usize);
    (result == ERROR_SUCCESS).then_some(bytes)
}

/// The person's own choice for the taskbar under Settings, Personalisation, Colours. Only read. `None` when it isn't there.
fn has_light_bar() -> Option<bool> {
    let mut value = 0u32;
    let mut size = size_of::<u32>() as u32;
    let result = unsafe {
        RegGetValueW(
            HKEY_CURRENT_USER,
            w!(r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"),
            w!("SystemUsesLightTheme"),
            RRF_RT_REG_DWORD,
            None,
            Some((&raw mut value).cast()),
            Some(&mut size),
        )
    };
    (result == ERROR_SUCCESS).then_some(value != 0)
}

/// Its size and date come first, then the path up to a zero.
fn original_in(value: &[u8]) -> Option<String> {
    let units = value.get(24..)?.as_chunks().0.iter();
    let path: Vec<u16> = units
        .map(|unit| u16::from_le_bytes(*unit))
        .take_while(|unit| *unit != 0)
        .collect();
    (!path.is_empty()).then(|| String::from_utf16_lossy(&path))
}

impl Look {
    fn make(&self) -> Option<WallpaperFile> {
        let pixels = match &self.copy {
            None => Pixels::plain(self.colour),
            Some(copy) => {
                let bytes = fs::read(&copy.file).ok()?;
                self.drawn(&bytes)?
            }
        };
        Some(WallpaperFile::new(&PlainJpeg::from_pixels(pixels)?))
    }

    fn drawn(&self, bytes: &[u8]) -> Option<Pixels> {
        let mut layout = None;
        let rgb = read(bytes, |size| {
            layout = Layout::new(self.position, size, self.main, self.all);
            Some(layout.as_ref()?.picture)
        })?;
        layout?.draw(&rgb, self.colour)
    }
}

/// The formats that Windows keeps its copy in. Others would reach whatever decoders happen to be installed.
fn format(bytes: &[u8]) -> Option<&'static GUID> {
    match bytes {
        [0xFF, 0xD8, 0xFF, ..] => Some(&GUID_ContainerFormatJpeg),
        [0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A, ..] => Some(&GUID_ContainerFormatPng),
        [b'B', b'M', ..] => Some(&GUID_ContainerFormatBmp),
        _ => None,
    }
}

/// Red, green and blue of a picture, in the size that `fit` makes of its own.
fn read(bytes: &[u8], fit: impl FnOnce((u32, u32)) -> Option<(u32, u32)>) -> Option<Vec<u8>> {
    let format = format(bytes)?;
    let read = || -> windows::core::Result<Option<Vec<u8>>> {
        unsafe {
            let factory: IWICImagingFactory =
                CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER)?;
            let stream = factory.CreateStream()?;
            stream.InitializeFromMemory(bytes)?;
            let on_demand = WICDecodeMetadataCacheOnDemand;
            let decoder = factory.CreateDecoder(format, &GUID_VendorMicrosoftBuiltIn)?;
            decoder.Initialize(&stream, on_demand)?;
            let frame = decoder.GetFrame(0)?;
            let (mut width, mut height) = (0, 0);
            frame.GetSize(&mut width, &mut height)?;
            let Some((width, height)) = fit((width, height)) else {
                return Ok(None);
            };
            let plain = factory.CreateFormatConverter()?;
            plain.Initialize(
                &frame,
                &GUID_WICPixelFormat24bppRGB,
                WICBitmapDitherTypeNone,
                None,
                0.0,
                WICBitmapPaletteTypeCustom,
            )?;
            let scaler = factory.CreateBitmapScaler()?;
            scaler.Initialize(&plain, width, height, WICBitmapInterpolationModeFant)?;
            let mut rgb = vec![0; width as usize * height as usize * 3];
            scaler.CopyPixels(std::ptr::null(), width * 3, &mut rgb)?;
            Ok(Some(rgb))
        }
    };
    read().ok().flatten()
}

#[cfg(test)]
mod tests {
    use super::*;

    const SCREEN: Area = (0, 0, 640, 360);

    #[test]
    fn a_copy_becomes_the_picture_that_travels() {
        let _com = Com::start();
        // Left half red, right half blue.
        let row = [[250, 10, 20].repeat(200), [10, 20, 250].repeat(200)].concat();
        let pixels = Pixels::new(400, 200, row.repeat(200)).unwrap();
        let copy = PlainJpeg::from_pixels(pixels).unwrap();
        let look = Look {
            main: SCREEN,
            all: SCREEN,
            colour: [0, 200, 0],
            position: Position::Fit,
            copy: None,
        };
        // 640 by 320, with 20 rows of the colour above and below.
        let drawn = look.drawn(copy.data()).unwrap();
        let made = PlainJpeg::from_pixels(drawn).unwrap();
        assert_eq!(made.size(), (640, 360));
        let rgb = read(made.data(), Some).unwrap();
        for (x, y, colour) in [
            (100, 5, [0, 200, 0]),
            (100, 180, [250, 10, 20]),
            (500, 180, [10, 20, 250]),
            (500, 355, [0, 200, 0]),
        ] {
            let found = &rgb[(y * 640 + x) * 3..][..3];
            let is_near = |(found, wanted): (&u8, u8)| found.abs_diff(wanted) < 16;
            assert!(found.iter().zip(colour).all(is_near), "{x} {y} {found:?}");
        }
        assert!(look.drawn(b"not a picture").is_none());
        let plain = look.make().unwrap();
        assert!(plain != WallpaperFile::new(&made));
    }

    /// Decoded without a file extension or anything else that could say another format.
    #[test]
    fn only_the_formats_that_windows_keeps_are_read() {
        let _com = Com::start();
        // One red dot in 24 bits, upside down as usual.
        let mut bmp = b"BM".to_vec();
        for number in [58u32, 0, 54, 40, 1, 1, 1 | 24 << 16, 0, 4, 0, 0, 0, 0] {
            bmp.extend(number.to_le_bytes());
        }
        bmp.extend([20, 10, 250, 0]);
        assert_eq!(read(&bmp, Some), Some(vec![250, 10, 20]));
        for other in [
            &b"GIF89a"[..],
            b"II*\0",
            b"RIFF\0\0\0\0WEBP",
            b"\0\0\0\x18ftypheic",
            b"",
        ] {
            assert!(format(other).is_none());
        }
        assert!(format(b"\x89PNG\r\n\x1a\n").is_some());
    }

    /// Whatever this machine has. It must never fail in another way than saying so.
    #[test]
    fn this_machines_own_wallpaper() {
        let _com = Com::start();
        let look = look();
        println!(
            "locked: {}, light bar: {:?}, {look:?}",
            is_locked(),
            has_light_bar()
        );
        if let Some(look) = look {
            println!("ready: {}", look.make().is_some());
        }
    }

    #[test]
    fn the_registry_says_which_copy_is_which() {
        let path: Vec<u8> = "C:\\ä.jpg\0rest"
            .encode_utf16()
            .flat_map(u16::to_le_bytes)
            .collect();
        let value = [&[0; 24][..], &path].concat();
        assert_eq!(original_in(&value).as_deref(), Some("C:\\ä.jpg"));
        assert!(original_in(&[0; 10]).is_none() && original_in(&[0; 40]).is_none());
        assert!(!is_here(Path::new(r"\\server\share\Themes")) && is_here(Path::new(r"C:\Users")));
        assert!(!is_here(Path::new("")));
    }
}
