//! The screen to H.264 or HEVC, with the encoder of the graphics card, or Windows' own H.264 encoder without one.

use std::{
    mem::ManuallyDrop,
    sync::{
        Arc, Mutex, PoisonError,
        atomic::{AtomicU64, Ordering},
    },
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
    gpu::{Gpu, Turn},
    steps::{answer, step},
};
use crate::{
    changeover::{self, Changeover, Maker},
    message::VideoConfig,
    quality::Quality,
    video::{Again, EncodedPicture, Encoder, H264, HEVC, MOST_BITS},
};

/// Keyframes are big and cause a hitch; the viewer asks when it needs one.
const PICTURES_PER_KEYFRAME: u32 = 100_000;
/// An encoder that takes longer gave up on the picture.
const PATIENCE: Duration = Duration::from_millis(500);
/// For the first pictures of a graphics card's encoder. Up to 5 seconds were seen for one.
const FIRST_PATIENCE: Duration = Duration::from_secs(10);
/// It can deliver and then stand still for seconds. So it only takes over after this many pictures in a row that were quick.
const IN_A_ROW: u32 = 10;
const QUICK: Duration = Duration::from_millis(50);
/// For all of that together, after the start.
const WARMING_UP: Duration = Duration::from_secs(30);
/// One that takes longer is written down.
const SLOW: Duration = Duration::from_millis(300);

/// A copy of the screen. Dropping it gives the texture back to the pool.
pub struct Screenshot {
    /// The card that it is on.
    pub gpu: Arc<Gpu>,
    pub texture: ID3D11Texture2D,
    /// Upright, as the person there sees it. The texture lies on its side when the screen is turned.
    pub size: (u32, u32),
    pub turn: Turn,
    pub pool: Arc<Mutex<Vec<ID3D11Texture2D>>>,
    /// From `next_number`. The same one again is a repeat.
    pub number: u64,
}

pub fn next_number() -> u64 {
    static LAST: AtomicU64 = AtomicU64::new(0);
    LAST.fetch_add(1, Ordering::Relaxed)
}

impl Screenshot {
    /// For a copy of a screen that is turned.
    pub fn turned(mut self, turn: Turn) -> Self {
        (self.size, self.turn) = (turn.size(self.size), turn);
        self
    }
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

/// Encodes screens of any size. What a graphics card says it can do isn't always true, and it may need long to start: see
/// `changeover.rs`.
pub struct ScreenEncoder {
    own: Changeover<Pc>,
    /// What the viewer wants, and what `own` has to know when another card's takes its place.
    wanted: &'static str,
    again: Option<Again>,
    bits_per_second: u32,
    /// Of the last picture.
    gpu: Arc<Gpu>,
    codec: String,
}

/// For the whole app.
static CARD: Mutex<()> = Mutex::new(());

impl ScreenEncoder {
    pub fn new(gpu: Arc<Gpu>, codec: &'static str) -> Self {
        Self {
            own: Changeover::new(Pc(gpu.clone()), codec, &CARD),
            wanted: codec,
            again: None,
            bits_per_second: MOST_BITS,
            gpu,
            codec: String::new(),
        }
    }
}

impl Encoder for ScreenEncoder {
    type Picture = Screenshot;

    fn use_codec(&mut self, codec: &str) -> bool {
        let Some(codec) = [HEVC, H264].into_iter().find(|known| *known == codec) else {
            return false;
        };
        let can = can_make(codec) && (codec == H264 || self.own.hevc_works());
        if can {
            self.wanted = codec;
            self.own.use_codec(codec);
        }
        can
    }

    fn when_better(&mut self, again: Again) {
        self.again = Some(again.clone());
        self.own.when_better(again);
    }

    fn aim(&mut self, bits_per_second: u32) {
        self.bits_per_second = bits_per_second;
        self.own.aim(bits_per_second);
    }

    fn adapts(&self) -> bool {
        self.own.adapts()
    }

    fn encode(&mut self, picture: &Screenshot, keyframe: bool) -> Option<EncodedPicture> {
        if !Arc::ptr_eq(&self.gpu, &picture.gpu) {
            // A display on another graphics card. An encoder can't take pictures from there, so all of it begins anew.
            step("pictures come from another graphics card");
            self.gpu = picture.gpu.clone();
            self.own = Changeover::new(Pc(self.gpu.clone()), self.wanted, &CARD);
            self.own.aim(self.bits_per_second);
            if let Some(again) = &self.again {
                self.own.when_better(again.clone());
            }
        }
        let made = self.own.encode(picture, picture.size, keyframe);
        match &made {
            Some(made) if made.config.codec != self.codec => {
                self.codec.clone_from(&made.config.codec);
                step(&format!("pictures are {} now", self.codec));
            }
            Some(_) => {}
            None => step("no encoder works"),
        }
        made
    }
}

struct Pc(Arc<Gpu>);

impl Maker for Pc {
    type Running = Running;

    fn quick(&self, size: (u32, u32)) -> Option<Running> {
        Running::new(&self.0, H264, size, false).ok()
    }

    fn card(&self, codec: &'static str, size: (u32, u32)) -> Option<Running> {
        self.0.manager.as_ref()?;
        Running::new(&self.0, codec, size, true).ok()
    }

    fn warm_up(&self, running: &mut Running, is_wanted: &dyn Fn() -> bool) -> bool {
        let kind = DXGI_FORMAT_B8G8R8A8_UNORM;
        let empty = (self.0).texture(running.source, kind, D3D11_BIND_SHADER_RESOURCE);
        let Ok(empty) = empty else {
            return false;
        };
        running.patience = FIRST_PATIENCE;
        let (start, mut count, mut in_a_row) = (Instant::now(), 0, 0);
        while in_a_row < IN_A_ROW {
            if !is_wanted() || start.elapsed() > WARMING_UP {
                step(&format!("{}: not quick after {count}", running.name()));
                return false;
            }
            let began = Instant::now();
            // Taking over begins with a whole one, so that has to be quick too.
            let whole = count == 0 || in_a_row == IN_A_ROW / 2;
            if !matches!(running.make(&empty, whole), Ok(Some(_))) {
                return false;
            }
            count += 1;
            in_a_row = if began.elapsed() <= QUICK {
                in_a_row + 1
            } else {
                0
            };
            std::thread::sleep(Duration::from_millis(16));
        }
        step(&format!("{}: quick after {count}", running.name()));
        running.patience = PATIENCE;
        true
    }
}

impl changeover::Running for Running {
    type Picture = Screenshot;

    fn aim(&mut self, bits_per_second: u32) {
        self.aimed = bits_per_second;
        self.is_relay |= bits_per_second < MOST_BITS;
    }

    fn adapts(&self) -> bool {
        self.quality.is_some() || self.varies
    }

    fn encode(&mut self, picture: &Screenshot, keyframe: bool) -> Option<EncodedPicture> {
        let is_new = self.last.replace(picture.number) != Some(picture.number);
        self.choose_quality(is_new || keyframe);
        if is_new {
            self.follow();
        }
        self.turn = picture.turn;
        let made = self.make(&picture.texture, keyframe).ok()??;
        if let Some(quality) = &mut self.quality {
            quality.made(made.data.len());
        }
        Some(made)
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

/// Windows' or the graphics card's encoder. Also one that failed while it started has to be shut down, or it may keep the graphics
/// device for as long as the app runs.
struct Transform {
    own: IMFTransform,
    has_device: bool,
}

impl std::ops::Deref for Transform {
    type Target = IMFTransform;

    fn deref(&self) -> &IMFTransform {
        &self.own
    }
}

impl Drop for Transform {
    fn drop(&mut self) {
        step("an encoder ends");
        // One that never started may refuse them.
        unsafe {
            let _ = self.ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
            let _ = self.ProcessMessage(MFT_MESSAGE_NOTIFY_END_STREAMING, 0);
            if self.has_device {
                // None any more: it gives back the one it has.
                let _ = self.ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, 0);
            }
            if let Ok(closing) = self.cast::<IMFShutdown>() {
                let _ = closing.Shutdown();
            }
        }
        step("an encoder has ended");
    }
}

/// Writes down before and after, so that a call that hangs shows.
fn told<T>(name: &str, what: &str, work: impl FnOnce() -> Result<T>) -> Result<T> {
    step(&format!("{name}: {what}"));
    let result = work();
    step(&format!("{name}: {what}: {}", answer(&result)));
    result
}

fn name(codec: &str, hardware: bool) -> String {
    format!(
        "{codec} by {}",
        if hardware { "the card" } else { "Windows" }
    )
}

/// Some say yes and stay with another one.
fn takes_mode(options: &ICodecAPI, mode: u32) -> bool {
    let option = &CODECAPI_AVEncCommonRateControlMode;
    unsafe {
        options.SetValue(option, &VARIANT::from(mode)).is_ok()
            && (options.GetValue(option)).is_ok_and(|now| u32::try_from(&now) == Ok(mode))
    }
}

/// The usual rate and the highest one are the same: small pictures may be as small as they like.
/// The highest one must never be below the usual one, not even for a moment. If one is refused, both stay at `before`, what it was until
/// now.
fn limit(
    bits_per_second: u32,
    before: Option<u32>,
    mut set: impl FnMut(&GUID, u32) -> Result<()>,
) -> Result<()> {
    let mut order = [
        &CODECAPI_AVEncCommonMaxBitRate,
        &CODECAPI_AVEncCommonMeanBitRate,
    ];
    if before.is_some_and(|before| bits_per_second < before) {
        order.reverse();
    }
    let [first, second] = order;
    set(first, bits_per_second)?;
    set(second, bits_per_second).inspect_err(|_| {
        if let Some(before) = before {
            let _ = set(first, before);
        }
    })
}

fn set(options: &ICodecAPI, option: &GUID, value: u32) -> Result<()> {
    unsafe { options.SetValue(option, &VARIANT::from(value)) }
}

/// For the next picture. Windows' own encoder can change it at any time.
fn set_quality(options: &ICodecAPI, qp: u32) -> Result<()> {
    // The same for all kinds of pictures.
    let all = (0..4).fold(0, |all, place| all | u64::from(qp) << (16 * place));
    unsafe { options.SetValue(&CODECAPI_AVEncVideoEncodeQP, &VARIANT::from(all)) }
}

/// How much a card's encoder may save up, or owe: a tenth of a second. Windows' own says yes and doesn't do it.
///
/// Only for H.264, where it counts bytes. For other kinds of video it can be bits, and nothing says which for HEVC.
fn hold(options: &ICodecAPI, codec: &str, bits_per_second: u32) -> Result<()> {
    if codec != H264 {
        return Ok(());
    }
    let bytes = bits_per_second / 8 / 10;
    unsafe { options.SetValue(&CODECAPI_AVEncCommonBufferSize, &VARIANT::from(bytes)) }
}

struct Running {
    gpu: Arc<Gpu>,
    transform: Transform,
    /// Hardware encoders work on their own and say when they want something.
    events: Option<IMFMediaEventGenerator>,
    wanted: u32,
    ready: u32,
    codec: &'static str,
    /// The screen's.
    source: (u32, u32),
    turn: Turn,
    size: (u32, u32),
    planes: Planes,
    /// From the encoder itself, for those that don't repeat them in the stream.
    sets: Vec<Vec<u8>>,
    /// Of the next picture at the earliest, since `began`, in steps of 100 ns.
    time: i64,
    began: Instant,
    room: u32,
    provides: bool,
    patience: Duration,
    hardware: bool,
    /// It has made a picture.
    has_begun: bool,
    /// Its pictures are small when little changes, and the limit can change.
    varies: bool,
    /// The limit that it has, and the one that it should have.
    bits_per_second: u32,
    aimed: u32,
    /// The last one that it was asked to take.
    asked: u32,
    /// The line may be narrow. Set by the first limit below the highest.
    is_relay: bool,
    /// Another limit, or a quality that it didn't take, is written down. Only once.
    noted: bool,
    /// Chooses it for each picture. `None`: the encoder does.
    quality: Option<Quality>,
    /// The number of the last picture.
    last: Option<u64>,
}

// These objects may be used from any thread, and only one has it at a time: first the one that starts it, then the one that encodes.
unsafe impl Send for Running {}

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
    /// `on_card`, or else on the processor.
    fn new(gpu: &Arc<Gpu>, codec: &'static str, source: (u32, u32), on_card: bool) -> Result<Self> {
        let missing = || Error::from(MF_E_TOPO_CODEC_NOT_FOUND);
        let format = format(codec).ok_or_else(missing)?;
        let mut last = missing();
        let kind = if on_card {
            MFT_ENUM_FLAG_HARDWARE
        } else {
            MFT_ENUM_FLAG_SYNCMFT
        };
        for activate in find(MFT_CATEGORY_VIDEO_ENCODER, None, Some(format), kind)? {
            // A PC can have two graphics cards. The encoder of the other one says no here.
            match Self::start(gpu, &activate, on_card, codec, format, source) {
                Ok(running) => return Ok(running),
                Err(error) => last = error,
            }
        }
        Err(last)
    }

    fn start(
        gpu: &Arc<Gpu>,
        activate: &IMFActivate,
        hardware: bool,
        codec: &'static str,
        format: GUID,
        source: (u32, u32),
    ) -> Result<Self> {
        let size = fit(codec, source);
        unsafe {
            let name = &name(codec, hardware);
            let mut transform = Transform {
                own: told(name, "make", || activate.ActivateObject())?,
                has_device: false,
            };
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
                    // Also when it says no: it may have kept it.
                    transform.has_device = true;
                    told(name, "device", || {
                        transform
                            .ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, manager.as_raw() as usize)
                    })?;
                    Planes::on_card(gpu, size)?
                }
                _ => Planes::in_memory(gpu, size)?,
            };

            // Not every encoder knows all of these, and it works without them.
            let (mut varies, mut quality) = (false, None);
            if let Ok(options) = transform.cast::<ICodecAPI>() {
                // Windows' own makes huge pictures after a rest, whatever the limit.
                if !hardware && takes_mode(&options, eAVEncCommonRateControlMode_Quality.0 as u32) {
                    let first = set_quality(&options, Quality::FIRST);
                    step(&format!("{name}: own quality: {}", answer(&first)));
                    quality = first.is_ok().then(Quality::new);
                }
                // At a constant rate a card fills every picture up to its share, however little changed. Only a card may take the
                // variable one, and only with a limit that holds.
                if hardware
                    && takes_mode(
                        &options,
                        eAVEncCommonRateControlMode_PeakConstrainedVBR.0 as u32,
                    )
                {
                    let limited = limit(MOST_BITS, None, |option, value| {
                        set(&options, option, value)
                    });
                    varies = limited.is_ok();
                    step(&format!("{name}: limit: {}", answer(&limited)));
                    if varies {
                        let held = hold(&options, codec, MOST_BITS);
                        step(&format!("{name}: buffer: {}", answer(&held)));
                    }
                }
                if quality.is_none() {
                    let kind = if varies { "variable" } else { "constant" };
                    step(&format!("{name}: {kind} rate"));
                }
                if quality.is_none() && !varies {
                    for (option, value) in [
                        (
                            &CODECAPI_AVEncCommonRateControlMode,
                            eAVEncCommonRateControlMode_CBR.0 as u32,
                        ),
                        (&CODECAPI_AVEncCommonMeanBitRate, MOST_BITS),
                    ] {
                        let _ = options.SetValue(option, &VARIANT::from(value));
                    }
                }
                for (option, value) in [
                    (&CODECAPI_AVLowLatencyMode, VARIANT::from(true)),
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
            output.SetUINT32(&MF_MT_AVG_BITRATE, MOST_BITS)?;
            let profile = if codec == "h264" {
                eAVEncH264VProfile_High.0
            } else {
                eAVEncH265VProfile_Main_420_8.0
            };
            output.SetUINT32(&MF_MT_MPEG2_PROFILE, profile as u32)?;
            told(name, "output type", || {
                transform.SetOutputType(0, &output, 0)
            })?;
            let input = MFCreateMediaType()?;
            describe(&input, &MFVideoFormat_NV12, size)?;
            told(name, "input type", || transform.SetInputType(0, &input, 0))?;

            let info = told(name, "stream info", || transform.GetOutputStreamInfo(0))?;
            for (what, message) in [
                ("begin", MFT_MESSAGE_NOTIFY_BEGIN_STREAMING),
                ("start", MFT_MESSAGE_NOTIFY_START_OF_STREAM),
            ] {
                told(name, what, || transform.ProcessMessage(message, 0))?;
            }
            Ok(Self {
                gpu: gpu.clone(),
                transform,
                events,
                wanted: 0,
                ready: 0,
                codec,
                source,
                turn: Turn::None,
                size,
                planes,
                sets: Vec::new(),
                time: 0,
                began: Instant::now(),
                room: info.cbSize.max(size.0 * size.1 * 3 / 2),
                provides: info.dwFlags
                    & (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES.0
                        | MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES.0) as u32
                    != 0,
                patience: PATIENCE,
                hardware,
                has_begun: false,
                varies,
                bits_per_second: MOST_BITS,
                aimed: MOST_BITS,
                asked: MOST_BITS,
                is_relay: false,
                noted: false,
                quality,
                last: None,
            })
        }
    }

    fn name(&self) -> String {
        name(self.codec, self.hardware)
    }

    /// Gives a card the limit of the line. Some cards may begin a whole new picture then, so repeats keep the limit of the moving ones, and
    /// it only grows in big steps. On a line that has enough it is set once. One that is refused isn't asked for with every picture.
    fn follow(&mut self) {
        let (before, wanted) = (self.bits_per_second, self.aimed);
        let is_asked = std::mem::replace(&mut self.asked, wanted) == wanted;
        if !self.varies || is_asked || (before..before / 4 * 5).contains(&wanted) {
            return;
        }
        let Ok(options) = self.transform.cast::<ICodecAPI>() else {
            return;
        };
        let limited = limit(wanted, Some(before), |option, value| {
            set(&options, option, value)
        });
        let mut held = Ok(());
        if limited.is_ok() {
            held = hold(&options, self.codec, wanted);
            self.bits_per_second = wanted;
        }
        if !std::mem::replace(&mut self.noted, true) {
            let now = |option: &GUID| {
                let value = unsafe { options.GetValue(option) };
                let value = value.and_then(|value| u32::try_from(&value));
                value.map_or_else(|error| answer::<()>(&Err(error)), |value| value.to_string())
            };
            step(&format!(
                "{}: limit {wanted}: {}, now {}; buffer: {}, now {}",
                self.name(),
                answer(&limited),
                now(&CODECAPI_AVEncCommonMaxBitRate),
                answer(&held),
                now(&CODECAPI_AVEncCommonBufferSize),
            ));
        }
    }

    fn choose_quality(&mut self, is_new: bool) {
        let Some(quality) = &mut self.quality else {
            return;
        };
        let qp = quality.next(is_new, self.aimed, Instant::now());
        let set =
            (self.transform.cast::<ICodecAPI>()).and_then(|options| set_quality(&options, qp));
        if set.is_err() && !std::mem::replace(&mut self.noted, true) {
            step(&format!(
                "{}: another quality: {}",
                self.name(),
                answer(&set)
            ));
        }
    }

    /// `None` when it said nothing for too long.
    fn make(&mut self, screen: &ID3D11Texture2D, keyframe: bool) -> Result<Option<EncodedPicture>> {
        let start = Instant::now();
        let is_first = !std::mem::replace(&mut self.has_begun, true);
        if is_first {
            step(&format!("{}: first picture", self.name()));
        }
        let made = self.make_one(screen, keyframe);
        let time = start.elapsed();
        if is_first || time > SLOW || !matches!(made, Ok(Some(_))) {
            let result = match &made {
                Ok(None) => "nothing".into(),
                other => answer(other),
            };
            let time = time.as_secs_f64();
            step(&format!("{}: {result} after {time:.3}", self.name()));
        }
        made
    }

    fn make_one(
        &mut self,
        screen: &ID3D11Texture2D,
        keyframe: bool,
    ) -> Result<Option<EncodedPicture>> {
        unsafe {
            let sample = self.draw(screen)?;
            // The real time, as on the Mac. The limit is for each second, and after a fast movement the encoder has to know that a pause
            // went by. One that keeps to a constant rate counts the pictures instead. So does every card through the relay: it would save
            // up bits while a narrow line lets few pictures through, and make them huge.
            if self.quality.is_some() || self.varies && !self.is_relay {
                self.time = self.time.max(self.began.elapsed().as_nanos() as i64 / 100);
            }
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
                    if start.elapsed() > self.patience {
                        return Ok(false);
                    }
                    std::thread::sleep(Duration::from_micros(300));
                }
                Err(error) => return Err(error),
            }
        }
        Ok(true)
    }

    unsafe fn draw(&self, screen: &ID3D11Texture2D) -> Result<IMFSample> {
        let gpu = &self.gpu;
        let screen = gpu.source(screen, DXGI_FORMAT_B8G8R8A8_UNORM)?;
        unsafe {
            let sample = MFCreateSample()?;
            match &self.planes {
                Planes::Card {
                    texture,
                    luma,
                    chroma,
                } => {
                    gpu.split(&screen, self.turn, luma, chroma, self.size);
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
                    gpu.split(&screen, self.turn, luma, chroma, self.size);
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
                display: None,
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
            // Filler has nothing to show either. Some encoders add it to reach their rate.
            let (is_set, is_key, is_idle) = if codec == "h264" {
                let kind = unit[0] & 0x1F;
                (matches!(kind, 7 | 8), kind == 5, matches!(kind, 9 | 12))
            } else {
                let kind = unit[0] >> 1 & 0x3F;
                (
                    matches!(kind, 32..=34),
                    matches!(kind, 16..=21),
                    matches!(kind, 35 | 38),
                )
            };
            if is_set {
                found.sets.push(unit.to_vec());
            } else if !is_idle {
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

    /// Whatever a card refuses, and whenever, both rates stay the same and the highest is never below the usual one.
    #[test]
    fn a_refused_limit_leaves_the_one_before() {
        let both = [
            CODECAPI_AVEncCommonMaxBitRate,
            CODECAPI_AVEncCommonMeanBitRate,
        ];
        for refused in both {
            // A card may refuse all values, or only some.
            for values in [&[4, 16, 40][..], &[4], &[16], &[40], &[]] {
                let (mut rates, mut taken) = ([40, 40], 40);
                for wanted in [16, 4, 16, 4, 40, 4] {
                    let limited = limit(wanted, Some(taken), |option, value| {
                        if *option == refused && values.contains(&value) {
                            return Err(MF_E_TOPO_CODEC_NOT_FOUND.into());
                        }
                        rates[usize::from(*option == both[1])] = value;
                        assert!(rates[0] >= rates[1], "{rates:?}");
                        Ok(())
                    });
                    if limited.is_ok() {
                        taken = wanted;
                    }
                    assert_eq!(rates, [taken; 2]);
                }
            }
        }
    }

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
        // Filler, in both.
        let filled = [0, 0, 1, 0x41, 9, 0, 0, 1, 0x0C, 0xFF, 0xFF, 0x80];
        assert_eq!(Pieces::of("h264", &filled).data, [0, 0, 0, 2, 0x41, 9]);
        let filled = [0, 0, 1, 0x02, 1, 9, 0, 0, 1, 0x4C, 1, 0xFF, 0xFF, 0x80];
        assert_eq!(Pieces::of("hevc", &filled).data, [0, 0, 0, 3, 2, 1, 9]);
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
