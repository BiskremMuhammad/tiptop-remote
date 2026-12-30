//! Three computers that don't exist, for looking at every screen of the app on one PC, and for its tests.

use std::{
    collections::{HashMap, hash_map::Entry},
    path::PathBuf,
    sync::{Arc, Mutex, MutexGuard, OnceLock, PoisonError, Weak},
    time::Duration,
};

use p256::ecdsa::{Signature, SigningKey as Secret, signature::Signer};
use tokio::net::TcpListener;
use windows::Win32::{
    Graphics::{Direct3D11::*, Dxgi::Common::*},
    UI::WindowsAndMessaging::GetForegroundWindow,
};

use super::{
    AskingKey, Told, capture::copy, discovery::Nearby, encode::ScreenEncoder, gpu::Gpu, start_media,
};
use crate::{
    Error, FileTransfers, HostAuthenticator, HostPrompts, HostSession, HostSystem, OPEN_TIMEOUT,
    Opened, PairingAnswer, PeerStore, PinStore, PlatformError, Previews, Screens, Seen, SignReason,
    SigningKey, VideoSender,
    bindings::{Tiptop, runtime},
    message::{Button, Key, Pointer, Scroll, modifier},
    peers::Storage,
    session::HostInput,
    wallpaper::Pixels,
};

pub struct Demo(Vec<Nearby>);

/// Whom the pretend computers trust, and this PC's key there.
static TRUSTED: OnceLock<(Arc<PeerStore>, Vec<u8>)> = OnceLock::new();

impl Demo {
    pub fn nearby(&self) -> Vec<Nearby> {
        self.0.clone()
    }

    pub fn start(uses_pin: bool, told: Told) -> Result<(Arc<Tiptop>, Self), Error> {
        let (me, mine) = (SoftKey::new(!uses_pin)?, SoftKey::new(true)?);
        let storage = Arc::new(Memory::default());
        let pin = Arc::new(PinStore::open(storage.clone())?);
        let mine_too = mine.clone();
        let change = runtime()?.block_on(async move { pin.change(&*mine_too).await })?;
        change.finish("246810")?;
        let same_pin = Arc::new(Memory::default());
        if let Some(record) = storage.load("pin".into())? {
            same_pin.save("pin".into(), record)?;
        }
        let trusted = Arc::new(PeerStore::devices(Arc::new(Memory::default()))?);
        trusted.trust(
            &me.public_key()?,
            "This PC".into(),
            Some(mine.public_key()?),
            None,
        )?;
        let _ = TRUSTED.set((trusted.clone(), me.public_key()?));
        let known = PeerStore::hosts(storage.clone())?;

        let runtime = runtime()?;
        let mut nearby = Vec::new();
        for (name, look, system, is_paired) in [
            ("MacBook Air", "laptop-slim", HostSystem::Mac, true),
            ("Studio Mac", "desktop-studio", HostSystem::Mac, true),
            ("Tower PC", "tower-classic", HostSystem::Windows, false),
        ] {
            let key = SoftKey::new(true)?;
            let public = key.public_key()?;
            if is_paired {
                known.trust(&public, name.into(), None, Some(look.into()))?;
                known.note_system(&public, Some(system));
            }
            let authenticator = Arc::new(HostAuthenticator {
                viewer_key: key.clone(),
                key,
                name: name.into(),
                look: Some(look.into()),
                system: Some(system),
                devices: trusted.clone(),
                pin: Arc::new(PinStore::open(same_pin.clone())?),
                prompts: Arc::new(AlwaysYes),
                visits: None,
                timeout: OPEN_TIMEOUT,
            });
            let listener = runtime
                .block_on(TcpListener::bind(("127.0.0.1", 0)))
                .map_err(|error| super::failed("The demo can't listen", error))?;
            nearby.push(Nearby {
                id: crate::peers::id(&public),
                name: name.into(),
                look: Some(look.into()),
                address: "127.0.0.1".into(),
                port: listener.local_addr().map_or(0, |address| address.port()),
            });
            runtime.spawn(async move {
                while let Ok((stream, _)) = listener.accept().await {
                    let authenticator = authenticator.clone();
                    tokio::spawn(async move {
                        if let Ok(opened) = authenticator.authenticate(stream).await {
                            let _ = show_bands(opened).await;
                        }
                    });
                }
            });
        }
        let me = Arc::new(AskingKey { key: me, told });
        let tiptop = Tiptop::new("This PC".into(), me, mine, storage)?;
        Ok((Arc::new(tiptop), Self(nearby)))
    }
}

/// Slow warm bands, enough to see that the picture is alive.
async fn show_bands(opened: Opened) -> windows::core::Result<()> {
    start_media()?;
    let mut session = HostSession::new(opened);
    let _ = std::fs::create_dir_all(there());
    let files = FileTransfers::start(session.sender(), true, there(), |_| {});
    session.files = files.ok().map(Arc::new);
    if let (Some(files), Ok(mut open)) = (&session.files, FILES.lock()) {
        *open = Arc::downgrade(files);
    }
    let gpu = Arc::new(Gpu::new(None)?);
    let (mut now, _) = desk().clone();
    let screens = Screens::begin(&session.sender(), seen(&now), "1");
    session.screens = Some(screens.clone());
    session.previews = Some(Previews::new(small));
    let encoder = ScreenEncoder::new(gpu.clone(), "h264");
    let Ok(video) = VideoSender::start(encoder, session.sender()) else {
        return Ok(());
    };
    let video = Arc::new(video);
    let weak = Arc::downgrade(&video);
    let painter = std::thread::spawn(move || -> windows::core::Result<()> {
        // Each display has its own size.
        let mut painted = HashMap::new();
        let mut time = 0.0f32;
        while let Some(video) = weak.upgrade() {
            let (on, asleep) = desk().clone();
            if on != now {
                screens.see(seen(&on));
                now = on;
            }
            let Some(wanted) = screens.wanted(Duration::ZERO) else {
                break;
            };
            for wanted in &wanted {
                let number: u32 = wanted.handle.parse().unwrap_or(1);
                if asleep.contains(&number) {
                    continue;
                }
                let (_, _, width, height) = place(number);
                let (screen, pool) = match painted.entry(number) {
                    Entry::Occupied(there) => there.into_mut(),
                    Entry::Vacant(free) => free.insert((
                        gpu.texture(
                            (width, height),
                            DXGI_FORMAT_B8G8R8A8_UNORM,
                            D3D11_BIND_SHADER_RESOURCE,
                        )?,
                        Arc::default(),
                    )),
                };
                let pixels: Vec<u32> = (0..height)
                    .flat_map(|y| {
                        let wave = 0.5 + 0.5 * (y as f32 / 160.0 + time).sin();
                        let part = |base: f32, more: f32| (base + more * wave) as u32;
                        let (red, green, blue) =
                            (part(40.0, 130.0), part(24.0, 70.0), part(18.0, 40.0));
                        // Warm, blue and green, so that one sees which one it is.
                        let colour = match number {
                            1 => red << 16 | green << 8 | blue,
                            2 => blue << 16 | green << 8 | red,
                            _ => blue << 16 | red << 8 | green,
                        };
                        std::iter::repeat_n(colour | 0xFF00_0000, width as usize)
                    })
                    .collect();
                unsafe {
                    gpu.context.UpdateSubresource(
                        &*screen,
                        0,
                        None,
                        pixels.as_ptr().cast(),
                        width * 4,
                        0,
                    )
                };
                screens.submit(&video, wanted, copy(&gpu, screen, pool)?);
            }
            time += 0.04;
            std::thread::sleep(Duration::from_millis(33));
        }
        Ok(())
    });
    session.run(&video, &mut Listening).await;
    drop(video);
    let _ = tokio::task::spawn_blocking(move || painter.join()).await;
    Ok(())
}

/// Which displays the pretend computers have, the main one first, and which of them never have a picture.
static DESK: Mutex<(Vec<u32>, Vec<u32>)> = Mutex::new((Vec::new(), Vec::new()));

fn desk() -> MutexGuard<'static, (Vec<u32>, Vec<u32>)> {
    DESK.lock().unwrap_or_else(PoisonError::into_inner)
}

/// From the left, from the top, how wide and how high.
fn place(number: u32) -> (i32, i32, u32, u32) {
    match number {
        1 => (0, 0, 1600, 1000),
        2 => (-1280, 200, 1280, 720),
        _ => (1600, -200, 720, 1280),
    }
}

fn seen(on: &[u32]) -> Vec<Seen> {
    let on = if on.is_empty() { &[1] } else { on };
    let one = |number: &u32| {
        let (x, y, width, height) = place(*number);
        Seen {
            key: Some(number.to_string()),
            handle: number.to_string(),
            x,
            y,
            width,
            height,
        }
    };
    on.iter().map(one).collect()
}

/// A window on each display, in its colour and somewhere else each time.
fn small(handle: &str) -> Option<Pixels> {
    let number: u32 = handle.parse().ok()?;
    if desk().1.contains(&number) {
        return None;
    }
    let (_, _, width, height) = place(number);
    let (width, height) = (
        width * 480 / width.max(height),
        height * 480 / width.max(height),
    );
    let (left, top) = (width / (number + 2), height / 6);
    let rgb = (0..height).flat_map(|y| {
        (0..width).flat_map(move |x| {
            let (x, y) = (x.wrapping_sub(left), y.wrapping_sub(top));
            let is_window = x < width / 2 && y < height / 2;
            let [red, green, blue] = match (is_window, y < height / 14) {
                (true, true) => [214, 200, 188],
                (true, false) => [250, 246, 240],
                (false, _) => [140, 78, 48],
            };
            match (is_window, number) {
                (true, _) | (_, 1) => [red, green, blue],
                (_, 2) => [blue, green, red],
                _ => [blue, red, green],
            }
        })
    });
    Pixels::new(width, height, rgb.collect())
}

/// The pretend computers have these displays from now on: 1 in the middle, 2 on its left, and 3 stands upright on its right. The first is
/// the main one. Those that are `asleep` have no picture.
#[uniffi::export]
pub fn demo_displays(on: Vec<u32>, asleep: Vec<u32>) {
    *desk() = (on, asleep);
}

static FILES: Mutex<Weak<FileTransfers>> = Mutex::new(Weak::new());

/// The Downloads folder of the pretend computers.
fn there() -> PathBuf {
    std::env::temp_dir().join("Tiptop demo, over there")
}

/// Copies these files on the open pretend computer. Returns its Downloads folder.
#[uniffi::export]
pub fn demo_copy(paths: Vec<String>) -> String {
    if let Some(files) = FILES.lock().ok().and_then(|files| files.upgrade()) {
        files.copied(paths.into_iter().map(PathBuf::from).collect());
    }
    there().to_string_lossy().into_owned()
}

/// What the pretend computers were told to do.
static HEARD: Mutex<Vec<String>> = Mutex::new(Vec::new());

fn heard() -> MutexGuard<'static, Vec<String>> {
    HEARD.lock().unwrap_or_else(PoisonError::into_inner)
}

struct Listening;

impl HostInput for Listening {
    fn pointer(&mut self, _: Pointer) {}
    fn button(&mut self, button: Button) {
        let (number, way, clicks) = (button.button, way(button.down), button.clicks);
        heard().push(format!(
            "button {number} {way} x{clicks} held {}",
            button.modifiers
        ));
    }
    fn scroll(&mut self, scroll: Scroll) {
        heard().push(format!(
            "scroll {} {} held {}",
            scroll.dx, scroll.dy, scroll.modifiers
        ));
    }
    fn key(&mut self, key: Key) {
        heard().push(format!(
            "key {:02X} {} held {}",
            key.usage,
            way(key.down),
            key.modifiers
        ));
    }
    fn text(&mut self, text: String) {
        heard().push(format!("text {text}"));
    }
    fn release_all(&mut self) {
        heard().push("release all".into());
    }
    fn clipboard(&mut self, _: String) {}
}

fn way(down: bool) -> &'static str {
    if down { "down" } else { "up" }
}

/// What the open pretend computer heard since the last call, except where the mouse went.
#[uniffi::export]
pub fn demo_heard() -> Vec<String> {
    std::mem::take(&mut heard())
}

/// The pretend computers no longer know this PC, as if someone removed it there.
#[uniffi::export]
pub fn demo_forget() -> Result<(), Error> {
    TRUSTED
        .get()
        .map_or(Ok(()), |(trusted, me)| trusted.remove(me))
}

/// Really presses keys on this PC, as if someone sat here: Alt+Tab, the Windows key, a Control-click at this place on the screen
/// and one notch of the wheel. Blocks for half a second.
/// Only while `window` is in front, or they would go to another app: false when it isn't any more, and then nothing stays pressed.
#[uniffi::export]
pub fn demo_press(window: i64, x: f64, y: f64) -> bool {
    let mut hands = super::input::Injector::new(|_| {});
    let key = |usage, down, modifiers| Key {
        usage,
        down,
        is_repeat: false,
        modifiers,
    };
    let click = |down| Button {
        x,
        y,
        button: 0,
        down,
        clicks: 1,
        modifiers: modifier::CONTROL,
        display: None,
    };
    let mut is_in_front = true;
    let mut act = |act: &dyn Fn(&mut super::input::Injector)| {
        is_in_front = is_in_front && unsafe { GetForegroundWindow() }.0 as i64 == window;
        if is_in_front {
            act(&mut hands);
            std::thread::sleep(Duration::from_millis(40));
        }
    };
    act(&|hands| hands.key(key(0xE2, true, modifier::OPTION)));
    act(&|hands| hands.key(key(0x2B, true, modifier::OPTION)));
    act(&|hands| hands.key(key(0x2B, false, modifier::OPTION)));
    act(&|hands| hands.key(key(0xE2, false, 0)));
    act(&|hands| hands.key(key(0xE3, true, modifier::COMMAND)));
    act(&|hands| hands.key(key(0xE3, false, 0)));
    act(&|hands| {
        hands.pointer(Pointer {
            x,
            y,
            display: None,
        })
    });
    act(&|hands| hands.key(key(0xE0, true, modifier::CONTROL)));
    act(&|hands| hands.button(click(true)));
    act(&|hands| hands.button(click(false)));
    act(&|hands| hands.key(key(0xE0, false, 0)));
    act(&|hands| {
        hands.scroll(Scroll {
            dx: 0.0,
            dy: -3.0,
            precise: false,
            modifiers: 0,
            display: None,
        })
    });
    // Stopped halfway, something may still be held.
    hands.release_all();
    is_in_front
}

struct AlwaysYes;

#[async_trait::async_trait]
impl HostPrompts for AlwaysYes {
    async fn approve(&self, _: String, _: String) -> Result<PairingAnswer, PlatformError> {
        Ok(PairingAnswer::Allow)
    }
}

pub struct SoftKey {
    key: Secret,
    says_yes: bool,
}

impl SoftKey {
    pub fn new(says_yes: bool) -> Result<Arc<Self>, Error> {
        loop {
            let mut bytes = [0; 32];
            getrandom::fill(&mut bytes)
                .map_err(|error| super::failed("No random numbers", error))?;
            if let Ok(key) = Secret::from_slice(&bytes) {
                return Ok(Arc::new(Self { key, says_yes }));
            }
        }
    }
}

#[async_trait::async_trait]
impl SigningKey for SoftKey {
    fn public_key(&self) -> Result<Vec<u8>, PlatformError> {
        Ok(self
            .key
            .verifying_key()
            .to_sec1_point(false)
            .as_bytes()
            .to_vec())
    }

    fn existing_public_key(&self) -> Result<Option<Vec<u8>>, PlatformError> {
        self.public_key().map(Some)
    }

    async fn sign(&self, message: Vec<u8>, reason: SignReason) -> Result<Vec<u8>, PlatformError> {
        // Long enough to see the Windows Hello step. The first PIN is set before there is anything to see.
        if !matches!(reason, SignReason::Unattended | SignReason::SetPin) {
            tokio::time::sleep(Duration::from_secs(2)).await;
        }
        if !self.says_yes {
            return Err(PlatformError::Cancelled);
        }
        let signature: Signature = self.key.sign(&message);
        Ok(signature.to_bytes().to_vec())
    }
}

#[derive(Default)]
pub struct Memory(Mutex<Vec<(String, Vec<u8>)>>);

impl Storage for Memory {
    fn load(&self, name: String) -> Result<Option<Vec<u8>>, PlatformError> {
        let files = self
            .0
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        Ok(files
            .iter()
            .find(|file| file.0 == name)
            .map(|file| file.1.clone()))
    }

    fn save(&self, name: String, bytes: Vec<u8>) -> Result<(), PlatformError> {
        let mut files = self
            .0
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        files.retain(|file| file.0 != name);
        files.push((name, bytes));
        Ok(())
    }

    fn remove(&self, name: String) -> Result<(), PlatformError> {
        let files = self.0.lock();
        let mut files = files.unwrap_or_else(std::sync::PoisonError::into_inner);
        files.retain(|file| file.0 != name);
        Ok(())
    }
}
