//! What a Windows app needs and C# does badly. `bindings.rs` next door has what every platform needs.
//!
//! ```csharp
//! var folder = EngineTools.OwnFolder(plain);             // first of all, and only once
//! var pc = new WindowsPc("Office PC", folder);          // keys and sealed files
//! pc.Browse(finder);                                    // computers on this network
//! pc.SetWindow(hwnd); await pc.Prepare();               // Windows Hello, once, to make the key
//! var session = await pc.Open(key, address, port, attempt, prompts, events);   // asks every time
//! var first = await pc.Pair(id, address, port, attempt, prompts, events);      // a new one
//! var screen = new RemoteScreen(session, panel, hwnd, …);                      // pictures out, keys in
//! ```
#![allow(unsafe_code)]

mod capture;
mod decode;
#[cfg(feature = "demo")]
mod demo;
mod discovery;
mod displays;
mod encode;
pub(crate) mod files;
mod gpu;
mod host;
mod input;
mod keyboard;
mod keys;
mod moving;
mod scancodes;
mod screen;
mod steps;
mod updating;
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
use windows::core::PCWSTR;

pub use discovery::Nearby;
pub use host::{Host, HostEvents, HostState, PairingRequest};

use crate::{
    Error, H264, HEVC, PlatformError, SessionEvents, SignReason, SigningKey, SmallPicture,
    ViewerPrompts,
    bindings::{Session, Tiptop, blocking},
    drawing::{BarPicture, ScreenPicture},
    peers::Storage,
    wallpaper::{
        PREVIEW_SIDE, Pixels,
        lit::{Bar, ScreenPlace, light, lit_or_dark},
    },
};
use discovery::Browser;
use keyboard::{KeyboardHook, OwnKey, Pressed};
use keys::{CHIP, DeviceKey, SealedFiles, ViewerKey};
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

/// Like `open_screen_picture`, for a wallpaper that belongs to the app.
#[uniffi::export]
pub fn open_own_picture(path: String) -> Option<Arc<ScreenPicture>> {
    let webp = WebP::read(&path)?;
    let rgb = webp
        .pixels()
        .flat_map(|[red, green, blue, _]| [red, green, blue]);
    let pixels = Pixels::new(webp.width, webp.height, rgb.collect())?;
    Some(Arc::new(ScreenPicture(pixels)))
}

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

/// A small still of what is on the screen.
#[derive(uniffi::Record)]
pub struct StillPicture {
    /// Whose picture it is. It can be another one than a moment ago. `None`: the other computer knows only its main one.
    pub display: Option<u32>,
    pub picture: SmallPicture,
}

/// Keeps this PC from sleeping until it is let go. The screen still turns off.
#[derive(uniffi::Object)]
pub struct KeepAwake(#[allow(dead_code)] Option<host::Awake>);

#[uniffi::export]
impl KeepAwake {
    #[allow(clippy::new_without_default)]
    #[uniffi::constructor]
    pub fn new() -> Self {
        Self(host::Awake::new(false, "your devices can open this PC"))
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

/// Is there while the keys are being deleted, so that the next start finishes it.
const FORGETTING: &str = "forgetting";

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

    fn existing_public_key(&self) -> Result<Option<Vec<u8>>, PlatformError> {
        self.key.existing_public_key()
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

async fn unless_given_up(
    attempt: &Attempt,
    session: impl Future<Output = Result<Session, Error>>,
) -> Result<Arc<Session>, Error> {
    let mut given_up = attempt.0.subscribe();
    tokio::select! {
        session = session => session.map(Arc::new),
        _ = given_up.wait_for(|given_up| *given_up) => Err(Error::Cancelled),
    }
}

/// This PC, with its keys. Make one and keep it.
#[derive(uniffi::Object)]
pub struct WindowsPc {
    tiptop: Arc<Tiptop>,
    /// `None` in the demo.
    key: Option<Arc<ViewerKey>>,
    device_key: Option<Arc<DeviceKey>>,
    storage: Option<Arc<dyn Storage>>,
    told: Told,
    browser: Mutex<Option<Browser>>,
    #[cfg(feature = "demo")]
    demo: Option<demo::Demo>,
}

impl WindowsPc {
    /// `keys`: what the names of its keys begin with.
    fn with(
        chip: PCWSTR,
        keys: &str,
        name: String,
        storage: Arc<dyn Storage>,
    ) -> Result<Self, Error> {
        let key = Arc::new(ViewerKey::new(
            chip,
            &format!("{keys} viewer"),
            storage.clone(),
        )?);
        let device_name = format!("{keys} device");
        // The app was closed in the middle of `forget_keys`. Neither of the old ones may be used again.
        let is_forgetting = storage.load(FORGETTING.into())?.is_some();
        if is_forgetting {
            key.forget()?;
            DeviceKey::open_in(chip, &device_name)?.forget()?;
        }
        let device_key = Arc::new(DeviceKey::open_in(chip, &device_name)?);
        let told = Told::default();
        let asking = Arc::new(AskingKey {
            key: key.clone(),
            told: told.clone(),
        });
        let tiptop = Tiptop::new(name, asking, device_key.clone(), storage.clone())?;
        if is_forgetting {
            tiptop.forget_pairings()?;
            storage.remove(FORGETTING.into())?;
        }
        if !can_show_hevc() {
            tiptop.set_codecs(vec![H264.into()]);
        }
        Ok(Self {
            tiptop: Arc::new(tiptop),
            key: Some(key),
            device_key: Some(device_key),
            storage: Some(storage),
            told,
            browser: Mutex::default(),
            #[cfg(feature = "demo")]
            demo: None,
        })
    }
}

#[uniffi::export]
impl WindowsPc {
    /// `folder`: what `own_folder` said, for the sealed files. Fails on a PC without a security chip.
    #[uniffi::constructor]
    pub fn new(name: String, folder: String) -> Result<Self, Error> {
        let folder = Path::new(&folder);
        let storage = match moving::package()? {
            None => SealedFiles::open(folder, moving::PLAIN_FILES)?,
            // `own_folder` made them. If they are gone, new ones could hide that a device was removed.
            Some(_) => SealedFiles::open_existing(CHIP, folder, moving::PACKAGE_FILES)?,
        };
        Self::with(CHIP, "Tiptop Remote", name, Arc::new(storage))
    }

    pub fn tiptop(&self) -> Arc<Tiptop> {
        self.tiptop.clone()
    }

    /// Only for `AccountState::needs_new_keys`: both keys are gone for good, and all that was paired by hand is taken off. Asks nobody,
    /// so call it only after the person agreed.
    /// Everything made from this one is of no use any more, so close it all and make a new `WindowsPc`, also when this fails: that one
    /// finishes it. Returns whether anything was paired by hand.
    pub fn forget_keys(&self) -> Result<bool, Error> {
        let (Some(key), Some(device_key), Some(storage)) =
            (&self.key, &self.device_key, &self.storage)
        else {
            return Ok(false);
        };
        storage.save(FORGETTING.into(), vec![1])?;
        let had_any = self.tiptop.forget_pairings()?;
        key.forget()?;
        device_key.forget()?;
        storage.remove(FORGETTING.into())?;
        Ok(had_any)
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

    /// Whether this PC has the key that opens other computers, so `prepare` has nothing to make. Asks nobody, and is quick.
    pub fn has_key(&self) -> bool {
        // The demo has its own.
        self.key.as_ref().is_none_or(|key| key.is_there())
    }

    /// Makes the key that opens other computers if there is none yet, which asks for Windows Hello.
    /// Call it before the first `open`, `pair` or sign-in.
    pub async fn prepare(&self) -> Result<(), Error> {
        let Some(key) = self.key.clone() else {
            return Ok(());
        };
        blocking(move || Ok(key.prepare()?)).await
    }

    /// Opens a computer, which asks for Windows Hello every time, and never pairs. `host`: the key of one in `Tiptop.hosts()`.
    /// Without an `address` it goes through the account's relay.
    pub async fn open(
        &self,
        host: Vec<u8>,
        address: Option<String>,
        port: u16,
        attempt: Arc<Attempt>,
        prompts: Arc<dyn ViewerPrompts>,
        events: Arc<dyn SessionEvents>,
    ) -> Result<Arc<Session>, Error> {
        let tiptop = &self.tiptop;
        unless_given_up(
            &attempt,
            tiptop.open_host(host, address, port, prompts, events),
        )
        .await
    }

    /// Pairs with a new computer on this network, and never opens one of `Tiptop.hosts()`. `id`: as `Nearby.id` said it.
    pub async fn pair(
        &self,
        id: String,
        address: String,
        port: u16,
        attempt: Arc<Attempt>,
        prompts: Arc<dyn ViewerPrompts>,
        events: Arc<dyn SessionEvents>,
    ) -> Result<Arc<Session>, Error> {
        let tiptop = &self.tiptop;
        unless_given_up(&attempt, tiptop.pair(id, address, port, prompts, events)).await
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
            device_key: None,
            storage: None,
            told,
            browser: Mutex::default(),
            demo: Some(demo),
        })
    }
}

/// The key for shortcuts as long as nobody chose one: the right Alt, or the right Ctrl if the keyboard that types into `window` now writes
/// characters with the right Alt.
#[uniffi::export]
pub fn shortcut_key_without_choice(window: i64) -> OwnKey {
    KeyboardHook::own_key_without_choice(window as isize)
}

/// Return quickly.
#[uniffi::export(foreign)]
pub trait ScreenEvents: Send + Sync {
    /// The first picture is on the panel, or the first of a new size or of another display. Then say where the pointer is.
    fn sized(&self, width: u32, height: u32) -> Result<(), PlatformError>;
    /// This PC can't show the pictures.
    fn failed(&self, why: String) -> Result<(), PlatformError>;
    /// Somebody pressed Ctrl+Alt+Shift+T. Nothing is held at the other computer any more. All typing on this PC waits for the answer.
    fn controls(&self) -> Result<(), PlatformError>;
    /// Somebody typed before the first click on the display that they see now. It went nowhere, see `Session::typing_waits`.
    fn typed_in_vain(&self) -> Result<(), PlatformError>;
    /// The key for shortcuts is held, and this one was pressed: one of 1 to 9, or D, S, G, F, M, C, L. While the list shows, it stays until
    /// `close_list`.
    fn shortcut(&self, key: u8) -> Result<(), PlatformError>;
    /// That key is held alone for half a second: the list shows. Or it was let go, and the list goes. Nothing is held at the other computer.
    fn shortcuts(&self, shows: bool) -> Result<(), PlatformError>;
}

/// On the other computer's screen from 0 to 1, as `Session.pointer` and `Session.button` take it, or in the panel in the app's own pixels.
#[derive(uniffi::Record)]
pub struct PicturePoint {
    pub x: f64,
    pub y: f64,
}

/// The other computer's screen on a `SwapChainPanel`, and this PC's keyboard going there. It lives as long as the session.
#[derive(uniffi::Object)]
pub struct RemoteScreen {
    session: Arc<Session>,
    glass: Arc<Glass>,
    hook: Mutex<Option<KeyboardHook>>,
    /// This PC's own screen stays on. Many PCs lock or sleep when it turns off, and that closes the session.
    awake: Mutex<Option<host::Awake>>,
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

        let (typed, asked) = (session.clone(), events.clone());
        let hook = KeyboardHook::start(
            window as isize,
            alt_is_command,
            move |pressed| match pressed {
                Pressed::Key(key) => {
                    // Shift, Ctrl, Alt and the Windows key alone type nothing.
                    let types = key.down && !key.is_repeat && !(0xE0..=0xE7).contains(&key.usage);
                    if types && typed.typing_waits() {
                        let _ = asked.typed_in_vain();
                    }
                    typed.key(key.usage, key.down, key.is_repeat, key.modifiers);
                }
                Pressed::LostTrack => typed.release_all(),
                Pressed::Controls => {
                    let _ = asked.controls();
                }
                Pressed::Shortcut(key) => {
                    let _ = asked.shortcut(key);
                }
                Pressed::List(shows) => {
                    let _ = asked.shortcuts(shows);
                }
            },
        )
        .ok_or_else(|| Error::Platform {
            why: "Windows doesn't let Tiptop take the keyboard".into(),
        })?;
        let own = Self {
            session: session.clone(),
            glass: glass.clone(),
            hook: Mutex::new(Some(hook)),
            awake: Mutex::new(host::Awake::new(true, "this PC shows another computer")),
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
                    |(width, height), display| {
                        session.shown();
                        if let Some(display) = display {
                            session.seen(display);
                        }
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

    /// 1 is as big as fits, 5 the most. What is under `x`, `y` stays there. Returns the zoom it has now: on a very large panel the most is a
    /// little less. This and the next three measure in the app's own pixels, from the panel's top left.
    pub fn zoom(&self, to: f64, x: f64, y: f64) -> f64 {
        self.glass.zoom(to, (x, y))
    }

    /// Moves a zoomed picture right and down. Returns how far it really went: 0 where its edge is there already.
    pub fn move_picture(&self, dx: f64, dy: f64) -> PicturePoint {
        let (x, y) = self.glass.move_by(dx, dy);
        PicturePoint { x, y }
    }

    /// The way back from `spot`: where that place of the other screen is in the panel, for a pointer drawn over the picture. It may be
    /// outside of the panel.
    pub fn point(&self, x: f64, y: f64) -> PicturePoint {
        let (x, y) = self.glass.point((x, y));
        PicturePoint { x, y }
    }

    /// The place on the other screen that is drawn here, from 0 to 1, for the pointer. Beside the picture it is the nearest one.
    pub fn spot(&self, x: f64, y: f64) -> PicturePoint {
        let (x, y) = self.glass.spot((x, y));
        PicturePoint { x, y }
    }

    /// A small still of the whole picture on the screen, for the choice between displays: nobody asks the other computer for that one. It
    /// takes a moment, so not on the window's thread. `None`: there is no picture yet, or the graphics card is too busy.
    pub fn still(&self) -> Option<StillPicture> {
        let (display, picture) = self.glass.still(PREVIEW_SIDE)?;
        Some(StillPicture { display, picture })
    }

    /// The window lost the keyboard: nothing may stay pressed there.
    pub fn release_all(&self) {
        KeyboardHook::forget_held();
        self.session.release_all();
    }

    /// Another display is asked for: nothing may stay pressed there. Whoever still holds the key for shortcuts can go on with it.
    pub fn let_go(&self) {
        let hook = self.hook.lock().unwrap_or_else(PoisonError::into_inner);
        if hook.is_some() {
            KeyboardHook::let_go();
        } else {
            self.session.release_all();
        }
    }

    /// Off while the app asks something over the screen, so that it can be answered with the keyboard. Keys are Windows' own then, and
    /// nothing stays pressed there. A key that is down while this changes does nothing on the other side of the change. On at first.
    pub fn take_keys(&self, on: bool) {
        let hook = self.hook.lock().unwrap_or_else(PoisonError::into_inner);
        // After `close` there may be another screen, and this one has no say about its keys.
        if hook.is_some() {
            KeyboardHook::take_keys(on);
        }
    }

    /// Alt as Command and the Windows key as Option, from now on.
    pub fn set_alt_is_command(&self, on: bool) {
        let hook = self.hook.lock().unwrap_or_else(PoisonError::into_inner);
        if hook.is_some() {
            KeyboardHook::set_alt_is_command(on);
        }
    }

    /// The key for shortcuts. Nothing: as the keyboard in use needs it, see `shortcut_key_without_choice`.
    pub fn choose_shortcut_key(&self, chosen: Option<OwnKey>) {
        let hook = self.hook.lock().unwrap_or_else(PoisonError::into_inner);
        if hook.is_some() {
            KeyboardHook::choose_own_key(chosen);
        }
    }

    /// Off while the app asks something. Unlike other keys this one also works while `take_keys` is off, such as over an open panel.
    pub fn take_shortcuts(&self, on: bool) {
        let hook = self.hook.lock().unwrap_or_else(PoisonError::into_inner);
        if hook.is_some() {
            KeyboardHook::take_own_key(on);
        }
    }

    /// The list was closed, or something in it was picked. It comes again once the key was let go and is held anew.
    pub fn close_list(&self) {
        let hook = self.hook.lock().unwrap_or_else(PoisonError::into_inner);
        if hook.is_some() {
            KeyboardHook::close_list();
        }
    }

    /// Right before a click or a turn of the wheel goes to the other computer. If the key for shortcuts or the Windows key is held, it is one
    /// with that key.
    pub fn before_click(&self) {
        let hook = self.hook.lock().unwrap_or_else(PoisonError::into_inner);
        if hook.is_some() {
            KeyboardHook::go_through();
        }
    }

    /// What is held for the other computer, for clicks. Windows doesn't know, because those keys never reach it.
    pub fn modifiers(&self) -> u8 {
        KeyboardHook::modifiers()
    }

    /// Whether the Windows key is held alone, as it is printed: the wheel zooms then, instead of turning there. If so, that press of the key
    /// is ours, and letting it go opens no Start menu there.
    pub fn take_zoom_key(&self) -> bool {
        KeyboardHook::take_zoom_key()
    }

    /// The wheel turned over the tips, which say to hold the Windows key for it. Whether it is held. If so, letting it go opens no Start menu
    /// here. Everything else about that key stays Windows' own there.
    pub fn turned_over_tips(&self) -> bool {
        let hook = self.hook.lock().unwrap_or_else(PoisonError::into_inner);
        hook.is_some() && KeyboardHook::turned()
    }

    /// Whether a Windows key is still down that isn't for the other computer.
    pub fn has_idle_windows_key(&self) -> bool {
        KeyboardHook::has_idle_windows_key()
    }

    /// Whether a key went over as another one, because Alt works as Command. For the weekly note: never which key.
    pub fn has_swapped_keys(&self) -> bool {
        KeyboardHook::has_swapped()
    }

    /// Since the last key that went to the other computer.
    pub fn quiet_seconds(&self) -> f64 {
        KeyboardHook::quiet().as_secs_f64()
    }

    /// Gives this PC its keyboard back and ends the session. Its screen may turn off again.
    pub fn close(&self) {
        self.is_over.store(true, Relaxed);
        self.awake
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .take();
        self.hook
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .take();
        self.session.leave();
    }
}

fn next(session: &Session) -> Option<Coming> {
    let picture = session.next_picture()?;
    let (display, mut data) = (picture.display, Vec::new());
    let format = picture.format.map(|format| {
        data = format.parameter_sets;
        (format.codec, format.width, format.height)
    });
    data.extend(session.read_picture()?);
    Some(Coming {
        format,
        display,
        data,
    })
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
        assert_eq!((picture.width, picture.height), (800, 640));
        assert_eq!(picture.pixels.len(), 800 * 640 * 4);
        let (corner, middle) = (
            &picture.pixels[..4],
            &picture.pixels[(320 * 800 + 400) * 4..][..4],
        );
        assert_eq!(corner, [0; 4], "nothing around the laptop");
        assert_eq!(middle[3], 255);
        assert!(super::read_webp("nothing".into(), vec![], None, vec![]).is_none());
    }
}
