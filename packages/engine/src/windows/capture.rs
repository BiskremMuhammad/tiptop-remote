//! Pictures of this PC's main screen, through Desktop Duplication: no border around the screen, no pointer in the picture (the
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

#[cfg(feature = "demo")]
use super::measure::{answer, brightest, code, health};
use super::{encode::Screenshot, gpu::Gpu};

/// Windows gives a program only one copy of a screen at a time.
#[cfg(all(test, feature = "demo"))]
pub static ONE_AT_A_TIME: Mutex<()> = Mutex::new(());

/// The main screen: the one whose top left corner is at 0, 0.
pub fn main_screen() -> Result<(IDXGIAdapter1, IDXGIOutput1)> {
    unsafe {
        let factory: IDXGIFactory1 = CreateDXGIFactory1()?;
        let mut first = None;
        for adapter in (0..).map_while(|i| factory.EnumAdapters1(i).ok()) {
            for output in (0..).map_while(|i| adapter.EnumOutputs(i).ok()) {
                let place = output.GetDesc()?;
                if !place.AttachedToDesktop.as_bool() {
                    continue;
                }
                let found = (adapter.clone(), output.cast()?);
                if (place.DesktopCoordinates.left, place.DesktopCoordinates.top) == (0, 0) {
                    return Ok(found);
                }
                first.get_or_insert(found);
            }
        }
        first.ok_or(DXGI_ERROR_NOT_FOUND.into())
    }
}

/// The first picture comes at once, also from a still screen. Copies that began while the screen was off may never bring one, so they
/// begin anew after this. It doubles each time up to the longest, because a slow PC may need longer.
const SILENT: Duration = Duration::from_secs(1);
const LONGEST_SILENT: Duration = Duration::from_secs(4);

/// Takes pictures until it is dropped.
pub struct Capture {
    over: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

impl Capture {
    /// `gpu` must be made for the adapter of `main_screen`.
    pub fn start(
        gpu: Arc<Gpu>,
        output: IDXGIOutput1,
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
        let ended = over.clone();
        let thread = thread::Builder::new()
            .name("tiptop-capture".into())
            .spawn(move || {
                let pool = Arc::new(Mutex::new(Vec::new()));
                #[cfg(feature = "demo")]
                let waits_on = super::measure::waits_on();
                #[cfg(not(feature = "demo"))]
                let waits_on = false;
                let mut silent = if waits_on { Duration::MAX } else { SILENT };
                while !ended.load(Relaxed) {
                    // Windows takes the screen away for its own questions, on the lock screen, and when its size changes.
                    note!("capture: asks for copies");
                    let copies = screen.duplicate(&gpu);
                    note!(
                        "capture: copies: {}, device {:?}, card {}",
                        answer(&copies),
                        gpu.device.as_raw(),
                        health(&gpu)
                    );
                    if let Ok(copies) = copies {
                        note!("capture: they are {}", shape(&copies));
                        #[cfg(feature = "demo")]
                        if super::measure::nudges(super::measure::Nudge::Later) {
                            super::input::wake_screen();
                            note!("capture: nudged");
                        }
                        let seen = watch(&gpu, &copies, &pool, &ended, silent, &submit);
                        note!(
                            "capture: they ended: {}, card {}",
                            answer(&seen),
                            health(&gpu)
                        );
                        note!(
                            "capture: {} hold the copies before they go",
                            super::measure::holders(&copies)
                        );
                        drop((seen, copies));
                        if !waits_on {
                            silent = (silent * 2).min(LONGEST_SILENT);
                        }
                    }
                    // One that was off may come back as another one. On another graphics card `gpu` can't copy it.
                    let now = main_screen();
                    #[cfg(feature = "demo")]
                    match &now {
                        Ok((adapter, output)) => note!(
                            "capture: main screen now {} on {}, same card: {:?}",
                            output.cast().map_or_else(
                                |error| code(&error),
                                |output| super::measure::screen(&output)
                            ),
                            super::measure::card(adapter),
                            is_same_card(&gpu, adapter)
                        ),
                        Err(error) => note!("capture: no main screen: {}", code(error)),
                    }
                    if !waits_on
                        && let Ok((adapter, output)) = now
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

#[cfg(feature = "demo")]
fn shape(copies: &IDXGIOutputDuplication) -> String {
    let it = unsafe { copies.GetDesc() };
    let (mode, rate) = (it.ModeDesc, it.ModeDesc.RefreshRate);
    format!(
        "{}x{} format {} at {}/{} rotation {}",
        mode.Width, mode.Height, mode.Format.0, rate.Numerator, rate.Denominator, it.Rotation.0
    )
}

fn watch(
    gpu: &Gpu,
    copies: &IDXGIOutputDuplication,
    pool: &Arc<Mutex<Vec<ID3D11Texture2D>>>,
    ended: &AtomicBool,
    silent: Duration,
    submit: &impl Fn(Screenshot),
) -> Result<()> {
    let (mut started, start) = (false, Instant::now());
    #[cfg(feature = "demo")]
    let (mut seen, mut idle) = (0, 0);
    while !ended.load(Relaxed) {
        let (mut info, mut picture) = (DXGI_OUTDUPL_FRAME_INFO::default(), None);
        match unsafe { copies.AcquireNextFrame(100, &mut info, &mut picture) } {
            Ok(()) => {}
            Err(error)
                if error.code() == DXGI_ERROR_WAIT_TIMEOUT
                    && (started || start.elapsed() < silent) =>
            {
                #[cfg(feature = "demo")]
                {
                    idle += 1;
                }
                continue;
            }
            // Then it begins anew.
            Err(error) => {
                note!(
                    "capture: {seen} pictures and {idle} times nothing, then {}",
                    code(&error)
                );
                return Err(error);
            }
        }
        #[cfg(feature = "demo")]
        {
            seen += 1;
            if seen <= 8 {
                note!(
                    "capture: picture {seen} after {:.3} s, presented {}, {} changes, there {}, started {started}",
                    start.elapsed().as_secs_f64(),
                    info.LastPresentTime,
                    info.AccumulatedFrames,
                    picture.is_some()
                );
            }
        }
        // Only the pointer moved: nothing to show.
        if (info.LastPresentTime != 0 || !started)
            && let Some(picture) = picture
        {
            submit(copy(gpu, &picture.cast()?, pool)?);
            #[cfg(feature = "demo")]
            if seen <= 8 {
                note!("capture: picture {seen} submitted");
            }
            // After it was handed on, so that it isn't later than usual.
            #[cfg(feature = "demo")]
            if seen <= 4 {
                let picture: ID3D11Texture2D = picture.cast()?;
                let mut it = D3D11_TEXTURE2D_DESC::default();
                unsafe { picture.GetDesc(&mut it) };
                let light = brightest(gpu, &picture);
                note!(
                    "capture: picture {seen} was {}x{} format {}, brightest {}",
                    it.Width,
                    it.Height,
                    it.Format.0,
                    light.map_or_else(|error| code(&error), |light| light.to_string())
                );
            }
            started = true;
        }
        let released = unsafe { copies.ReleaseFrame() };
        #[cfg(feature = "demo")]
        if let Err(error) = &released {
            note!("capture: ReleaseFrame: {}", code(error));
        }
        released?;
    }
    note!("capture: told to end, {seen} pictures and {idle} times nothing");
    Ok(())
}

pub fn copy(
    gpu: &Gpu,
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
        texture,
        size,
        pool: pool.clone(),
    })
}
