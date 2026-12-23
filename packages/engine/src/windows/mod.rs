//! What a Windows app needs and C# does badly. `bindings.rs` next door has what every platform needs.
//!
//! ```csharp
//! var pc = new WindowsPc("Office PC", folder);          // keys and sealed files
//! pc.Browse(finder);                                    // computers on this network
//! pc.SetWindow(hwnd); await pc.Prepare();               // Windows Hello, once, to make the key
//! var session = await pc.Tiptop().Open(address, port, key, prompts, events);   // asks every time
//! var screen = new RemoteScreen(session, panel, hwnd, …);                      // pictures out, keys in
//! ```
#![allow(unsafe_code)]

mod capture;
mod decode;
#[cfg(feature = "demo")]
mod demo;
mod discovery;
mod encode;
mod gpu;
mod host;
mod input;
mod keyboard;
mod keys;
mod scancodes;
mod screen;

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

pub use discovery::Nearby;
pub use host::{Host, HostEvents, HostState, PairingRequest};

use crate::{
    Error, PlatformError,
    bindings::{Session, Tiptop, blocking},
    peers::Storage,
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

/// Whether this PC can show HEVC. If not, ask for H.264.
#[uniffi::export]
pub fn can_show_hevc() -> bool {
    start_media().is_ok() && decode::can_show("hevc")
}

/// Whether it runs on mains power.
#[uniffi::export]
pub fn is_plugged_in() -> bool {
    let mut status = SYSTEM_POWER_STATUS::default();
    unsafe { GetSystemPowerStatus(&mut status) }.is_ok() && status.ACLineStatus == 1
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

/// Computers on this network. Returns quickly.
#[uniffi::export(foreign)]
pub trait NearbyEvents: Send + Sync {
    fn found(&self, computers: Vec<Nearby>) -> Result<(), PlatformError>;
}

/// This PC, with its keys. Make one and keep it.
#[derive(uniffi::Object)]
pub struct WindowsPc {
    tiptop: Arc<Tiptop>,
    /// `None` in the demo.
    key: Option<Arc<ViewerKey>>,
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
        Ok(Self {
            tiptop: Arc::new(Tiptop::new(name, key.clone(), device_key, storage)?),
            key: Some(key),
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

    /// Makes the key that opens other computers if there is none yet, which asks for Windows Hello.
    /// Call it before the first `open`, pairing or sign-in.
    pub async fn prepare(&self) -> Result<(), Error> {
        let Some(key) = self.key.clone() else {
            return Ok(());
        };
        blocking(move || Ok(key.prepare()?)).await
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
        let (tiptop, demo) = demo::Demo::start(uses_pin)?;
        Ok(Self {
            tiptop,
            key: None,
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
        );
        let own = Self {
            session: session.clone(),
            glass: glass.clone(),
            hook: Mutex::new(hook),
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
                    |(width, height)| {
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
