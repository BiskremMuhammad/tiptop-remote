//! The other computer's screen, drawn into a `SwapChainPanel` of the app. Everything from the network to the glass happens on
//! one thread here, so C# never touches a picture.

use std::{
    ffi::c_void,
    sync::{
        Mutex, PoisonError,
        atomic::{AtomicU32, Ordering::Relaxed},
    },
    time::Duration,
};

use windows::{
    Win32::{
        Foundation::E_POINTER,
        Graphics::{
            Direct3D11::*,
            Dxgi::{Common::*, *},
        },
    },
    core::{GUID, HRESULT, IUnknown, IUnknown_Vtbl, Interface, Result},
};

use super::{decode::Decoder, gpu::Gpu};

/// `ISwapChainPanelNative` in WinUI 3's `microsoft.ui.xaml.media.dxinterop.h`. The older UWP one has another id.
const PANEL: GUID = GUID::from_u128(0x63aad0b8_7c24_40ff_85a8_640d944cc325);

#[repr(C)]
struct PanelMethods {
    base: IUnknown_Vtbl,
    set_swap_chain: unsafe extern "system" fn(*mut c_void, *mut c_void) -> HRESULT,
}

/// Where pictures end up: a panel's own buffers.
pub struct Glass {
    gpu: Gpu,
    chain: IDXGISwapChain1,
    /// What the app wants, and what the buffers have.
    wanted: Mutex<Shape>,
    pub shown: AtomicU32,
}

#[derive(Clone, Copy, PartialEq)]
pub struct Shape {
    /// In real pixels.
    pub width: u32,
    pub height: u32,
    /// Real pixels for each of the app's.
    pub scale: f32,
}

// Its parts may be used from any thread; `connect` alone must run on the app's.
unsafe impl Send for Glass {}
unsafe impl Sync for Glass {}

impl Glass {
    pub fn new(shape: Shape) -> Result<Self> {
        let gpu = Gpu::new(None)?;
        let chain = unsafe {
            let adapter = gpu.device.cast::<IDXGIDevice1>()?;
            // Never more than one picture waiting for the screen.
            adapter.SetMaximumFrameLatency(1)?;
            let factory: IDXGIFactory2 = adapter.GetAdapter()?.GetParent()?;
            factory.CreateSwapChainForComposition(
                &gpu.device,
                &DXGI_SWAP_CHAIN_DESC1 {
                    Width: shape.width.max(1),
                    Height: shape.height.max(1),
                    Format: DXGI_FORMAT_B8G8R8A8_UNORM,
                    SampleDesc: DXGI_SAMPLE_DESC {
                        Count: 1,
                        Quality: 0,
                    },
                    BufferUsage: DXGI_USAGE_RENDER_TARGET_OUTPUT,
                    BufferCount: 2,
                    Scaling: DXGI_SCALING_STRETCH,
                    SwapEffect: DXGI_SWAP_EFFECT_FLIP_DISCARD,
                    AlphaMode: DXGI_ALPHA_MODE_IGNORE,
                    ..Default::default()
                },
                None,
            )?
        };
        Ok(Self {
            gpu,
            chain,
            wanted: Mutex::new(shape),
            shown: AtomicU32::new(0),
        })
    }

    /// `panel`: the `SwapChainPanel`'s `IUnknown`. On the app's own thread.
    ///
    /// # Safety
    /// `panel` must point to a live COM object.
    pub unsafe fn connect(&self, panel: isize) -> Result<()> {
        unsafe {
            let panel = panel as *mut c_void;
            let panel = IUnknown::from_raw_borrowed(&panel).ok_or(E_POINTER)?;
            let mut native = std::ptr::null_mut();
            panel.query(&PANEL, &mut native).ok()?;
            let methods = *native.cast::<*const PanelMethods>();
            let result = ((*methods).set_swap_chain)(native, self.chain.as_raw());
            ((*methods).base.Release)(native);
            result.ok()
        }
    }

    pub fn resize(&self, shape: Shape) {
        *self.wanted.lock().unwrap_or_else(PoisonError::into_inner) = shape;
    }

    fn wanted(&self) -> Shape {
        *self.wanted.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// What comes next, or why nothing does.
pub enum Next {
    Picture {
        /// Set when the decoder must be set up.
        format: Option<(String, u32, u32)>,
        /// Parameter sets in front if there are any, all with start codes.
        data: Vec<u8>,
    },
    /// The window may have changed.
    Nothing,
    Over,
}

/// Draws until the pictures end. `next` waits a little for one; `restart` asks for a fresh start after the decoder failed.
/// Returns an error when this PC can't show them at all.
pub fn play(
    glass: &Glass,
    mut next: impl FnMut(Duration) -> Next,
    restart: impl Fn(),
    first: impl Fn((u32, u32)),
) -> Result<()> {
    let mut decoder: Option<Decoder> = None;
    let mut size = (16, 10);
    let mut buffers: Option<(Shape, ID3D11RenderTargetView)> = None;
    let mut failures = 0;
    loop {
        let (format, data) = match next(Duration::from_millis(50)) {
            Next::Over => return Ok(()),
            // Redrawing needs the last picture, which the next one brings. DXGI stretches the old one meanwhile.
            Next::Nothing => continue,
            Next::Picture { format, data } => (format, data),
        };
        if let Some((codec, width, height)) = format {
            // The old one first: a graphics card may have room for few.
            decoder = None;
            decoder = Some(Decoder::new(&glass.gpu, &codec, (width, height))?);
            size = (width, height);
            first(size);
        }
        let Some(own) = &mut decoder else { continue };
        match own.decode(&glass.gpu, &data) {
            Ok(Some(picture)) => {
                failures = 0;
                let wanted = glass.wanted();
                if buffers.as_ref().is_none_or(|(shape, _)| *shape != wanted) {
                    buffers = None;
                    buffers = Some((wanted, buffer(glass, wanted)?));
                }
                let (shape, target) = buffers.as_ref().expect("made above");
                glass.gpu.show(
                    picture.planes,
                    picture.size,
                    size,
                    target,
                    place(size, (shape.width, shape.height)),
                );
                // Right away. If two come within one refresh, the newer one wins.
                unsafe { glass.chain.Present(0, DXGI_PRESENT(0)).ok()? };
                glass.shown.fetch_add(1, Relaxed);
            }
            Ok(None) => {}
            Err(error) => {
                failures += 1;
                if failures > 5 {
                    return Err(error);
                }
                decoder = None;
                restart();
            }
        }
    }
}

fn buffer(glass: &Glass, shape: Shape) -> Result<ID3D11RenderTargetView> {
    unsafe {
        glass.gpu.context.ClearState();
        glass.gpu.context.Flush();
        glass.chain.ResizeBuffers(
            0,
            shape.width.max(1),
            shape.height.max(1),
            DXGI_FORMAT_UNKNOWN,
            DXGI_SWAP_CHAIN_FLAG(0),
        )?;
        // The panel measures in the app's pixels, the buffers in the screen's.
        glass
            .chain
            .cast::<IDXGISwapChain2>()?
            .SetMatrixTransform(&DXGI_MATRIX_3X2_F {
                _11: 1.0 / shape.scale,
                _22: 1.0 / shape.scale,
                ..Default::default()
            })?;
        glass
            .gpu
            .target(&glass.chain.GetBuffer(0)?, DXGI_FORMAT_B8G8R8A8_UNORM)
    }
}

/// As big as fits, in the middle: x, y, width, height.
pub fn place(picture: (u32, u32), room: (u32, u32)) -> [f32; 4] {
    let [w, h, all_w, all_h] =
        [picture.0, picture.1, room.0, room.1].map(|side| side.max(1) as f32);
    let scale = (all_w / w).min(all_h / h);
    let (width, height) = ((w * scale).round(), (h * scale).round());
    [
        ((all_w - width) / 2.0).round(),
        ((all_h - height) / 2.0).round(),
        width,
        height,
    ]
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;

    use super::*;
    use crate::video::Encoder;
    use crate::windows::{
        capture::{Capture, copy, main_screen},
        decode::can_show,
        encode::{ScreenEncoder, can_make},
        start_media,
    };

    #[test]
    fn a_picture_keeps_its_shape() {
        assert_eq!(place((1600, 1000), (800, 600)), [0.0, 50.0, 800.0, 500.0]);
        assert_eq!(place((1000, 1000), (800, 600)), [100.0, 0.0, 600.0, 600.0]);
    }

    /// The colour in the middle, blue green red.
    fn middle(gpu: &Gpu, texture: &ID3D11Texture2D, (width, height): (u32, u32)) -> [u8; 3] {
        let (mut colour, x) = ([0; 3], width as usize / 2 * 4);
        gpu.read(texture, &gpu.readable(texture).unwrap(), |y, row| {
            if y == height as usize / 2 {
                colour.copy_from_slice(&row[x..x + 3]);
            }
        })
        .unwrap();
        colour
    }

    /// Screen to encoder to decoder to screen, with whatever this machine has.
    fn round_trip(codec: &'static str) {
        let gpu = Arc::new(Gpu::new(None).unwrap());
        let size = (1280, 720);
        let screen = gpu
            .texture(
                size,
                DXGI_FORMAT_B8G8R8A8_UNORM,
                D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE,
            )
            .unwrap();
        let target = gpu.target(&screen, DXGI_FORMAT_B8G8R8A8_UNORM).unwrap();
        let result = gpu
            .texture(size, DXGI_FORMAT_B8G8R8A8_UNORM, D3D11_BIND_RENDER_TARGET)
            .unwrap();
        let shown = gpu.target(&result, DXGI_FORMAT_B8G8R8A8_UNORM).unwrap();
        let pool = Arc::new(Mutex::new(Vec::new()));
        let mut encoder = ScreenEncoder::new(gpu.clone(), codec);
        let mut decoder: Option<Decoder> = None;

        // A warm brown, then others, so that one picture can't pass for another.
        for (i, colour) in [[0.60, 0.35, 0.20], [0.20, 0.35, 0.60], [0.95, 0.90, 0.85]]
            .iter()
            .enumerate()
        {
            let [r, g, b] = *colour;
            unsafe { gpu.context.ClearRenderTargetView(&target, &[r, g, b, 1.0]) };
            let picture = encoder
                .encode(&copy(&gpu, &screen, &pool).unwrap(), i == 0)
                .expect("the encoder must answer each picture at once");
            assert_eq!(picture.is_keyframe, i == 0);
            // As the viewer's half of the engine hands it over: start codes instead of lengths.
            let mut data = if i == 0 {
                picture.config.annex_b()
            } else {
                Vec::new()
            };
            let mut rest = &picture.data[..];
            while let Some((length, after)) = rest.split_first_chunk::<4>() {
                let (unit, after) = after.split_at(u32::from_be_bytes(*length) as usize);
                data.extend_from_slice(&[0, 0, 0, 1]);
                data.extend_from_slice(unit);
                rest = after;
            }
            let decoder = decoder.get_or_insert_with(|| {
                Decoder::new(
                    &gpu,
                    &picture.config.codec,
                    (picture.config.width, picture.config.height),
                )
                .unwrap()
            });
            let decoded = decoder
                .decode(&gpu, &data)
                .unwrap()
                .expect("the decoder must show each picture at once");
            gpu.show(
                decoded.planes,
                decoded.size,
                size,
                &shown,
                [0.0, 0.0, 1280.0, 720.0],
            );
            let seen = middle(&gpu, &result, size);
            for (seen, wanted) in seen.iter().zip([b, g, r]) {
                assert!(
                    (f32::from(*seen) - wanted * 255.0).abs() < 6.0,
                    "{codec} picture {i}: {seen} instead of {}",
                    wanted * 255.0
                );
            }
        }
    }

    #[test]
    fn h264_shows_what_was_on_the_screen() {
        start_media().unwrap();
        assert!(
            can_make("h264") && can_show("h264"),
            "every Windows PC must be able to"
        );
        round_trip("h264");
    }

    #[test]
    fn hevc_too_where_this_pc_can() {
        start_media().unwrap();
        println!(
            "HEVC here: make {}, show {}",
            can_make("hevc"),
            can_show("hevc")
        );
        if can_make("hevc") && can_show("hevc") {
            round_trip("hevc");
        }
        assert!(!can_make("av1") && !can_show("av1"));
    }

    /// The machine's real screen. Its size and colours are whatever they are.
    #[test]
    fn the_real_screen_can_be_taken() {
        start_media().unwrap();
        let (adapter, output) = match main_screen() {
            Ok(found) => found,
            Err(error) => return println!("No screen here: {error}"),
        };
        let gpu = Arc::new(Gpu::new(Some(&adapter.cast().unwrap())).unwrap());
        let (send, taken) = std::sync::mpsc::channel();
        let capture = Capture::start(gpu.clone(), output, move |picture| {
            let _ = send.send(picture);
        })
        .unwrap();
        let picture = taken
            .recv_timeout(Duration::from_secs(5))
            .expect("a first picture of a still screen");
        println!("The screen is {:?}", picture.size);
        assert!(picture.size.0 >= 640 && picture.size.1 >= 480);
        let encoded = ScreenEncoder::new(gpu, "h264")
            .encode(&picture, true)
            .unwrap();
        assert!(encoded.is_keyframe && encoded.config.parameter_sets.len() >= 2);
        drop(capture);
    }
}
