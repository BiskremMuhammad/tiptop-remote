//! What a Windows app needs and C# does badly. `bindings.rs` next door has what every platform needs.
//!
//! ```csharp
//! var pc = new WindowsPc("Office PC", folder);          // keys and sealed files
//! pc.Browse(finder);                                    // computers on this network
//! pc.SetWindow(hwnd); await pc.Prepare();               // Windows Hello, once, to make the key
//! var session = await pc.Open(key, address, port, attempt, prompts, events);   // asks every time
//! var screen = new RemoteScreen(session, panel, hwnd, …);                      // pictures out, keys in
//! ```
#![allow(unsafe_code)]

mod capture;
mod decode;
#[cfg(feature = "demo")]
mod demo;
mod discovery;
mod encode;
pub(crate) mod files;
mod gpu;
mod host;
mod input;
mod keyboard;
mod keys;
mod scancodes;
mod screen;
mod wallpaper;

use std::{
    path::Path,
    sync::{
        Arc, Mutex, PoisonError,
        atomic::{AtomicBool, Ordering::Relaxed},
    },
};

use windows::Win32::{
    Media::MediaFoundation::{MF_VERSION, MFSTARTUP_LITE, MFStartup},
    System::Power::{GetSystemPowerStatus, SYSTEM_POWER_STATUS},
};

use tokio::sync::watch;

pub use discovery::Nearby;
pub use host::{Host, HostEvents, HostState, PairingRequest};

use crate::{
    Error, H264, HEVC, PlatformError, SessionEvents, SignReason, SigningKey, ViewerPrompts,
    bindings::{Session, Tiptop, blocking},
    peers::Storage,
    wallpaper::{
        Pixels, PlainJpeg, guarded,
        lit::{Bar, ScreenPlace, light, lit_or_dark},
    },
};
use discovery::Browser;
use keyboard::{KeyboardHook, Pressed};
use keys::{DeviceKey, SealedFiles, ViewerKey};
use screen::{Coming, Glass, Shape};

/// Media Foundation counts these, and the app needs it until it ends.
fn start_media() -> windows::core::Result<()> {
    unsafe { MFStartup(MF_VERSION, MFSTARTUP_LITE) }
}

fn failed(what: &str, error: impl std::fmt::Display) -> Error {
    Error::Platform {
        why: format!("{what}: {error}"),
    }
}

/// Whether this PC can show HEVC. If not, other computers are asked for H.264.
#[uniffi::export]
pub fn can_show_hevc() -> bool {
    start_media().is_ok() && decode::can_show(HEVC)
}

/// Whether it runs on mains power.
#[uniffi::export]
pub fn is_plugged_in() -> bool {
    let mut status = SYSTEM_POWER_STATUS::default();
    unsafe { GetSystemPowerStatus(&mut status) }.is_ok() && status.ACLineStatus == 1
}

/// Blue, green, red and opacity for each pixel, with the colours already dimmed by the opacity.
#[derive(uniffi::Record)]
pub struct Bitmap {
    pub width: u32,
    pub height: u32,
    pub pixels: Vec<u8>,
}

/// A computer's own wallpaper, ready to be drawn on its picture.
#[derive(uniffi::Object)]
pub struct ScreenPicture(Pixels);

/// `jpeg`: the one from `Wallpapers.wallpaper`. `None` if it can't be opened, whatever the reason: the screen stays dark then.
#[uniffi::export]
pub fn open_screen_picture(jpeg: Vec<u8>) -> Option<Arc<ScreenPicture>> {
    let pixels = guarded(|| PlainJpeg::new(jpeg)?.pixels())?;
    Some(Arc::new(ScreenPicture(pixels)))
}

/// The same for a wallpaper that belongs to the app.
#[uniffi::export]
pub fn open_own_picture(path: String) -> Option<Arc<ScreenPicture>> {
    let webp = WebP::read(&path)?;
    let rgb = webp
        .pixels()
        .flat_map(|[red, green, blue, _]| [red, green, blue]);
    let pixels = Pixels::new(webp.width, webp.height, rgb.collect())?;
    Some(Arc::new(ScreenPicture(pixels)))
}

/// The dock, taskbar or side dock that a system shows, ready to be drawn over a wallpaper.
#[derive(uniffi::Object)]
pub struct BarPicture(Bar);

/// `None` if it isn't there.
#[uniffi::export]
pub fn open_bar(path: String) -> Option<Arc<BarPicture>> {
    let webp = WebP::read(&path)?;
    let rgba: Vec<u8> = webp.pixels().flatten().collect();
    Some(Arc::new(BarPicture(Bar::new(
        webp.width,
        webp.height,
        &rgba,
    )?)))
}

/// One of the app's own files. Not every Windows can read them.
struct WebP {
    width: u32,
    height: u32,
    has_alpha: bool,
    bytes: Vec<u8>,
}

impl WebP {
    fn read(path: &str) -> Option<Self> {
        let bytes = std::fs::read(path).ok()?;
        let mut decoder = image_webp::WebPDecoder::new(std::io::Cursor::new(bytes)).ok()?;
        let (width, height) = decoder.dimensions();
        let mut bytes = vec![0; decoder.output_buffer_size()?];
        decoder.read_image(&mut bytes).ok()?;
        Some(Self {
            width,
            height,
            has_alpha: decoder.has_alpha(),
            bytes,
        })
    }

    /// Red, green, blue and opacity.
    fn pixels(&self) -> impl Iterator<Item = [u8; 4]> + '_ {
        let size = if self.has_alpha { 4 } else { 3 };
        let pixels = self.bytes.chunks_exact(size);
        pixels.map(|pixel| [pixel[0], pixel[1], pixel[2], *pixel.get(3).unwrap_or(&255)])
    }
}

/// Reads the picture of a device. `None` if it isn't there.
/// `screens`: where its black screens are. They get the `wallpaper`, or look switched off without one. `bars`: one for each
/// screen to lay over the wallpaper, or `None` where none belongs. A wallpaper that can't be drawn counts as none.
#[uniffi::export]
pub fn read_webp(
    path: String,
    screens: Vec<ScreenPlace>,
    wallpaper: Option<Arc<ScreenPicture>>,
    bars: Vec<Option<Arc<BarPicture>>>,
) -> Option<Bitmap> {
    let wallpaper = wallpaper.as_ref().map(|wallpaper| &wallpaper.0);
    let bars: Vec<Option<&Bar>> = bars.iter().map(|bar| Some(&bar.as_ref()?.0)).collect();
    lit_or_dark(wallpaper, |wallpaper| {
        draw(&path, &screens, wallpaper, &bars)
    })
}

fn draw(
    path: &str,
    screens: &[ScreenPlace],
    wallpaper: Option<&Pixels>,
    bars: &[Option<&Bar>],
) -> Option<Bitmap> {
    let webp = WebP::read(path)?;
    let (width, height) = (webp.width, webp.height);
    let mut pixels = Vec::with_capacity(width as usize * height as usize * 4);
    for [red, green, blue, alpha] in webp.pixels() {
        let dimmed = |colour: u8| ((u16::from(colour) * u16::from(alpha) + 127) / 255) as u8;
        pixels.extend([dimmed(blue), dimmed(green), dimmed(red), alpha]);
    }
    let size = (width as usize, height as usize);
    light(&mut pixels, size, screens, wallpaper, bars);
    Some(Bitmap {
        width,
        height,
        pixels,
    })
}

/// Keeps this PC from sleeping until it is let go. The screen still turns off.
#[derive(uniffi::Object)]
pub struct KeepAwake(#[allow(dead_code)] Option<host::Awake>);

#[uniffi::export]
impl KeepAwake {
    #[allow(clippy::new_without_default)]
    #[uniffi::constructor]
    pub fn new() -> Self {
        Self(host::Awake::new(false))
    }
}

/// One try to open a computer, for when the person changes their mind.
#[derive(uniffi::Object)]
pub struct Attempt(watch::Sender<bool>);

#[uniffi::export]
impl Attempt {
    #[allow(clippy::new_without_default)]
    #[uniffi::constructor]
    pub fn new() -> Self {
        Self(watch::Sender::new(false))
    }

    /// `open` then ends with `Cancelled`. Windows Hello may stay on the screen, but it no longer opens anything.
    pub fn cancel(&self) {
        self.0.send_replace(true);
    }
}

/// Return quickly.
#[uniffi::export(foreign)]
pub trait NearbyEvents: Send + Sync {
    fn found(&self, computers: Vec<Nearby>) -> Result<(), PlatformError>;
}

/// Hears about Windows Hello, so that the app can say why it is there. Return quickly.
#[uniffi::export(foreign)]
pub trait HelloEvents: Send + Sync {
    /// It is on the screen now, or it is gone.
    fn asking(&self, is_asking: bool) -> Result<(), PlatformError>;
}

type Told = Arc<Mutex<Option<Arc<dyn HelloEvents>>>>;

/// The key that needs a person, saying so when it does.
struct AskingKey {
    key: Arc<dyn SigningKey>,
    told: Told,
}

#[async_trait::async_trait]
impl SigningKey for AskingKey {
    fn public_key(&self) -> Result<Vec<u8>, PlatformError> {
        self.key.public_key()
    }

    async fn sign(&self, message: Vec<u8>, reason: SignReason) -> Result<Vec<u8>, PlatformError> {
        /// Says that it is gone, also when nobody waits for the signature any more.
        struct Asking(Option<Arc<dyn HelloEvents>>);
        impl Drop for Asking {
            fn drop(&mut self) {
                if let Some(events) = &self.0 {
                    let _ = events.asking(false);
                }
            }
        }
        let events = self
            .told
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone();
        if let Some(events) = &events {
            let _ = events.asking(true);
        }
        let _asking = Asking(events);
        self.key.sign(message, reason).await
    }
}

/// This PC, with its keys. Make one and keep it.
#[derive(uniffi::Object)]
pub struct WindowsPc {
    tiptop: Arc<Tiptop>,
    /// `None` in the demo.
    key: Option<Arc<ViewerKey>>,
    told: Told,
    browser: Mutex<Option<Browser>>,
    #[cfg(feature = "demo")]
    demo: Option<demo::Demo>,
}

#[uniffi::export]
impl WindowsPc {
    /// `folder`: for the sealed files. Fails on a PC without a security chip.
    #[uniffi::constructor]
    pub fn new(name: String, folder: String) -> Result<Self, Error> {
        const KEYS: &str = "Tiptop Remote";
        let storage: Arc<dyn Storage> = Arc::new(SealedFiles::open(
            Path::new(&folder),
            &format!("{KEYS} files"),
        )?);
        let key = Arc::new(ViewerKey::new(&format!("{KEYS} viewer"), storage.clone())?);
        let device_key = Arc::new(DeviceKey::open(&format!("{KEYS} device"))?);
        let told = Told::default();
        let asking = Arc::new(AskingKey {
            key: key.clone(),
            told: told.clone(),
        });
        let tiptop = Tiptop::new(name, asking, device_key, storage)?;
        if !can_show_hevc() {
            tiptop.set_codecs(vec![H264.into()]);
        }
        Ok(Self {
            tiptop: Arc::new(tiptop),
            key: Some(key),
            told,
            browser: Mutex::default(),
            #[cfg(feature = "demo")]
            demo: None,
        })
    }

    pub fn tiptop(&self) -> Arc<Tiptop> {
        self.tiptop.clone()
    }

    /// This PC as others see it, never proof of anything. Leave it out of the list of computers.
    pub fn own_id(&self) -> Result<String, Error> {
        Ok(crate::peers::id(&self.tiptop.device_key.public_key()?))
    }

    /// Windows Hello appears over it.
    pub fn set_window(&self, window: i64) {
        if let Some(key) = &self.key {
            key.set_window(window as isize);
        }
    }

    pub fn watch_hello(&self, events: Arc<dyn HelloEvents>) {
        *self.told.lock().unwrap_or_else(PoisonError::into_inner) = Some(events);
    }

    /// Makes the key that opens other computers if there is none yet, which asks for Windows Hello.
    /// Call it before the first `open`, pairing or sign-in.
    pub async fn prepare(&self) -> Result<(), Error> {
        let Some(key) = self.key.clone() else {
            return Ok(());
        };
        blocking(move || Ok(key.prepare()?)).await
    }

    /// Opens a computer, which asks for Windows Hello every time. `host`: the key of one in `Tiptop.hosts()`, which also works
    /// through the account's relay. Without it, this pairs with the computer at `address`.
    pub async fn open(
        &self,
        host: Option<Vec<u8>>,
        address: Option<String>,
        port: u16,
        attempt: Arc<Attempt>,
        prompts: Arc<dyn ViewerPrompts>,
        events: Arc<dyn SessionEvents>,
    ) -> Result<Arc<Session>, Error> {
        let open = async {
            match (host, address) {
                (Some(host), address) => {
                    let tiptop = &self.tiptop;
                    tiptop.open_host(host, address, port, prompts, events).await
                }
                (None, Some(address)) => {
                    let tiptop = &self.tiptop;
                    tiptop.open(address, port, None, prompts, events).await
                }
                (None, None) => Err(Error::Away),
            }
        };
        let mut given_up = attempt.0.subscribe();
        tokio::select! {
            session = open => session.map(Arc::new),
            _ = given_up.wait_for(|given_up| *given_up) => Err(Error::Cancelled),
        }
    }

    /// Tells about computers on this network, now and whenever that changes.
    pub fn browse(&self, events: Arc<dyn NearbyEvents>) {
        #[cfg(feature = "demo")]
        if let Some(demo) = &self.demo {
            let _ = events.found(demo.nearby());
            return;
        }
        *self.browser.lock().unwrap_or_else(PoisonError::into_inner) = Browser::start(move |all| {
            let _ = events.found(all);
        });
    }
}

#[cfg(feature = "demo")]
#[uniffi::export]
impl WindowsPc {
    /// Pretend computers, to see every screen on one PC. The connection, security and video are the real ones; only the keys
    /// and the picture are pretend. `uses_pin`: as if Windows Hello was dismissed. The PIN is 246810.
    #[uniffi::constructor]
    pub fn demo(uses_pin: bool) -> Result<Self, Error> {
        let told = Told::default();
        let (tiptop, demo) = demo::Demo::start(uses_pin, told.clone())?;
        Ok(Self {
            tiptop,
            key: None,
            told,
            browser: Mutex::default(),
            demo: Some(demo),
        })
    }
}

/// Return quickly.
#[uniffi::export(foreign)]
pub trait ScreenEvents: Send + Sync {
    /// The first picture is on the panel, or the first of a new size.
    fn sized(&self, width: u32, height: u32) -> Result<(), PlatformError>;
    /// This PC can't show the pictures.
    fn failed(&self, why: String) -> Result<(), PlatformError>;
}

/// The other computer's screen on a `SwapChainPanel`, and this PC's keyboard going there. It lives as long as the session.
#[derive(uniffi::Object)]
pub struct RemoteScreen {
    session: Arc<Session>,
    glass: Arc<Glass>,
    hook: Mutex<Option<KeyboardHook>>,
    is_over: Arc<AtomicBool>,
}

#[uniffi::export]
impl RemoteScreen {
    /// On the app's own thread. `panel`: the panel's `IUnknown`. `window`: keys go to the other computer while it is in front.
    /// Sizes are in real pixels; `scale` is how many of them one of the app's has.
    #[allow(clippy::too_many_arguments)]
    #[uniffi::constructor]
    pub fn new(
        session: Arc<Session>,
        panel: i64,
        window: i64,
        width: u32,
        height: u32,
        scale: f32,
        alt_is_command: bool,
        events: Arc<dyn ScreenEvents>,
    ) -> Result<Self, Error> {
        let problem = |error| failed("This PC can't draw the screen", error);
        start_media().map_err(problem)?;
        let shape = Shape {
            width,
            height,
            scale,
        };
        let glass = Arc::new(Glass::new(shape).map_err(problem)?);
        unsafe { glass.connect(panel as isize) }.map_err(problem)?;

        let typed = session.clone();
        let hook = KeyboardHook::start(
            window as isize,
            alt_is_command,
            move |pressed| match pressed {
                Pressed::Key(key) => typed.key(key.usage, key.down, key.is_repeat, key.modifiers),
                Pressed::LostTrack => typed.release_all(),
            },
        )
        .ok_or_else(|| Error::Platform {
            why: "Windows doesn't let Tiptop take the keyboard".into(),
        })?;
        let own = Self {
            session: session.clone(),
            glass: glass.clone(),
            hook: Mutex::new(Some(hook)),
            is_over: Arc::default(),
        };
        let is_over = own.is_over.clone();
        std::thread::Builder::new()
            .name("tiptop-screen".into())
            .spawn(move || {
                let result = screen::play(
                    &glass,
                    || next(&session),
                    || session.restart_video(),
                    || session.show_only_h264(),
                    |(width, height)| {
                        session.shown();
                        let _ = events.sized(width, height);
                    },
                );
                if let Err(error) = result
                    && !is_over.load(Relaxed)
                {
                    let _ = events.failed(error.message());
                }
            })
            .map_err(|error| failed("This PC is too busy", error))?;
        Ok(own)
    }

    /// The panel has another size.
    pub fn resize(&self, width: u32, height: u32, scale: f32) {
        self.glass.resize(Shape {
            width,
            height,
            scale,
        });
    }

    /// The window lost the keyboard: nothing may stay pressed there.
    pub fn release_all(&self) {
        KeyboardHook::forget_held();
        self.session.release_all();
    }

    /// What is held for the other computer, for clicks. Windows doesn't know, because those keys never reach it.
    pub fn modifiers(&self) -> u8 {
        KeyboardHook::modifiers()
    }

    /// Since the last key that went to the other computer.
    pub fn quiet_seconds(&self) -> f64 {
        KeyboardHook::quiet().as_secs_f64()
    }

    /// Pictures shown since the last call.
    pub fn count(&self) -> u32 {
        self.glass.count()
    }

    /// Gives this PC its keyboard back and ends the session.
    pub fn close(&self) {
        self.is_over.store(true, Relaxed);
        self.hook
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .take();
        self.session.leave();
    }
}

fn next(session: &Session) -> Option<Coming> {
    let picture = session.next_picture()?;
    let mut data = Vec::new();
    let format = picture.format.map(|format| {
        data = format.parameter_sets;
        (format.codec, format.width, format.height)
    });
    data.extend(session.read_picture()?);
    Some(Coming { format, data })
}

#[cfg(test)]
mod tests {
    #[test]
    fn the_apps_pictures_can_be_read() {
        let folder = concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../apps/mac/Resources/Devices/"
        );
        let file = format!("{folder}laptop-slim-sand-08.webp");
        let picture = super::read_webp(file, vec![], None, vec![]).unwrap();
        assert_eq!((picture.width, picture.height), (900, 720));
        assert_eq!(picture.pixels.len(), 900 * 720 * 4);
        let (corner, middle) = (
            &picture.pixels[..4],
            &picture.pixels[(360 * 900 + 450) * 4..][..4],
        );
        assert_eq!(corner, [0; 4], "nothing around the laptop");
        assert_eq!(middle[3], 255);
        assert!(super::read_webp("nothing".into(), vec![], None, vec![]).is_none());
    }
}
