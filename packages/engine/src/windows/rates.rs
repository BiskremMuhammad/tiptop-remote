//! How many bytes the encoders need for a page of text, and how well it can be read. For `measure.rs`, never in a release.
//! The page is made up here, in memory: it is never on the screen, and nothing of the screen gets into it. So its video is kept beside
//! the program, to be compared with the page elsewhere: not every PC can decode HEVC.

use std::{
    fs::File,
    io::Write,
    path::Path,
    sync::{
        Arc,
        atomic::{AtomicU32, Ordering::Relaxed},
    },
    thread,
    time::{Duration, Instant},
};

use windows::{
    Win32::{
        Foundation::COLORREF,
        Graphics::{Direct3D11::*, Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM, Gdi::*},
        Media::MediaFoundation::*,
        System::Variant::VARIANT,
    },
    core::{HSTRING, Result, w},
};

use super::{
    encode::{FIRST_PATIENCE, Running, Screenshot, takes_mode},
    gpu::Gpu,
    measure::{answer, left, note, take_raw},
};
use crate::{
    H264, HEVC,
    changeover::Running as _,
    video::{MOST_BITS, RELAY_BITS},
};

const SIZE: (u32, u32) = (2560, 1440);
/// How far the page scrolls in all, and with each picture.
const FAR: i32 = 1200;
const STEP: i32 = 24;
const PICTURE: Duration = Duration::from_micros(16_667);
/// Like `video.rs`.
const STILL: Duration = Duration::from_millis(100);
const REPEATS: u32 = 90;
/// From the start of the program. The openings after it need the rest.
const LAST: Duration = Duration::from_secs(420);

/// The ways to share out the bits, tried in this order. The number is the quality of the last two.
const AS_THE_APP: u32 = 0;
const CONSTANT: u32 = 1;
/// Like the app, but each picture says when it was really made. The app counts 1/60 s for each, also after a pause.
const CLOCK: u32 = 2;
const WAYS: [u32; 5] = [AS_THE_APP, CLOCK, CONSTANT, 70, 85];
static WAY: AtomicU32 = AtomicU32::new(AS_THE_APP);

pub fn uses_clock() -> bool {
    WAY.load(Relaxed) == CLOCK
}

/// Another way than the app's, if one is tried. The answer: whether its pictures are small when little changes.
pub fn other_way(options: &ICodecAPI) -> Option<bool> {
    let mode = |mode: eAVEncCommonRateControlMode| takes_mode(options, mode.0 as u32);
    match WAY.load(Relaxed) {
        AS_THE_APP | CLOCK => None,
        CONSTANT => {
            note(&format!(
                "constant rate taken: {}",
                mode(eAVEncCommonRateControlMode_CBR)
            ));
            Some(false)
        }
        quality => {
            let taken = mode(eAVEncCommonRateControlMode_Quality);
            let value = VARIANT::from(quality);
            let set = unsafe { options.SetValue(&CODECAPI_AVEncCommonQuality, &value) };
            note(&format!(
                "quality taken: {taken}, {quality}: {}",
                answer(&set)
            ));
            Some(true)
        }
    }
}

/// What an encoder's stream is made of, in bytes.
#[derive(Default, Clone, Copy, Debug, PartialEq)]
pub struct Bytes {
    pub picture: usize,
    pub filler: usize,
    /// Behind a slice: plain ones, and those written as `00 00 03`.
    pub zeros: usize,
    /// Parameter sets, notes and start codes.
    pub rest: usize,
}

pub fn count(codec: &str, stream: &[u8]) -> Bytes {
    let mut found = Bytes::default();
    let mut starts = Vec::new();
    let mut i = 0;
    while i + 3 <= stream.len() {
        if stream[i..i + 3] == [0, 0, 1] {
            starts.push(i + 3);
            i += 3;
        } else {
            i += 1;
        }
    }
    let ends = starts.iter().skip(1).map(|start| start - 3);
    for (start, end) in starts.iter().zip(ends.chain([stream.len()])) {
        let unit = &stream[*start..end];
        let Some(first) = unit.first() else { continue };
        let (is_picture, is_filler) = if codec == H264 {
            (matches!(first & 0x1F, 1..=5), first & 0x1F == 12)
        } else {
            (first >> 1 & 0x3F < 32, first >> 1 & 0x3F == 38)
        };
        if is_filler {
            found.filler += unit.len();
        } else if is_picture {
            let mut real = unit;
            while let Some(shorter) = real.strip_suffix(&[0, 0, 3]).or(real.strip_suffix(&[0])) {
                real = shorter;
            }
            found.picture += real.len();
            found.zeros += unit.len() - real.len();
        }
    }
    found.rest = stream.len() - found.picture - found.filler - found.zeros;
    found
}

/// Small text, dark on light and light on dark, longer than the screen.
pub struct Page {
    pub paper: HDC,
    picture: HBITMAP,
    dots: *mut u8,
}

impl Page {
    pub fn new() -> Result<Self> {
        const WORDS: [&str; 24] = [
            "river",
            "table",
            "seven",
            "quiet",
            "window",
            "lamp",
            "Minimum",
            "illicit",
            "garden",
            "0.75",
            "copper",
            "(rows)",
            "8,192",
            "paper",
            "violin",
            "WAVE",
            "small",
            "harbour",
            "if (a != b)",
            "north",
            "jelly",
            "{ x: 1 }",
            "again",
            "Qy",
        ];
        const LINE: i32 = 20;
        let (width, height) = (SIZE.0 as i32, SIZE.1 as i32 + FAR);
        unsafe {
            let paper = CreateCompatibleDC(None);
            let how = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: width,
                    // From the top down.
                    biHeight: -height,
                    biPlanes: 1,
                    biBitCount: 32,
                    ..Default::default()
                },
                ..Default::default()
            };
            let mut dots = std::ptr::null_mut();
            let picture = CreateDIBSection(Some(paper), &how, DIB_RGB_COLORS, &mut dots, None, 0)?;
            SelectObject(paper, picture.into());
            // Ends with the program, like the brushes.
            let font = CreateFontW(
                -12,
                0,
                0,
                0,
                FW_NORMAL.0 as i32,
                0,
                0,
                0,
                DEFAULT_CHARSET,
                OUT_DEFAULT_PRECIS,
                CLIP_DEFAULT_PRECIS,
                CLEARTYPE_QUALITY,
                0,
                w!("Segoe UI"),
            );
            SelectObject(paper, font.into());
            SetBkMode(paper, TRANSPARENT);
            let half = width / 2;
            for (left, back) in [(0, 0xFF_FF_FF), (half, 0x20_20_20)] {
                let all = windows::Win32::Foundation::RECT {
                    left,
                    top: 0,
                    right: left + half,
                    bottom: height,
                };
                FillRect(paper, &all, CreateSolidBrush(COLORREF(back)));
            }
            // Always the same page, without two lines alike.
            let mut chance = 7u32;
            for line in 0..height / LINE {
                for (left, colours) in [
                    (8, [0x10_10_10, 0xB0_40_10]),
                    (half + 8, [0xE0_E0_E0, 0x60_C0_F0]),
                ] {
                    let mut text = format!("{line:03} ");
                    while text.len() < 190 {
                        chance = chance.wrapping_mul(1_103_515_245).wrapping_add(12_345);
                        text.push_str(WORDS[(chance >> 16) as usize % WORDS.len()]);
                        text.push(' ');
                    }
                    SetTextColor(paper, COLORREF(colours[usize::from(line % 5 == 0)]));
                    let _ = TextOutW(paper, left, line * LINE + 2, &HSTRING::from(text));
                }
            }
            let _ = GdiFlush();
            Ok(Self {
                paper,
                picture,
                dots: dots.cast(),
            })
        }
    }

    fn row(&self, y: i32) -> *const u8 {
        unsafe { self.dots.add(y as usize * SIZE.0 as usize * 4) }
    }

    fn save(&self, file: &Path) -> std::io::Result<()> {
        let length = SIZE.0 as usize * 4 * (SIZE.1 as usize + FAR as usize);
        File::create(file)?.write_all(unsafe { std::slice::from_raw_parts(self.dots, length) })
    }
}

impl Drop for Page {
    fn drop(&mut self) {
        unsafe {
            let _ = DeleteDC(self.paper);
            let _ = DeleteObject(self.picture.into());
        }
    }
}

/// Where the page is after so many rows: down and up again.
pub fn scrolled(rows: i32) -> i32 {
    let far = rows % (2 * FAR);
    far.min(2 * FAR - far)
}

#[derive(Clone, Copy)]
enum Scene {
    /// A grey square slides over the page.
    Square,
    Scroll,
    Cursor,
    Still,
}

/// What happens on the page before it stands still.
#[derive(Clone, Copy, Debug)]
enum Move {
    /// All of it, so many rows with each picture.
    Scroll(i32),
    /// Only a small box of text, on a page that is sharp already.
    Box,
    /// All of it at once, from a page that is sharp already.
    Jump,
}

/// Where the box is, and its size.
const BOX: (u32, u32, u32, u32) = (400, 300, 320, 200);

struct Try<'a> {
    gpu: &'a Gpu,
    page: &'a Page,
    screen: Screenshot,
    running: Running,
    codec: &'static str,
    name: String,
}

struct Made {
    bytes: Bytes,
    all: usize,
    time: Duration,
    is_whole: bool,
}

impl Try<'_> {
    fn paint(&self, y: i32, square: Option<(u32, u32, u32, u32, u32)>) {
        let to = &self.screen.texture;
        unsafe {
            let from = self.page.row(y).cast();
            (self.gpu.context).UpdateSubresource(to, 0, None, from, SIZE.0 * 4, 0);
            if let Some((left, top, width, height, colour)) = square {
                let dots = vec![colour; (width * height) as usize];
                let room = D3D11_BOX {
                    left,
                    top,
                    front: 0,
                    right: left + width,
                    bottom: top + height,
                    back: 1,
                };
                let from = dots.as_ptr().cast();
                (self.gpu.context).UpdateSubresource(to, 0, Some(&room), from, width * 4, 0);
            }
        }
    }

    /// The answer: the first row of the page that is in the box, or on the whole screen.
    fn make_move(&self, how: Move, round: i32, i: i32) -> i32 {
        match how {
            Move::Scroll(step) => {
                // Each round ends somewhere else.
                let y = scrolled((round * 37 + 5) * STEP + i * step);
                self.paint(y, None);
                y
            }
            Move::Jump => {
                let y = 700 - round % 3 * 220;
                self.paint(y, None);
                y
            }
            Move::Box => {
                let y = scrolled(400 + i * 8);
                self.paint(0, None);
                let (left, top, width, height) = BOX;
                let room = D3D11_BOX {
                    left,
                    top,
                    front: 0,
                    right: left + width,
                    bottom: top + height,
                    back: 1,
                };
                let (to, from) = (&self.screen.texture, self.page.row(y).cast());
                let context = &self.gpu.context;
                unsafe { context.UpdateSubresource(to, 0, Some(&room), from, SIZE.0 * 4, 0) };
                y
            }
        }
    }

    fn encode(&mut self, bits: u32, whole: bool, keep: Option<&mut File>) -> Option<Made> {
        let start = Instant::now();
        self.running.aim(bits);
        let made = self.running.encode(&self.screen, whole);
        let time = start.elapsed();
        let raw = take_raw();
        let made = made?;
        let bytes = count(self.codec, &raw);
        if let Some(file) = keep {
            if made.is_keyframe {
                let _ = file.write_all(&made.config.annex_b());
            }
            let _ = file.write_all(&raw);
        }
        Some(Made {
            bytes,
            all: raw.len(),
            time,
            is_whole: made.is_keyframe,
        })
    }

    fn scene(&mut self, name: &str, scene: Scene, bits: u32) {
        let (pictures, every) = match scene {
            Scene::Cursor => (12, 6 * PICTURE),
            Scene::Still => (60, PICTURE),
            _ => (120, PICTURE),
        };
        let mut made = Vec::new();
        let start = Instant::now();
        for i in 0..pictures {
            match scene {
                Scene::Square => self.paint(0, Some((100 + i, 100, 200, 200, 0xFF80_8080))),
                Scene::Scroll => self.paint(scrolled(i as i32 * STEP), None),
                Scene::Cursor => {
                    self.paint(0, (i % 2 == 0).then_some((300, 402, 2, 16, 0xFF00_0000)));
                }
                Scene::Still => self.paint(0, None),
            }
            made.push(self.encode(bits, false, None));
            thread::sleep((start + every * (i + 1)).saturating_duration_since(Instant::now()));
        }
        // The first one also has to bring what was there before.
        self.tell(name, bits, &made[1..], start.elapsed());
    }

    fn tell(&self, name: &str, bits: u32, made: &[Option<Made>], time: Duration) {
        let good: Vec<_> = made.iter().flatten().collect();
        if good.is_empty() {
            return note(&format!("RESULT: {}, {name}: NO pictures", self.name));
        }
        let middle = |mut all: Vec<f64>| {
            all.sort_by(f64::total_cmp);
            (all[all.len() / 2], all[all.len() - 1])
        };
        let (half, most) = middle(good.iter().map(|it| it.all as f64).collect());
        let (usual, longest) = middle(
            good.iter()
                .map(|it| it.time.as_secs_f64() * 1000.0)
                .collect(),
        );
        let sum = |part: fn(&Bytes) -> usize| {
            good.iter().map(|it| part(&it.bytes)).sum::<usize>() / good.len()
        };
        note(&format!(
            "RESULT: {}, {name} at {} Mbit/s: {} of {} pictures in {:.1} s, bytes: middle {half:.0}, most {most:.0}; each on average: picture {}, filler {}, zeros {}, rest {}; {usual:.1} ms, longest {longest:.1} ms; whole ones {}",
            self.name,
            bits / 1_000_000,
            good.len(),
            made.len(),
            time.as_secs_f64(),
            sum(|it| it.picture),
            sum(|it| it.filler),
            sum(|it| it.zeros),
            sum(|it| it.rest),
            good.iter().filter(|it| it.is_whole).count()
        ));
    }

    /// The page scrolls and stops. Then the same picture comes again and again, at the higher limit.
    fn stops(&mut self, bits: u32, moves: &[Move], file: &mut File, kept: &mut u32) {
        for (round, how) in (0..).zip(moves) {
            if !matches!(how, Move::Scroll(_)) {
                self.paint(0, None);
                // Until nothing is left to make better.
                let mut small = 0;
                for _ in 0..200 {
                    let one = self.encode(MOST_BITS, *kept == 0, Some(file));
                    *kept += u32::from(one.is_some());
                    let is_small = one.is_some_and(|it| it.all < 2500);
                    small = if is_small { small + 1 } else { 0 };
                    if small == 20 {
                        break;
                    }
                    thread::sleep(PICTURE);
                }
            }
            let mut y = 0;
            let pictures = if matches!(how, Move::Jump) { 1 } else { 60 };
            let mut made = Vec::new();
            let start = Instant::now();
            for i in 0..pictures {
                y = self.make_move(*how, round, i as i32);
                let one = self.encode(bits, *kept == 0, Some(file));
                *kept += u32::from(one.is_some());
                made.push(one);
                thread::sleep(
                    (start + PICTURE * (i + 1)).saturating_duration_since(Instant::now()),
                );
            }
            self.tell("scrolling before it stops", bits, &made, start.elapsed());
            let (name, limit) = (self.name.clone(), bits / 1_000_000);
            let sizes: Vec<_> = made.iter().flatten().map(|it| it.all).collect();
            note(&format!(
                "ROUND: {name}, at {limit} round {round}, {how:?}: the last ten {:?}",
                &sizes[sizes.len().saturating_sub(10)..]
            ));
            note(&format!(
                "SHARP: {name}, at {limit} round {round} {how:?}: picture {} is the last that scrolled, page from row {y}",
                *kept - 1
            ));
            thread::sleep(STILL);
            let (mut made, start) = (Vec::new(), Instant::now());
            for i in 0..REPEATS {
                let one = self.encode(MOST_BITS, false, Some(file));
                *kept += u32::from(one.is_some());
                made.push(one);
                thread::sleep(
                    (start + PICTURE * (i + 1)).saturating_duration_since(Instant::now()),
                );
                if matches!(i + 1, 10 | 20 | 40) {
                    note(&format!(
                        "SHARP: {name}, at {limit} round {round} {how:?}: picture {} is the last after {}, page from row {y}",
                        *kept - 1,
                        i + 1
                    ));
                }
            }
            let begin: Vec<_> = (made.iter().take(6))
                .map(|one| {
                    one.as_ref().map_or("none".into(), |it| {
                        let time = it.time.as_secs_f64() * 1000.0;
                        format!("{} in {time:.1} ms, whole {}", it.all, it.is_whole)
                    })
                })
                .collect();
            note(&format!(
                "the first after the change of rate: {}",
                begin.join("; ")
            ));
            self.tell("the same picture again", MOST_BITS, &made, start.elapsed());
            note(&format!(
                "SHARP: {name}, at {limit} round {round} {how:?}: picture {} is the last repeat, page from row {y}",
                *kept - 1
            ));
        }
    }
}

pub fn compare(folder: &Path) -> Result<()> {
    super::start_media()?;
    let gpu = Arc::new(Gpu::new(None)?);
    let page = Page::new()?;
    if let Err(error) = page.save(&folder.join("page.bgra")) {
        note(&format!("couldn't keep the page: {:?}", error.kind()));
    }
    for way in WAYS {
        WAY.store(way, Relaxed);
        for (codec, on_card) in [(HEVC, true), (H264, true), (H264, false)] {
            let name = format!(
                "{codec}-{}-{}",
                if on_card { "card" } else { "windows" },
                match way {
                    AS_THE_APP => "app".into(),
                    CLOCK => "clock".into(),
                    CONSTANT => "constant".into(),
                    quality => format!("quality{quality}"),
                }
            );
            // Known from GitHub's machine, and the card's need the time.
            if way >= CONSTANT && !on_card {
                continue;
            }
            if left(LAST).is_zero() {
                note(&format!("{name}: left out, no time"));
                continue;
            }
            note(&format!("--- {name}"));
            let running = match Running::new(&gpu, codec, SIZE, on_card) {
                Ok(running) => running,
                Err(error) => {
                    note(&format!(
                        "RESULT: {name}: doesn't start: {:08X}",
                        error.code().0
                    ));
                    continue;
                }
            };
            let kind = DXGI_FORMAT_B8G8R8A8_UNORM;
            let mut own = Try {
                gpu: &gpu,
                page: &page,
                screen: Screenshot {
                    texture: gpu.texture(SIZE, kind, D3D11_BIND_SHADER_RESOURCE)?,
                    size: SIZE,
                    pool: Arc::default(),
                },
                running,
                codec,
                name,
            };
            own.running.patience = FIRST_PATIENCE;
            own.paint(0, None);
            for i in 0..10 {
                own.encode(MOST_BITS, i == 0, None);
            }
            note(&format!("its rate follows: {}", own.running.adapts()));
            for bits in [MOST_BITS, RELAY_BITS] {
                if way == AS_THE_APP {
                    own.scene("a small window slides", Scene::Square, bits);
                    own.scene("scrolling", Scene::Scroll, bits);
                    own.scene("a cursor blinks", Scene::Cursor, bits);
                    own.scene("still", Scene::Still, bits);
                }
            }
            let end = if codec == H264 { "h264" } else { "h265" };
            match File::create(folder.join(format!("{}.{end}", own.name))) {
                Ok(mut file) => {
                    let mut kept = 0;
                    // Also slowly, where each picture needs less.
                    use Move::{Box, Jump, Scroll};
                    let moves: &[Move] = match way {
                        AS_THE_APP | CLOCK => &[
                            Scroll(STEP),
                            Scroll(STEP),
                            Scroll(STEP),
                            Scroll(60),
                            Box,
                            Box,
                            Box,
                            Jump,
                            Jump,
                            Jump,
                        ],
                        _ => &[Scroll(STEP)],
                    };
                    own.stops(MOST_BITS, moves, &mut file, &mut kept);
                    own.stops(RELAY_BITS, moves, &mut file, &mut kept);
                }
                Err(error) => note(&format!("couldn't keep the video: {:?}", error.kind())),
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn filler_and_zeros_are_told_apart() {
        let stream = [
            0, 0, 0, 1, 0x67, 9, 0, 0, 1, 0x41, 5, 6, 0, 0, 3, 0, 0, 3, 0, 0, 0, 1, 0x0C, 0xFF,
            0xFF, 0x80,
        ];
        let found = count(H264, &stream);
        assert_eq!((found.picture, found.filler, found.zeros), (3, 4, 7));
        assert_eq!(found.rest, stream.len() - 14);
        let stream = [0, 0, 1, 0x02, 1, 9, 0, 0, 1, 0x4C, 1, 0xFF, 0x80];
        let found = count(HEVC, &stream);
        assert_eq!((found.picture, found.filler, found.zeros), (3, 4, 0));
    }

    #[test]
    fn the_page_stays_inside() {
        assert!((0..9000).all(|i| (0..=FAR).contains(&scrolled(i))));
    }
}
