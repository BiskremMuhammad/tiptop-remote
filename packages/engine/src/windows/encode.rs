//! The screen to H.264 or HEVC, with the encoder of the graphics card, or Windows' own H.264 encoder without one.

use std::{
    mem::ManuallyDrop,
    sync::{Arc, Mutex, PoisonError},
    time::{Duration, Instant},
};

use windows::{
    Win32::{
        Graphics::{Direct3D11::*, Dxgi::Common::*},
        Media::MediaFoundation::*,
        System::Variant::VARIANT,
    },
    core::{Error, GUID, Interface, Result},
};

use super::{
    decode::{find, format, pair},
    gpu::Gpu,
};
use crate::{
    message::VideoConfig,
    video::{EncodedPicture, Encoder, H264, HEVC},
};

/// The same as the Mac.
const BITS_PER_SECOND: u32 = 40_000_000;
/// Keyframes are big and cause a hitch; the viewer asks when it needs one.
const PICTURES_PER_KEYFRAME: u32 = 100_000;
/// An encoder that takes longer gave up on the picture.
const PATIENCE: Duration = Duration::from_millis(500);
/// An encoder that fails this often in a row never works on this PC.
const TRIES: u32 = 3;

/// A copy of the screen. Dropping it gives the texture back to the pool.
pub struct Screenshot {
    pub texture: ID3D11Texture2D,
    pub size: (u32, u32),
    pub pool: Arc<Mutex<Vec<ID3D11Texture2D>>>,
}

unsafe impl Send for Screenshot {}
unsafe impl Sync for Screenshot {}

impl Drop for Screenshot {
    fn drop(&mut self) {
        let mut pool = self.pool.lock().unwrap_or_else(PoisonError::into_inner);
        // One waiting, one in the encoder, one being taken.
        if pool.len() < 3 {
            pool.push(self.texture.clone());
        }
    }
}

/// Whether this PC can make it.
pub fn can_make(codec: &str) -> bool {
    let list = |kind| {
        format(codec).is_some_and(|format| {
            find(MFT_CATEGORY_VIDEO_ENCODER, None, Some(format), kind)
                .is_ok_and(|found| !found.is_empty())
        })
    };
    // Only H.264 is worth making on the processor.
    list(MFT_ENUM_FLAG_HARDWARE) || (codec == "h264" && list(MFT_ENUM_FLAG_SYNCMFT))
}

/// Encodes screens of any size, and starts over when the size changes. What a graphics card says it can do isn't always true:
/// when it keeps failing, this goes from HEVC to H.264, and then to Windows' own encoder, which every PC has.
pub struct ScreenEncoder {
    gpu: Arc<Gpu>,
    codec: &'static str,
    running: Option<Running>,
    misses: u32,
    hevc_works: bool,
    card_works: bool,
    #[cfg(feature = "demo")]
    asked: u32,
}

// Only the thread it is moved to uses it.
unsafe impl Send for ScreenEncoder {}

impl ScreenEncoder {
    pub fn new(gpu: Arc<Gpu>, codec: &'static str) -> Self {
        Self {
            gpu,
            codec,
            running: None,
            misses: 0,
            hevc_works: true,
            card_works: true,
            #[cfg(feature = "demo")]
            asked: 0,
        }
    }

    fn attempt(&mut self, picture: &Screenshot, keyframe: bool) -> Result<Option<EncodedPicture>> {
        if (self.running.as_ref()).is_none_or(|running| running.source != picture.size) {
            self.running = None;
            note!("encoder: makes one, {} for {:?}", self.codec, picture.size);
            let running = Running::new(&self.gpu, self.codec, picture.size, self.card_works)?;
            self.running = Some(running);
        }
        let running = self.running.as_mut().expect("made above");
        running.encode(&self.gpu, picture, keyframe)
    }

    /// `false` when there is nothing left to try.
    fn step_down(&mut self) -> bool {
        note!(
            "encoder: gives up on {}, on the card {}",
            self.codec,
            self.card_works
        );
        (self.misses, self.running) = (0, None);
        if self.codec == HEVC {
            (self.codec, self.hevc_works) = (H264, false);
            true
        } else {
            std::mem::replace(&mut self.card_works, false)
        }
    }
}

impl Encoder for ScreenEncoder {
    type Picture = Screenshot;

    fn use_codec(&mut self, codec: &str) -> bool {
        let Some(codec) = [HEVC, H264].into_iter().find(|known| *known == codec) else {
            return false;
        };
        if codec != self.codec {
            if !can_make(codec) || codec == HEVC && !self.hevc_works {
                return false;
            }
            (self.codec, self.running, self.misses) = (codec, None, 0);
        }
        true
    }

    fn encode(&mut self, picture: &Screenshot, keyframe: bool) -> Option<EncodedPicture> {
        // The same picture again, because on a still screen no other one comes.
        #[cfg(feature = "demo")]
        {
            self.asked += 1;
        }
        loop {
            #[cfg(feature = "demo")]
            if self.asked <= 8 {
                note!("encoder: begins with picture {}", self.asked);
            }
            let made = self.attempt(picture, keyframe);
            #[cfg(feature = "demo")]
            match &made {
                Ok(Some(made)) if self.asked <= 8 || made.is_keyframe => note!(
                    "encoder: picture {} done, {} {:?}, wanted whole {keyframe}, is whole {}, {} bytes",
                    self.asked,
                    made.config.codec,
                    (made.config.width, made.config.height),
                    made.is_keyframe,
                    made.data.len()
                ),
                Ok(Some(_)) => {}
                Ok(None) => note!("encoder: picture {} DROPPED", self.asked),
                Err(error) => note!(
                    "encoder: picture {} FAILED: {}, card {}",
                    self.asked,
                    super::measure::code(error),
                    super::measure::health(&self.gpu)
                ),
            }
            match made {
                Ok(Some(made)) => {
                    self.misses = 0;
                    return Some(made);
                }
                Ok(None) => {}
                // A new one starts with a keyframe.
                Err(_) => self.running = None,
            }
            self.misses += 1;
            if self.misses >= TRIES && !self.step_down() {
                return None;
            }
        }
    }
}

/// The picture size for a screen. H.264 decoders stop at 4096 x 2304, so bigger screens are scaled down for it.
fn fit(codec: &str, (width, height): (u32, u32)) -> (u32, u32) {
    let scale = if codec == "hevc" {
        1.0
    } else {
        (4096.0 / f64::from(width))
            .min(2304.0 / f64::from(height))
            .min(1.0)
    };
    let side = |side: u32| ((f64::from(side) * scale) as u32 & !1).max(2);
    (side(width), side(height))
}

struct Running {
    transform: IMFTransform,
    /// Hardware encoders work on their own and say when they want something.
    events: Option<IMFMediaEventGenerator>,
    wanted: u32,
    ready: u32,
    codec: &'static str,
    source: (u32, u32),
    size: (u32, u32),
    planes: Planes,
    /// From the encoder itself, for those that don't repeat them in the stream.
    sets: Vec<Vec<u8>>,
    time: i64,
    room: u32,
    provides: bool,
}

/// What the screen is drawn into. An encoder on the graphics card reads both planes from there.
enum Planes {
    Card {
        texture: ID3D11Texture2D,
        luma: ID3D11RenderTargetView,
        chroma: ID3D11RenderTargetView,
    },
    Memory {
        textures: [ID3D11Texture2D; 2],
        readable: [ID3D11Texture2D; 2],
        luma: ID3D11RenderTargetView,
        chroma: ID3D11RenderTargetView,
    },
}

impl Planes {
    fn on_card(gpu: &Gpu, size: (u32, u32)) -> Result<Self> {
        let texture = gpu.texture(size, DXGI_FORMAT_NV12, D3D11_BIND_RENDER_TARGET)?;
        Ok(Self::Card {
            luma: gpu.target(&texture, DXGI_FORMAT_R8_UNORM)?,
            chroma: gpu.target(&texture, DXGI_FORMAT_R8G8_UNORM)?,
            texture,
        })
    }

    fn in_memory(gpu: &Gpu, (width, height): (u32, u32)) -> Result<Self> {
        let luma = gpu.texture(
            (width, height),
            DXGI_FORMAT_R8_UNORM,
            D3D11_BIND_RENDER_TARGET,
        )?;
        let chroma = gpu.texture(
            (width / 2, height / 2),
            DXGI_FORMAT_R8G8_UNORM,
            D3D11_BIND_RENDER_TARGET,
        )?;
        Ok(Self::Memory {
            readable: [gpu.readable(&luma)?, gpu.readable(&chroma)?],
            luma: gpu.target(&luma, DXGI_FORMAT_R8_UNORM)?,
            chroma: gpu.target(&chroma, DXGI_FORMAT_R8G8_UNORM)?,
            textures: [luma, chroma],
        })
    }
}

impl Running {
    fn new(gpu: &Gpu, codec: &'static str, source: (u32, u32), card_works: bool) -> Result<Self> {
        let missing = || Error::from(MF_E_TOPO_CODEC_NOT_FOUND);
        let format = format(codec).ok_or_else(missing)?;
        let mut last = missing();
        for hardware in [true, false] {
            let is_possible = if hardware {
                card_works && gpu.manager.is_some()
            } else {
                codec == H264
            };
            if !is_possible {
                continue;
            }
            let kind = if hardware {
                MFT_ENUM_FLAG_HARDWARE
            } else {
                MFT_ENUM_FLAG_SYNCMFT
            };
            for activate in find(MFT_CATEGORY_VIDEO_ENCODER, None, Some(format), kind)? {
                // A PC can have two graphics cards. The encoder of the other one says no here.
                #[cfg(feature = "demo")]
                let name = super::measure::encoder_name(&activate);
                note!("encoder: tries \"{name}\", on the card {hardware}");
                let made = Self::start(gpu, &activate, hardware, codec, format, source);
                #[cfg(feature = "demo")]
                note!("encoder: \"{name}\": {}", super::measure::answer(&made));
                match made {
                    Ok(running) => return Ok(running),
                    Err(error) => last = error,
                }
            }
        }
        Err(last)
    }

    fn start(
        gpu: &Gpu,
        activate: &IMFActivate,
        hardware: bool,
        codec: &'static str,
        format: GUID,
        source: (u32, u32),
    ) -> Result<Self> {
        let size = fit(codec, source);
        unsafe {
            let transform: IMFTransform = activate.ActivateObject()?;
            note!("encoder: activated");
            let mut events = None;
            if let Ok(attributes) = transform.GetAttributes() {
                if attributes.GetUINT32(&MF_TRANSFORM_ASYNC).unwrap_or(0) != 0 {
                    attributes.SetUINT32(&MF_TRANSFORM_ASYNC_UNLOCK, 1)?;
                    events = Some(transform.cast::<IMFMediaEventGenerator>()?);
                }
                let _ = attributes.SetUINT32(&MF_LOW_LATENCY, 1);
            }
            let planes = match &gpu.manager {
                Some(manager) if hardware => {
                    transform
                        .ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, manager.as_raw() as usize)?;
                    Planes::on_card(gpu, size)?
                }
                _ => Planes::in_memory(gpu, size)?,
            };

            note!(
                "encoder: has the device and the textures, works on its own {}",
                events.is_some()
            );
            // Not every encoder knows all of these, and it works without them.
            if let Ok(options) = transform.cast::<ICodecAPI>() {
                for (option, value) in [
                    (&CODECAPI_AVLowLatencyMode, VARIANT::from(true)),
                    (
                        &CODECAPI_AVEncCommonRateControlMode,
                        VARIANT::from(eAVEncCommonRateControlMode_CBR.0 as u32),
                    ),
                    (
                        &CODECAPI_AVEncCommonMeanBitRate,
                        VARIANT::from(BITS_PER_SECOND),
                    ),
                    (&CODECAPI_AVEncMPVDefaultBPictureCount, VARIANT::from(0u32)),
                    (
                        &CODECAPI_AVEncMPVGOPSize,
                        VARIANT::from(PICTURES_PER_KEYFRAME),
                    ),
                ] {
                    let _ = options.SetValue(option, &value);
                }
            }

            let output = MFCreateMediaType()?;
            describe(&output, &format, size)?;
            output.SetUINT32(&MF_MT_AVG_BITRATE, BITS_PER_SECOND)?;
            let profile = if codec == "h264" {
                eAVEncH264VProfile_High.0
            } else {
                eAVEncH265VProfile_Main_420_8.0
            };
            output.SetUINT32(&MF_MT_MPEG2_PROFILE, profile as u32)?;
            transform.SetOutputType(0, &output, 0)?;
            note!("encoder: took the output type");
            let input = MFCreateMediaType()?;
            describe(&input, &MFVideoFormat_NV12, size)?;
            transform.SetInputType(0, &input, 0)?;
            note!("encoder: took the input type");

            let info = transform.GetOutputStreamInfo(0)?;
            transform.ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0)?;
            transform.ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0)?;
            Ok(Self {
                transform,
                events,
                wanted: 0,
                ready: 0,
                codec,
                source,
                size,
                planes,
                sets: Vec::new(),
                time: 0,
                room: info.cbSize.max(size.0 * size.1 * 3 / 2),
                provides: info.dwFlags
                    & (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES.0
                        | MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES.0) as u32
                    != 0,
            })
        }
    }

    fn encode(
        &mut self,
        gpu: &Gpu,
        picture: &Screenshot,
        keyframe: bool,
    ) -> Result<Option<EncodedPicture>> {
        unsafe {
            let sample = self.draw(gpu, picture)?;
            sample.SetSampleTime(self.time)?;
            sample.SetSampleDuration(166_667)?;
            self.time += 166_667;
            if keyframe && let Ok(options) = self.transform.cast::<ICodecAPI>() {
                let _ = options.SetValue(&CODECAPI_AVEncVideoForceKeyFrame, &VARIANT::from(1u32));
            }

            if self.events.is_some() {
                if !self.wait(|own| own.wanted > 0)? {
                    return Ok(None);
                }
                self.wanted -= 1;
                self.transform.ProcessInput(0, &sample, 0)?;
                if !self.wait(|own| own.ready > 0)? {
                    return Ok(None);
                }
                self.ready -= 1;
            } else {
                self.transform.ProcessInput(0, &sample, 0)?;
            }
            match self.take() {
                Ok(sample) => self.finish(&sample),
                Err(error) if error.code() == MF_E_TRANSFORM_NEED_MORE_INPUT => Ok(None),
                Err(error) => Err(error),
            }
        }
    }

    /// `false` when the encoder said nothing for too long.
    #[allow(non_upper_case_globals)]
    unsafe fn wait(&mut self, done: impl Fn(&Self) -> bool) -> Result<bool> {
        let start = Instant::now();
        while !done(self) {
            let event = unsafe {
                self.events
                    .as_ref()
                    .expect("only asked then")
                    .GetEvent(MF_EVENT_FLAG_NO_WAIT)
            };
            match event {
                Ok(event) => match MF_EVENT_TYPE(unsafe { event.GetType()? } as i32) {
                    METransformNeedInput => self.wanted += 1,
                    METransformHaveOutput => self.ready += 1,
                    MEError => return Err(MF_E_UNEXPECTED.into()),
                    _ => {}
                },
                Err(error) if error.code() == MF_E_NO_EVENTS_AVAILABLE => {
                    if start.elapsed() > PATIENCE {
                        note!(
                            "encoder: said nothing for {PATIENCE:?}, wanted {}, ready {}",
                            self.wanted,
                            self.ready
                        );
                        return Ok(false);
                    }
                    std::thread::sleep(Duration::from_micros(300));
                }
                Err(error) => return Err(error),
            }
        }
        Ok(true)
    }

    unsafe fn draw(&self, gpu: &Gpu, picture: &Screenshot) -> Result<IMFSample> {
        let screen = gpu.source(&picture.texture, DXGI_FORMAT_B8G8R8A8_UNORM)?;
        unsafe {
            let sample = MFCreateSample()?;
            match &self.planes {
                Planes::Card {
                    texture,
                    luma,
                    chroma,
                } => {
                    gpu.split(&screen, luma, chroma, self.size);
                    let buffer =
                        MFCreateDXGISurfaceBuffer(&ID3D11Texture2D::IID, texture, 0, false)?;
                    buffer.SetCurrentLength(self.size.0 * self.size.1 * 3 / 2)?;
                    sample.AddBuffer(&buffer)?;
                }
                Planes::Memory {
                    textures,
                    readable,
                    luma,
                    chroma,
                } => {
                    gpu.split(&screen, luma, chroma, self.size);
                    let (width, height) = (self.size.0 as usize, self.size.1 as usize);
                    let buffer = MFCreateMemoryBuffer((width * height * 3 / 2) as u32)?;
                    let mut place = std::ptr::null_mut();
                    buffer.Lock(&mut place, None, None)?;
                    let all = std::slice::from_raw_parts_mut(place, width * height * 3 / 2);
                    let (first, second) = all.split_at_mut(width * height);
                    let copied =
                        [first, second]
                            .into_iter()
                            .enumerate()
                            .try_for_each(|(i, plane)| {
                                gpu.read(&textures[i], &readable[i], |y, row| {
                                    plane[y * width..][..width].copy_from_slice(&row[..width])
                                })
                            });
                    buffer.Unlock()?;
                    copied?;
                    buffer.SetCurrentLength((width * height * 3 / 2) as u32)?;
                    sample.AddBuffer(&buffer)?;
                }
            }
            Ok(sample)
        }
    }

    unsafe fn take(&mut self) -> Result<IMFSample> {
        unsafe {
            loop {
                let own = if self.provides {
                    None
                } else {
                    let sample = MFCreateSample()?;
                    sample.AddBuffer(&MFCreateMemoryBuffer(self.room)?)?;
                    Some(sample)
                };
                let mut data = [MFT_OUTPUT_DATA_BUFFER {
                    pSample: ManuallyDrop::new(own),
                    ..Default::default()
                }];
                let result = self.transform.ProcessOutput(0, &mut data, &mut 0);
                let [data] = data;
                drop(ManuallyDrop::into_inner(data.pEvents));
                let sample = ManuallyDrop::into_inner(data.pSample);
                match result {
                    Ok(()) => return sample.ok_or_else(|| MF_E_TRANSFORM_NEED_MORE_INPUT.into()),
                    Err(error) if error.code() == MF_E_TRANSFORM_STREAM_CHANGE => {
                        let output = self.transform.GetOutputAvailableType(0, 0)?;
                        self.transform.SetOutputType(0, &output, 0)?;
                    }
                    Err(error) => return Err(error),
                }
            }
        }
    }

    unsafe fn finish(&mut self, sample: &IMFSample) -> Result<Option<EncodedPicture>> {
        let stream = unsafe {
            let buffer = sample.ConvertToContiguousBuffer()?;
            let (mut data, mut length) = (std::ptr::null_mut(), 0);
            buffer.Lock(&mut data, None, Some(&mut length))?;
            let copy = std::slice::from_raw_parts(data, length as usize).to_vec();
            buffer.Unlock()?;
            copy
        };
        let mut pieces = Pieces::of(self.codec, &stream);
        if pieces.is_keyframe {
            if pieces.sets.is_empty() {
                if self.sets.is_empty() {
                    self.sets = self.announced();
                }
                pieces.sets.clone_from(&self.sets);
            }
            if pieces.sets.is_empty() {
                return Err(MF_E_UNEXPECTED.into());
            }
        }
        if pieces.data.is_empty() {
            return Ok(None);
        }
        Ok(Some(EncodedPicture {
            is_keyframe: pieces.is_keyframe,
            config: VideoConfig {
                codec: self.codec.into(),
                width: self.size.0,
                height: self.size.1,
                parameter_sets: pieces.sets,
            },
            data: pieces.data,
        }))
    }

    fn announced(&self) -> Vec<Vec<u8>> {
        unsafe {
            let Ok(kind) = self.transform.GetOutputCurrentType(0) else {
                return Vec::new();
            };
            let mut bytes =
                vec![0; kind.GetBlobSize(&MF_MT_MPEG_SEQUENCE_HEADER).unwrap_or(0) as usize];
            match kind.GetBlob(&MF_MT_MPEG_SEQUENCE_HEADER, &mut bytes, None) {
                Ok(()) => Pieces::of(self.codec, &bytes).sets,
                Err(_) => Vec::new(),
            }
        }
    }
}

impl Drop for Running {
    fn drop(&mut self) {
        unsafe {
            let _flushed = self.transform.ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
            let _ended = self
                .transform
                .ProcessMessage(MFT_MESSAGE_NOTIFY_END_STREAMING, 0);
            note!("encoder: ends: flush {_flushed:?}, end {_ended:?}");
            if let Ok(closing) = self.transform.cast::<IMFShutdown>() {
                let _closed = closing.Shutdown();
                note!("encoder: shutdown {_closed:?}");
            }
            note!(
                "encoder: {} hold it before it goes",
                super::measure::holders(&self.transform)
            );
        }
    }
}

unsafe fn describe(kind: &IMFMediaType, format: &GUID, (width, height): (u32, u32)) -> Result<()> {
    unsafe {
        kind.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)?;
        kind.SetGUID(&MF_MT_SUBTYPE, format)?;
        kind.SetUINT64(&MF_MT_FRAME_SIZE, pair(width, height))?;
        kind.SetUINT64(&MF_MT_FRAME_RATE, pair(60, 1))?;
        kind.SetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, pair(1, 1))?;
        kind.SetUINT32(&MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive.0 as u32)?;
        // What the shaders make.
        kind.SetUINT32(&MF_MT_YUV_MATRIX, MFVideoTransferMatrix_BT709.0 as u32)?;
        kind.SetUINT32(&MF_MT_VIDEO_PRIMARIES, MFVideoPrimaries_BT709.0 as u32)?;
        kind.SetUINT32(&MF_MT_TRANSFER_FUNCTION, MFVideoTransFunc_709.0 as u32)?;
        kind.SetUINT32(&MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_16_235.0 as u32)
    }
}

/// An encoder's stream, sorted the way the protocol wants it.
struct Pieces {
    is_keyframe: bool,
    /// VPS, SPS, PPS.
    sets: Vec<Vec<u8>>,
    /// The rest, each with its length in front instead of a start code.
    data: Vec<u8>,
}

impl Pieces {
    fn of(codec: &str, stream: &[u8]) -> Self {
        let mut found = Self {
            is_keyframe: false,
            sets: Vec::new(),
            data: Vec::with_capacity(stream.len()),
        };
        for unit in units(stream) {
            let (is_set, is_key, is_marker) = if codec == "h264" {
                let kind = unit[0] & 0x1F;
                (matches!(kind, 7 | 8), kind == 5, kind == 9)
            } else {
                let kind = unit[0] >> 1 & 0x3F;
                (matches!(kind, 32..=34), matches!(kind, 16..=21), kind == 35)
            };
            if is_set {
                found.sets.push(unit.to_vec());
            } else if !is_marker {
                found.is_keyframe |= is_key;
                found
                    .data
                    .extend_from_slice(&(unit.len() as u32).to_be_bytes());
                found.data.extend_from_slice(unit);
            }
        }
        found
    }
}

/// What is between start codes (`00 00 01`, often with one more zero in front). Never an empty piece.
fn units(stream: &[u8]) -> Vec<&[u8]> {
    let mut starts = Vec::new();
    let mut i = 0;
    while i + 3 <= stream.len() {
        if stream[i..i + 3] == [0, 0, 1] {
            starts.push(i);
            i += 3;
        } else {
            i += 1;
        }
    }
    let ends = starts.iter().skip(1).copied().chain([stream.len()]);
    starts
        .iter()
        .zip(ends)
        .filter_map(|(start, end)| {
            let unit = &stream[start + 3..end];
            // Zeros at the end belong to the next start code: a unit never ends with one.
            let length = unit.iter().rposition(|byte| *byte != 0)? + 1;
            Some(&unit[..length])
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_stream_is_sorted_for_the_protocol() {
        let stream = [
            &[0, 0, 0, 1, 0x09, 0x10][..],
            &[0, 0, 0, 1, 0x67, 1, 2],
            &[0, 0, 0, 1, 0x68, 3],
            &[0, 0, 1, 0x65, 4, 0, 0, 3, 5],
            &[0, 0, 1, 0x65, 6, 0, 0, 0],
        ]
        .concat();
        let pieces = Pieces::of("h264", &stream);
        assert!(pieces.is_keyframe);
        assert_eq!(pieces.sets, [vec![0x67, 1, 2], vec![0x68, 3]]);
        assert_eq!(
            pieces.data,
            [0, 0, 0, 6, 0x65, 4, 0, 0, 3, 5, 0, 0, 0, 2, 0x65, 6]
        );
        assert!(!Pieces::of("h264", &[0, 0, 1, 0x41, 9]).is_keyframe);
        assert!(units(&[0, 0, 1]).is_empty() && units(b"").is_empty());
    }

    #[test]
    fn big_screens_are_scaled_down_for_h264() {
        assert_eq!(fit("h264", (1921, 1081)), (1920, 1080));
        assert_eq!(fit("h264", (5120, 2880)), (4096, 2304));
        assert_eq!(fit("h264", (1440, 3440)), (964, 2304));
        assert_eq!(fit("hevc", (5120, 2880)), (5120, 2880));
    }
}
