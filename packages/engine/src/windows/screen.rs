//! The other computer's screen, drawn into a `SwapChainPanel` of the app. Everything from the network to the glass happens on
//! one thread here, so C# never touches a picture.

use std::{
    ffi::c_void,
    sync::{Mutex, MutexGuard, PoisonError},
    time::{Duration, Instant},
};

use windows::{
    Win32::{
        Foundation::E_POINTER,
        Graphics::{
            Direct3D11::*,
            Dxgi::{Common::*, *},
        },
    },
    core::{Error, GUID, HRESULT, IUnknown, IUnknown_Vtbl, Interface, Result},
};

use super::{
    decode::{Decoded, Decoder},
    gpu::Gpu,
};
use crate::{HEVC, SmallPicture, viewport::Viewport};

/// How long the other computer has to send another kind of video, once it was asked.
const PATIENCE: Duration = Duration::from_secs(5);
/// How long the graphics card has to finish a small still.
const STILL_PATIENCE: Duration = Duration::from_millis(100);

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
    paint: Mutex<Paint>,
}

struct Paint {
    shape: Shape,
    /// Where the picture is, for drawing and for the pointer.
    view: Viewport,
    /// Made for `shape`.
    target: Option<ID3D11RenderTargetView>,
    /// The last picture, for when the window changes and the other screen is still.
    last: Option<Last>,
}

struct Last {
    picture: Decoded,
    size: (u32, u32),
    /// Of the other computer.
    display: Option<u32>,
}

#[derive(Clone, Copy, PartialEq)]
pub struct Shape {
    /// In real pixels.
    pub width: u32,
    pub height: u32,
    /// Real pixels for each of the app's.
    pub scale: f32,
}

// Drawing happens under the lock; `connect` alone must run on the app's thread.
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
            paint: Mutex::new(Paint {
                shape,
                view: Viewport::new((shape.width, shape.height)),
                target: None,
                last: None,
            }),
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
        let mut paint = self.lock();
        if paint.shape != shape {
            paint.shape = shape;
            paint.view.set_room((shape.width, shape.height));
            paint.target = None;
            // The next picture tries again.
            let _ = self.draw(&mut paint);
        }
    }

    /// Points and distances are in the app's own pixels.
    pub fn zoom(&self, to: f64, (x, y): (f64, f64)) -> f64 {
        let mut paint = self.lock();
        let (before, scale) = (paint.view.place(), f64::from(paint.shape.scale));
        let zoom = paint.view.zoom(to, (x * scale, y * scale));
        if paint.view.place() != before {
            // The next picture tries again.
            let _ = self.draw(&mut paint);
        }
        zoom
    }

    pub fn move_by(&self, dx: f64, dy: f64) -> (f64, f64) {
        let mut paint = self.lock();
        let (before, scale) = (paint.view.place(), f64::from(paint.shape.scale));
        let moved = paint.view.move_by(dx * scale, dy * scale);
        if paint.view.place() != before {
            // The next picture tries again.
            let _ = self.draw(&mut paint);
        }
        (moved.0 / scale, moved.1 / scale)
    }

    pub fn spot(&self, (x, y): (f64, f64)) -> (f64, f64) {
        let paint = self.lock();
        let scale = f64::from(paint.shape.scale);
        paint.view.spot((x * scale, y * scale))
    }

    pub fn point(&self, spot: (f64, f64)) -> (f64, f64) {
        let paint = self.lock();
        let scale = f64::from(paint.shape.scale);
        let (x, y) = paint.view.point(spot);
        (x / scale, y / scale)
    }

    /// All of the last picture, also while it is zoomed, and no side longer than `most`. And of which display it is.
    pub fn still(&self, most: u32) -> Option<(Option<u32>, SmallPicture)> {
        // New pictures wait only while this one is drawn, not until it can be read.
        let (display, still) = {
            let paint = self.lock();
            let last = paint.last.as_ref()?;
            let picture = &last.picture;
            let still = Still::draw(&self.gpu, &picture.planes, picture.size, last.size, most);
            (last.display, still.ok()?)
        };
        Some((display, still.read(&self.gpu).ok()?))
    }

    fn show(&self, picture: Decoded, size: (u32, u32), display: Option<u32>) -> Result<()> {
        let mut paint = self.lock();
        paint.last = Some(Last {
            picture,
            size,
            display,
        });
        paint.view.set_picture(size);
        self.draw(&mut paint)
    }

    fn draw(&self, paint: &mut Paint) -> Result<()> {
        let Some(Last { picture, size, .. }) = &paint.last else {
            return Ok(());
        };
        let shape = paint.shape;
        if paint.target.is_none() {
            paint.target = Some(self.buffer(shape)?);
        }
        let target = paint.target.as_ref().expect("made above");
        let place = paint.view.place().map(|side| side as f32);
        self.gpu
            .show(&picture.planes, picture.size, *size, target, place);
        // Right away. If two come within one refresh, the newer one wins.
        unsafe { self.chain.Present(0, DXGI_PRESENT(0)).ok() }
    }

    fn buffer(&self, shape: Shape) -> Result<ID3D11RenderTargetView> {
        unsafe {
            // Nothing may hold the old buffers.
            self.gpu.context.ClearState();
            self.gpu.context.Flush();
            self.chain.ResizeBuffers(
                0,
                shape.width.max(1),
                shape.height.max(1),
                DXGI_FORMAT_UNKNOWN,
                DXGI_SWAP_CHAIN_FLAG(0),
            )?;
            // The panel measures in the app's pixels, the buffers in the screen's.
            self.chain
                .cast::<IDXGISwapChain2>()?
                .SetMatrixTransform(&DXGI_MATRIX_3X2_F {
                    _11: 1.0 / shape.scale,
                    _22: 1.0 / shape.scale,
                    ..Default::default()
                })?;
            self.gpu
                .target(&self.chain.GetBuffer(0)?, DXGI_FORMAT_B8G8R8A8_UNORM)
        }
    }

    fn lock(&self) -> MutexGuard<'_, Paint> {
        self.paint.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// A small still on its way out of the graphics card.
struct Still {
    size: (u32, u32),
    /// Twice as large.
    readable: ID3D11Texture2D,
}

impl Still {
    /// Doesn't wait for the graphics card. `textures` and `shown` are as in [`Gpu::show`].
    fn draw(
        gpu: &Gpu,
        planes: &[ID3D11ShaderResourceView; 2],
        textures: (u32, u32),
        shown: (u32, u32),
        most: u32,
    ) -> Result<Self> {
        let longest = shown.0.max(shown.1).max(1);
        let scaled = |side: u32| {
            let side = u64::from(side) * u64::from(most.min(longest)) / u64::from(longest);
            side.max(1) as u32
        };
        let size = (scaled(shown.0), scaled(shown.1));
        // Drawn twice as large, and four pixels become one, or fine lines would break up.
        let large = (size.0 * 2, size.1 * 2);
        let screen = gpu.texture(large, DXGI_FORMAT_B8G8R8A8_UNORM, D3D11_BIND_RENDER_TARGET)?;
        let target = gpu.target(&screen, DXGI_FORMAT_B8G8R8A8_UNORM)?;
        let readable = gpu.readable(&screen)?;
        let place = [0.0, 0.0, large.0 as f32, large.1 as f32];
        gpu.show(planes, textures, shown, &target, place);
        unsafe {
            gpu.context.CopyResource(&readable, &screen);
            // Or the graphics card might not begin before the next picture.
            gpu.context.Flush();
        }
        Ok(Self { size, readable })
    }

    fn read(&self, gpu: &Gpu) -> Result<SmallPicture> {
        let (width, height) = self.size;
        let wide = width as usize;
        // Four bytes a pixel, twice as many of them.
        let row = wide * 8;
        let mut rows = Vec::with_capacity(row * height as usize * 2);
        gpu.read_later(&self.readable, STILL_PATIENCE, |_, bytes| {
            rows.extend_from_slice(&bytes[..row]);
        })?;
        let mut sums = vec![[0u16; 3]; wide * height as usize];
        for (y, row) in rows.chunks(row).enumerate() {
            for (x, pixel) in row.as_chunks::<4>().0.iter().enumerate() {
                let sum = &mut sums[y / 2 * wide + x / 2];
                // The screen has blue first.
                for (sum, part) in sum.iter_mut().zip([pixel[2], pixel[1], pixel[0]]) {
                    *sum += u16::from(part);
                }
            }
        }
        let rgba = sums.iter().flat_map(|sum| {
            let [red, green, blue] = sum.map(|part| (part / 4) as u8);
            [red, green, blue, 255]
        });
        Ok(SmallPicture {
            width,
            height,
            rgba: rgba.collect(),
        })
    }
}

pub struct Coming {
    /// Codec, width and height, when the decoder must be set up.
    pub format: Option<(String, u32, u32)>,
    /// Of the other computer.
    pub display: Option<u32>,
    /// Parameter sets in front when there is a format, all with start codes.
    pub data: Vec<u8>,
}

/// Shows pictures until `next` says there are no more. `restart` asks for a fresh start after the decoder failed, and
/// `only_h264` for another kind of video when it can't cope with HEVC. Returns an error when this PC can't show them at all.
pub fn play(
    glass: &Glass,
    mut next: impl FnMut() -> Option<Coming>,
    restart: impl Fn(),
    only_h264: impl Fn(),
    first: impl Fn((u32, u32), Option<u32>),
) -> Result<()> {
    let mut decoder: Option<Decoder> = None;
    let (mut size, mut announced, mut failures) = ((0, 0), ((0, 0), None), 0);
    let mut is_hevc = false;
    // Since when, and why, HEVC is not wanted any more.
    let mut gave_up: Option<(Instant, Error)> = None;
    while let Some(Coming {
        format,
        display,
        data,
    }) = next()
    {
        if let Some((codec, width, height)) = format {
            // The old one first: a graphics card has room for few.
            drop(decoder.take());
            is_hevc = codec == HEVC;
            size = (width, height);
            if !is_hevc || gave_up.is_none() {
                match Decoder::new(&glass.gpu, &codec, size) {
                    Ok(new) => decoder = Some(new),
                    Err(error) if is_hevc => {
                        gave_up = Some((Instant::now(), error));
                        only_h264();
                    }
                    Err(error) => return Err(error),
                }
            }
        }
        if let Some((since, error)) = &gave_up
            && is_hevc
        {
            // Still the old kind: the other computer doesn't know another.
            if since.elapsed() > PATIENCE {
                return Err(error.clone());
            }
            continue;
        }
        let Some(own) = &mut decoder else { continue };
        match own.decode(&glass.gpu, &data) {
            Ok(Some(picture)) => {
                failures = 0;
                glass.show(picture, size, display)?;
                if announced != (size, display) {
                    announced = (size, display);
                    first(size, display);
                }
            }
            Ok(None) => {}
            Err(error) => {
                failures += 1;
                decoder = None;
                // Each one takes a whole picture, which can be long on a slow network. While nothing was ever on the screen, HEVC may just
                // not work here.
                let tries = if is_hevc && announced.0 == (0, 0) {
                    1
                } else {
                    5
                };
                if failures <= tries {
                    restart();
                } else if is_hevc {
                    (gave_up, failures) = (Some((Instant::now(), error)), 0);
                    only_h264();
                } else {
                    return Err(error);
                }
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::{sync::Arc, time::Duration};

    use std::cell::Cell;

    use super::*;
    use crate::windows::{
        capture::{Capture, copy, main_screen},
        decode::can_show,
        displays::text,
        encode::{ScreenEncoder, Screenshot, can_make},
        gpu::Turn,
        start_media,
    };
    use crate::{
        H264,
        video::{EncodedPicture, Encoder},
    };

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

    /// Each pixel of the picture is as bright as it is far from the left, then from the top. So what is drawn under the pointer says
    /// where it is.
    #[test]
    fn a_zoomed_picture_is_drawn_where_the_pointer_expects_it() {
        let gpu = Gpu::new(None).unwrap();
        let (picture, room) = ((64, 40), (300, 200));
        let plane = |format, bytes: &[u8], row, size| {
            let texture = gpu
                .texture(size, format, D3D11_BIND_SHADER_RESOURCE)
                .unwrap();
            let data = bytes.as_ptr().cast();
            unsafe {
                gpu.context
                    .UpdateSubresource(&texture, 0, None, data, row, 0)
            };
            gpu.source(&texture, format).unwrap()
        };
        let chroma = plane(DXGI_FORMAT_R8G8_UNORM, &[128; 64 * 20], 64, (32, 20));
        let screen = gpu
            .texture(room, DXGI_FORMAT_B8G8R8A8_UNORM, D3D11_BIND_RENDER_TARGET)
            .unwrap();
        let target = gpu.target(&screen, DXGI_FORMAT_B8G8R8A8_UNORM).unwrap();
        for is_across in [true, false] {
            let bright = |i: usize| 16 + 3 * if is_across { i % 64 } else { i / 64 } as u8;
            let bytes: Vec<u8> = (0..64 * 40).map(bright).collect();
            let planes = [
                plane(DXGI_FORMAT_R8_UNORM, &bytes, 64, picture),
                chroma.clone(),
            ];
            for (zoom, x, y) in [
                (1.0, 0.0, 0.0),
                (2.0, 299.0, 199.0),
                (3.7, 90.0, 150.0),
                (5.0, 0.0, 0.0),
                (5.0, 299.0, 199.0),
            ] {
                let mut view = Viewport::new(room);
                view.set_picture(picture);
                view.zoom(zoom, (x, y));
                let [left, top, width, height] = view.place();
                gpu.show(
                    &planes,
                    picture,
                    picture,
                    &target,
                    view.place().map(|side| side as f32),
                );
                gpu.read(&screen, &gpu.readable(&screen).unwrap(), |y, row| {
                    for x in (0..room.0 as usize).step_by(7) {
                        let at = (x as f64 + 0.5, y as f64 + 0.5);
                        if at.0 < left || at.0 > left + width || at.1 < top || at.1 > top + height {
                            continue;
                        }
                        let drawn = f64::from(row[x * 4]) * 219.0 / 255.0 / 3.0;
                        let spot = view.spot(at);
                        let meant = if is_across {
                            spot.0 * 63.0
                        } else {
                            spot.1 * 39.0
                        };
                        // Between two pixels the colours run into each other.
                        assert!(
                            (drawn - meant).abs() < 0.8,
                            "{zoom} at {at:?}: {drawn}, not {meant}"
                        );
                    }
                })
                .unwrap();
            }
        }
    }

    /// Dark on the left and bright on the right, both reddish.
    #[test]
    fn a_still_is_all_of_the_picture_only_smaller() {
        let gpu = Gpu::new(None).unwrap();
        let plane = |format, bytes: &[u8], size| {
            let texture = gpu
                .texture(size, format, D3D11_BIND_SHADER_RESOURCE)
                .unwrap();
            let data = bytes.as_ptr().cast();
            unsafe {
                gpu.context
                    .UpdateSubresource(&texture, 0, None, data, 64, 0)
            };
            gpu.source(&texture, format).unwrap()
        };
        let bright: Vec<u8> = (0..64 * 40)
            .map(|i| if i % 64 < 32 { 60 } else { 160 })
            .collect();
        let planes = [
            plane(DXGI_FORMAT_R8_UNORM, &bright, (64, 40)),
            plane(
                DXGI_FORMAT_R8G8_UNORM,
                &[110, 170].repeat(32 * 20),
                (32, 20),
            ),
        ];
        // The decoder's textures may be larger than the picture.
        for (shown, most, size) in [
            ((64, 40), 480, (64, 40)),
            ((64, 40), 32, (32, 20)),
            ((64, 30), 32, (32, 15)),
        ] {
            let made = Still::draw(&gpu, &planes, (64, 40), shown, most)
                .and_then(|still| still.read(&gpu))
                .unwrap();
            assert_eq!((made.width, made.height), size);
            let (wide, high) = (size.0 as usize, size.1 as usize);
            assert_eq!(made.rgba.len(), wide * high * 4);
            let pixel = |x: usize, y: usize| &made.rgba[(y * wide + x) * 4..][..4];
            for y in [0, high - 1] {
                let (dark, bright) = (pixel(1, y), pixel(wide - 2, y));
                assert!(dark[0] + 60 < bright[0], "{dark:?} {bright:?}");
                for one in [dark, bright] {
                    assert!(one[0] > one[2] + 40 && one[3] == 255, "{one:?}");
                }
            }
        }
    }

    /// How bright it is at these places of what the encoder gets, each from 0 to 1.
    fn luma_at<const N: usize>(gpu: &Gpu, picture: &Screenshot, at: [(f64, f64); N]) -> [u8; N] {
        let (width, height) = picture.size;
        let plane = |format, size| gpu.texture(size, format, D3D11_BIND_RENDER_TARGET).unwrap();
        let luma = plane(DXGI_FORMAT_R8_UNORM, picture.size);
        let chroma = plane(DXGI_FORMAT_R8G8_UNORM, (width / 2, height / 2));
        gpu.split(
            &(gpu.source(&picture.texture, DXGI_FORMAT_B8G8R8A8_UNORM)).unwrap(),
            picture.turn,
            &gpu.target(&luma, DXGI_FORMAT_R8_UNORM).unwrap(),
            &gpu.target(&chroma, DXGI_FORMAT_R8G8_UNORM).unwrap(),
            picture.size,
        );
        let pixel = |part: f64, side: u32| (part * f64::from(side)) as usize;
        let mut found = [0; N];
        gpu.read(&luma, &gpu.readable(&luma).unwrap(), |y, row| {
            for (found, at) in found.iter_mut().zip(at) {
                if y == pixel(at.1, height) {
                    *found = row[pixel(at.0, width)];
                }
            }
        })
        .unwrap();
        found
    }

    /// Windows hands the picture of a turned screen over unturned. Where each of its pixels belongs is from `SetDirtyVert` in
    /// Microsoft's sample "DXGIDesktopDuplication".
    #[test]
    fn a_turned_screen_comes_out_upright() {
        let gpu = Arc::new(Gpu::new(None).unwrap());
        let (width, height) = (160, 100);
        for turn in [Turn::None, Turn::Quarter, Turn::Half, Turn::ThreeQuarters] {
            let size = turn.size((width, height));
            assert_eq!(size.0 < size.1, turn as u8 % 2 == 1);
            // Each quarter of the upright picture has its own brightness.
            let bright = |x: u32, y: u32| match (x < size.0 / 2, y < size.1 / 2) {
                (true, true) => 0,
                (false, true) => 80,
                (true, false) => 160,
                (false, false) => 240,
            };
            let mut bytes = Vec::<u8>::new();
            for y in 0..height {
                for x in 0..width {
                    let (x, y) = match turn {
                        Turn::None => (x, y),
                        Turn::Quarter => (size.0 - 1 - y, x),
                        Turn::Half => (size.0 - 1 - x, size.1 - 1 - y),
                        Turn::ThreeQuarters => (y, size.1 - 1 - x),
                    };
                    bytes.extend([bright(x, y), bright(x, y), bright(x, y), 255]);
                }
            }
            let kind = DXGI_FORMAT_B8G8R8A8_UNORM;
            let screen = (gpu.texture((width, height), kind, D3D11_BIND_SHADER_RESOURCE)).unwrap();
            let data = bytes.as_ptr().cast();
            unsafe { (gpu.context).UpdateSubresource(&screen, 0, None, data, width * 4, 0) };
            let picture = copy(&gpu, &screen, &Arc::default()).unwrap().turned(turn);
            assert_eq!(picture.size, size);
            let places = [(0.2, 0.2), (0.8, 0.2), (0.2, 0.8), (0.8, 0.8)];
            let seen = luma_at(&gpu, &picture, places);
            for (seen, wanted) in seen.into_iter().zip([0.0, 80.0, 160.0, 240.0]) {
                let wanted = 16.0 + wanted * 219.0 / 255.0;
                assert!((f64::from(seen) - wanted).abs() < 2.0, "{turn:?}: {seen}");
            }
        }
    }

    /// As the viewer's half of the engine hands it over: start codes instead of lengths.
    fn sent(picture: &EncodedPicture) -> Vec<u8> {
        let mut data = if picture.is_keyframe {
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
        data
    }

    /// GitHub's machine has no HEVC at all, which is what a graphics card that promised too much looks like.
    #[test]
    fn where_hevc_fails_h264_takes_over_on_both_sides() {
        start_media().unwrap();
        if can_make(HEVC) || can_show(HEVC) {
            return;
        }
        let gpu = Arc::new(Gpu::new(None).unwrap());
        let size = (1280, 720);
        let screen = gpu
            .texture(size, DXGI_FORMAT_B8G8R8A8_UNORM, D3D11_BIND_SHADER_RESOURCE)
            .unwrap();
        let picture = copy(&gpu, &screen, &Arc::default()).unwrap();
        let mut encoder = ScreenEncoder::new(gpu.clone(), HEVC);
        let made = encoder.encode(&picture, false).expect("H.264 instead");
        assert_eq!((&*made.config.codec, made.is_keyframe), (H264, true));
        assert!(!encoder.use_codec(HEVC) && encoder.use_codec(H264));

        let hevc = || Coming {
            format: Some((HEVC.into(), size.0, size.1)),
            display: None,
            data: vec![0; 64],
        };
        let h264 = Coming {
            format: Some((H264.into(), size.0, size.1)),
            display: Some(7),
            data: sent(&made),
        };
        let glass = Glass::new(Shape {
            width: 640,
            height: 360,
            scale: 1.0,
        })
        .unwrap();
        let (asked, shown) = (Cell::new(0), Cell::new(None));
        let mut coming = [hevc(), hevc(), h264].into_iter();
        play(
            &glass,
            || coming.next(),
            || panic!("starting again doesn't help"),
            || asked.set(asked.get() + 1),
            |size, display| shown.set(Some((size, display))),
        )
        .unwrap();
        assert_eq!((asked.get(), shown.get()), (1, Some((size, Some(7)))));

        // A computer that never learns another kind of video.
        let start = Instant::now();
        let end = play(
            &glass,
            || {
                std::thread::sleep(Duration::from_millis(100));
                (start.elapsed() < PATIENCE * 2).then(hevc)
            },
            || {},
            || {},
            |_, _| {},
        );
        assert!(end.is_err() && start.elapsed() > PATIENCE);
    }

    /// Windows' decoder used to hold one in four back until the next picture came. A still screen has no next one.
    #[test]
    fn the_first_picture_shows_at_once() {
        start_media().unwrap();
        let gpu = Arc::new(Gpu::new(None).unwrap());
        let size = (1280, 720);
        let screen = gpu
            .texture(size, DXGI_FORMAT_B8G8R8A8_UNORM, D3D11_BIND_SHADER_RESOURCE)
            .unwrap();
        let pool = Arc::default();
        let mut encoder = ScreenEncoder::new(gpu.clone(), H264);
        let [first, second] = [true, false].map(|fresh| {
            let picture = copy(&gpu, &screen, &pool).unwrap();
            sent(&encoder.encode(&picture, fresh).unwrap())
        });
        for attempt in 0..60 {
            let mut decoder = Decoder::new(&gpu, H264, size).unwrap();
            for (name, data) in [("first", &first), ("second", &second)] {
                let shown = decoder.decode(&gpu, data).unwrap().is_some();
                assert!(shown, "the {name} picture of decoder {attempt} was held");
            }
        }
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
        // Another one makes the pictures until this one is ready.
        let mut is_ready = codec == H264;
        let start = Instant::now();
        while !is_ready {
            assert!(start.elapsed() < Duration::from_secs(40), "never ready");
            std::thread::sleep(Duration::from_millis(50));
            let made = encoder.encode(&copy(&gpu, &screen, &pool).unwrap(), false);
            is_ready = made.is_some_and(|made| made.config.codec == codec);
        }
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
            let data = sent(&picture);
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
                &decoded.planes,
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
        let name = text(&unsafe { output.GetDesc() }.unwrap().DeviceName);
        let capture = Capture::start(gpu.clone(), output, &name, move |picture| {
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
