//! Pictures of one of this PC's screens, through Desktop Duplication: no border around the screen, no pointer in the picture (the
//! viewer's own moves without delay), and only when something changed.

use std::{
    sync::{
        Arc, Mutex, PoisonError,
        atomic::{AtomicBool, Ordering::Relaxed},
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

use windows::{
    Win32::Graphics::{Direct3D11::*, Dxgi::*},
    core::{Interface, Result},
};

use super::{
    displays::text,
    encode::{Screenshot, next_number},
    gpu::{Gpu, Turn},
    steps::{answer, step},
};

/// The main screen: the one whose top left corner is at 0, 0. Without one like that, the first.
pub fn main_screen() -> Result<(IDXGIAdapter1, IDXGIOutput1)> {
    let is_main = |place: &DXGI_OUTPUT_DESC| {
        (place.DesktopCoordinates.left, place.DesktopCoordinates.top) == (0, 0)
    };
    find(is_main)?
        .or(find(|_| true)?)
        .ok_or(DXGI_ERROR_NOT_FOUND.into())
}

/// Such as `\\.\DISPLAY1`.
pub fn screen_named(name: &str) -> Result<(IDXGIAdapter1, IDXGIOutput1)> {
    find(|place| text(&place.DeviceName) == name)?.ok_or(DXGI_ERROR_NOT_FOUND.into())
}

fn find(
    is_it: impl Fn(&DXGI_OUTPUT_DESC) -> bool,
) -> Result<Option<(IDXGIAdapter1, IDXGIOutput1)>> {
    unsafe {
        let factory: IDXGIFactory1 = CreateDXGIFactory1()?;
        for adapter in (0..).map_while(|i| factory.EnumAdapters1(i).ok()) {
            for output in (0..).map_while(|i| adapter.EnumOutputs(i).ok()) {
                let place = output.GetDesc()?;
                if place.AttachedToDesktop.as_bool() && is_it(&place) {
                    return Ok(Some((adapter, output.cast()?)));
                }
            }
        }
        Ok(None)
    }
}

/// The first picture comes at once, also from a still screen. Copies that began while the screen was off may never bring one, so they
/// begin anew after this. It doubles each time up to the longest, because a slow PC may need longer.
const SILENT: Duration = Duration::from_secs(1);
const LONGEST_SILENT: Duration = Duration::from_secs(4);

/// The first copy is often black, with no time of its own, and the real one comes a moment later. This is how long that one gets: on a
/// still screen the first copy may be all there is.
const EMPTY: Duration = Duration::from_millis(300);

/// How often it looks for a new picture. Waiting inside `AcquireNextFrame` keeps the Direct3D device locked until something changes on
/// the screen, and the encoders need that device meanwhile.
const LOOKS: Duration = Duration::from_millis(2);

/// Takes pictures until it is dropped.
pub struct Capture {
    over: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

impl Capture {
    /// `gpu` must be made for the adapter of `output`, and `name` is its name.
    pub fn start(
        gpu: Arc<Gpu>,
        output: IDXGIOutput1,
        name: &str,
        submit: impl Fn(Screenshot) + Send + 'static,
    ) -> std::io::Result<Self> {
        struct Screen(IDXGIOutput1);
        unsafe impl Send for Screen {}
        impl Screen {
            fn duplicate(&self, gpu: &Gpu) -> Result<IDXGIOutputDuplication> {
                unsafe { self.0.DuplicateOutput(&gpu.device) }
            }
        }
        let (over, mut screen) = (Arc::new(AtomicBool::new(false)), Screen(output));
        let (ended, name) = (over.clone(), name.to_owned());
        let thread = thread::Builder::new()
            .name("tiptop-capture".into())
            .spawn(move || {
                let pool = Arc::new(Mutex::new(Vec::new()));
                let mut silent = SILENT;
                let mut said = String::new();
                // Only what is new: it tries ten times a second.
                let mut say = |what: String| {
                    if what != said {
                        step(&what);
                        said = what;
                    }
                };
                while !ended.load(Relaxed) {
                    // Windows takes the screen away for its own questions, on the lock screen, and when its size changes.
                    let copies = screen.duplicate(&gpu);
                    say(format!("copies of the screen: {}", answer(&copies)));
                    if let Ok(copies) = copies {
                        let end = watch(&gpu, &copies, &pool, &ended, silent, &submit);
                        say(format!("the copies ended: {}", answer(&end)));
                        silent = (silent * 2).min(LONGEST_SILENT);
                    }
                    // One that was off may come back as another one. On another graphics card `gpu` can't copy it.
                    if let Ok((adapter, output)) = screen_named(&name)
                        && is_same_card(&gpu, &adapter).unwrap_or(false)
                    {
                        screen = Screen(output);
                    }
                    thread::sleep(Duration::from_millis(100));
                }
            })?;
        Ok(Self {
            over,
            thread: Some(thread),
        })
    }
}

impl Drop for Capture {
    fn drop(&mut self) {
        self.over.store(true, Relaxed);
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

fn is_same_card(gpu: &Gpu, adapter: &IDXGIAdapter1) -> Result<bool> {
    unsafe {
        let own = gpu.device.cast::<IDXGIDevice>()?.GetAdapter()?.GetDesc()?;
        Ok(own.AdapterLuid == adapter.GetDesc1()?.AdapterLuid)
    }
}

fn watch(
    gpu: &Arc<Gpu>,
    copies: &IDXGIOutputDuplication,
    pool: &Arc<Mutex<Vec<ID3D11Texture2D>>>,
    ended: &AtomicBool,
    silent: Duration,
    submit: &impl Fn(Screenshot),
) -> Result<()> {
    // When somebody turns the screen, Windows ends the copies, and they begin anew.
    let turn = Turn::of(unsafe { copies.GetDesc() }.Rotation);
    let (mut started, mut empty, start) = (false, None, Instant::now());
    while !ended.load(Relaxed) {
        if start.elapsed() >= EMPTY
            && let Some(picture) = empty.take()
        {
            step("only an empty picture came");
            submit(picture);
            started = true;
        }
        let (mut info, mut picture) = (DXGI_OUTDUPL_FRAME_INFO::default(), None);
        match unsafe { copies.AcquireNextFrame(0, &mut info, &mut picture) } {
            Ok(()) => {}
            Err(error)
                if error.code() == DXGI_ERROR_WAIT_TIMEOUT
                    && (started || start.elapsed() < silent) =>
            {
                thread::sleep(LOOKS);
                continue;
            }
            // Then it begins anew.
            Err(error) => return Err(error),
        }
        if let Some(picture) = picture {
            if info.LastPresentTime != 0 {
                submit(copy(gpu, &picture.cast()?, pool)?.turned(turn));
                if !started {
                    step("the first real picture came");
                }
                (started, empty) = (true, None);
            } else if !started && empty.is_none() {
                empty = Some(copy(gpu, &picture.cast()?, pool)?.turned(turn));
            }
            // Otherwise only the pointer moved: nothing to show.
        }
        unsafe { copies.ReleaseFrame()? };
    }
    Ok(())
}

pub fn copy(
    gpu: &Arc<Gpu>,
    screen: &ID3D11Texture2D,
    pool: &Arc<Mutex<Vec<ID3D11Texture2D>>>,
) -> Result<Screenshot> {
    let same = |texture: &ID3D11Texture2D, wanted: &D3D11_TEXTURE2D_DESC| {
        let mut own = D3D11_TEXTURE2D_DESC::default();
        unsafe { texture.GetDesc(&mut own) };
        (own.Width, own.Height, own.Format) == (wanted.Width, wanted.Height, wanted.Format)
    };
    let mut wanted = D3D11_TEXTURE2D_DESC::default();
    unsafe { screen.GetDesc(&mut wanted) };
    let size = (wanted.Width, wanted.Height);
    let free = pool.lock().unwrap_or_else(PoisonError::into_inner).pop();
    let texture = match free.filter(|texture| same(texture, &wanted)) {
        Some(texture) => texture,
        None => gpu.texture(size, wanted.Format, D3D11_BIND_SHADER_RESOURCE)?,
    };
    unsafe { gpu.context.CopyResource(&texture, screen) };
    Ok(Screenshot {
        gpu: gpu.clone(),
        texture,
        size,
        turn: Turn::None,
        pool: pool.clone(),
        number: next_number(),
    })
}
