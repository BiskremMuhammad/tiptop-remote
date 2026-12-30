//! The one kind of picture that travels: a plain JPEG that passed [`size`].

use std::{collections::HashSet, io::Cursor};

use jpeg_encoder::{ChromaSubsamplingMethod, ColorType, Encoder};

use super::LARGEST;

pub(super) const LONGEST_SIDE: u32 = 1280;
/// Of a small picture of a display.
pub(crate) const PREVIEW_SIDE: u32 = 480;
pub(crate) const LARGEST_PREVIEW: usize = 32_768;
/// A wallpaper normally isn't bigger than this. One with a lot in it may be.
const USUAL: usize = 200_000;

/// Red, green and blue for each pixel, row by row from the top. sRGB.
#[derive(Clone, PartialEq, Eq)]
pub struct Pixels {
    width: u32,
    height: u32,
    rgb: Vec<u8>,
}

impl Pixels {
    /// `None` when that isn't a picture.
    pub fn new(width: u32, height: u32, rgb: Vec<u8>) -> Option<Self> {
        let count = (width as usize)
            .checked_mul(height as usize)?
            .checked_mul(3)?;
        (count > 0 && rgb.len() == count).then_some(Self { width, height, rgb })
    }

    /// A small picture of one colour.
    pub fn plain(colour: [u8; 3]) -> Self {
        Self {
            width: 16,
            height: 10,
            rgb: colour.repeat(160),
        }
    }

    pub(crate) fn sides(&self) -> (u32, u32) {
        (self.width, self.height)
    }

    pub(crate) fn rgba(&self) -> Vec<u8> {
        let pixels = self.rgb.as_chunks::<3>().0.iter();
        pixels.flat_map(|[r, g, b]| [*r, *g, *b, 255]).collect()
    }

    /// The same picture, no bigger than allowed.
    fn fitted(self) -> Self {
        self.within(LONGEST_SIDE).unwrap_or(self)
    }

    /// Smaller, so that no side is longer than `most`. Each new pixel is the average of what it covers. `None` if it fits already.
    pub(super) fn within(&self, most: u32) -> Option<Self> {
        let longest = self.width.max(self.height);
        if longest <= most {
            return None;
        }
        let scaled = |side: u32| {
            let side = u64::from(side) * u64::from(most);
            ((side + u64::from(longest) / 2) / u64::from(longest)).max(1) as u32
        };
        let (width, height) = (scaled(self.width), scaled(self.height));
        let columns: Vec<_> = (0..width).map(|x| cover(x, self.width, width)).collect();
        let all = u64::from(self.width) * u64::from(self.height);
        let mut rgb = Vec::with_capacity(width as usize * height as usize * 3);
        // Down first, a whole row at a time, and then across. It is a lot quicker than pixel by pixel, and the sums are the same.
        // They fit: no picture is 16 million pixels high.
        let mut line = vec![0u32; self.width as usize * 3];
        for y in 0..height {
            line.fill(0);
            for (row, tall) in cover(y, self.height, height) {
                let tall = tall as u32;
                let old = &self.rgb[row * line.len()..][..line.len()];
                for (sum, colour) in line.iter_mut().zip(old) {
                    *sum += tall * u32::from(*colour);
                }
            }
            // As most of a bar is.
            if line.iter().all(|sum| *sum == 0) {
                rgb.resize(rgb.len() + width as usize * 3, 0);
                continue;
            }
            for across in &columns {
                let mut sum = [0; 3];
                for (column, wide) in across {
                    for (sum, colour) in sum.iter_mut().zip(&line[column * 3..][..3]) {
                        *sum += wide * u64::from(*colour);
                    }
                }
                rgb.extend(sum.map(|sum| ((sum + all / 2) / all) as u8));
            }
        }
        Some(Self { width, height, rgb })
    }
}

/// For drawing it on the picture of a computer.
#[cfg(any(test, feature = "uniffi"))]
impl Pixels {
    /// Width by height.
    pub(super) fn ratio(&self) -> f64 {
        f64::from(self.width) / f64::from(self.height)
    }

    /// The four pixels around a place between 0 and 1 each way.
    #[inline]
    pub(super) fn around(&self, u: f64, v: f64) -> Around {
        let around = |place: f64, side: u32| {
            let last = f64::from(side - 1);
            let place = (place * f64::from(side) - 0.5).clamp(0.0, last);
            let next = (place + 1.0).min(last);
            (place as usize, next as usize, place.fract())
        };
        let (left, right, across) = around(u, self.width);
        let (top, bottom, down) = around(v, self.height);
        let at = |x: usize, y: usize| (y * self.width as usize + x) * 3;
        Around {
            top: [at(left, top), at(right, top)],
            bottom: [at(left, bottom), at(right, bottom)],
            across,
            down,
        }
    }

    /// Their colours mixed, or only the first `N` parts of them.
    #[inline]
    pub(super) fn mixed<const N: usize>(&self, around: &Around) -> [f64; N] {
        let row = |[left, right]: [usize; 2]| -> [f64; N] {
            let (left, right) = (&self.rgb[left..][..N], &self.rgb[right..][..N]);
            std::array::from_fn(|part| {
                let (left, right) = (f64::from(left[part]), f64::from(right[part]));
                left + (right - left) * around.across
            })
        };
        let (top, bottom) = (row(around.top), row(around.bottom));
        std::array::from_fn(|part| top[part] + (bottom[part] - top[part]) * around.down)
    }
}

/// Where four pixels begin, left and right, and how far the place between them is.
#[cfg(any(test, feature = "uniffi"))]
pub(super) struct Around {
    top: [usize; 2],
    bottom: [usize; 2],
    across: f64,
    down: f64,
}

/// Which of `from` old pixels the new one at `place` covers, and how much of each.
fn cover(place: u32, from: u32, to: u32) -> Vec<(usize, u64)> {
    let (place, from, to) = (u64::from(place), u64::from(from), u64::from(to));
    let (start, end) = (place * from, (place + 1) * from);
    (start / to..end.div_ceil(to))
        .map(|old| {
            let share = end.min((old + 1) * to) - start.max(old * to);
            (old as usize, share)
        })
        .collect()
}

/// Only what [`size`] takes, so nothing but the picture is in it: not where a photo was taken, and no colour profile.
#[derive(Clone, PartialEq, Eq)]
pub struct PlainJpeg {
    data: Vec<u8>,
    size: (u32, u32),
}

impl PlainJpeg {
    /// `None` for anything but the plainest JPEG. Nothing is decoded before this.
    pub fn new(data: Vec<u8>) -> Option<Self> {
        let size = size(&data)?;
        Some(Self { data, size })
    }

    /// From pixels, never from somebody's file.
    pub fn from_pixels(pixels: Pixels) -> Option<Self> {
        Self::made(pixels, &[80, 60, 40, 20], USUAL, LARGEST)
    }

    /// The first quality that fits into `usual` bytes, else the last one, if it isn't more than `most`.
    pub(super) fn made(
        pixels: Pixels,
        qualities: &[u8],
        usual: usize,
        most: usize,
    ) -> Option<Self> {
        let pixels = pixels.fitted();
        let (width, height) = (pixels.width as u16, pixels.height as u16);
        let mut best = None;
        for quality in qualities {
            let mut data = vec![];
            let mut encoder = Encoder::new(&mut data, *quality);
            encoder.set_chroma_subsampling_method(ChromaSubsamplingMethod::Average);
            encoder
                .encode(&pixels.rgb, width, height, ColorType::Rgb)
                .ok()?;
            let is_enough = data.len() <= usual;
            best = Self::new(data).or(best);
            if is_enough {
                break;
            }
        }
        best.filter(|made| made.data.len() <= most)
    }

    /// A small picture of a display, smaller and plainer until it is at most `most` bytes. `None`: it doesn't get that small.
    pub(crate) fn preview(pixels: &Pixels, most: usize) -> Option<Self> {
        [PREVIEW_SIDE, 320, 200, 120].into_iter().find_map(|side| {
            let small = pixels.within(side);
            Self::made(small.unwrap_or(pixels.clone()), &[75, 55, 35], most, most)
        })
    }

    /// The pixels of one that came from another computer. `None` for everything that breaks the rules for small pictures.
    pub(crate) fn preview_pixels(data: &[u8]) -> Option<Pixels> {
        if data.len() > LARGEST_PREVIEW {
            return None;
        }
        let (width, height) = size(data)?;
        let is_small = width.max(height) <= PREVIEW_SIDE;
        is_small.then(|| decoded(data, (width, height), PREVIEW_SIDE))?
    }

    pub fn data(&self) -> &[u8] {
        &self.data
    }

    /// Width and height.
    pub fn size(&self) -> (u32, u32) {
        self.size
    }

    /// Steps 4 and 5 under "Wallpaper" in `PROTOCOL.md`: decoded, and a new picture made of the pixels. Only after its
    /// fingerprint was written down.
    pub(super) fn remade(&self) -> Option<Self> {
        Self::from_pixels(self.pixels()?)
    }

    pub(crate) fn pixels(&self) -> Option<Pixels> {
        decoded(&self.data, self.size, LONGEST_SIDE)
    }
}

/// Only with the `size` that was read before, and only as much memory as a picture takes whose sides are both `longest`.
fn decoded(data: &[u8], size: (u32, u32), longest: u32) -> Option<Pixels> {
    let mut decoder = jpeg_decoder::Decoder::new(Cursor::new(data));
    decoder.set_max_decoding_buffer_size((longest * longest * 3) as usize);
    let pixels = decoder.decode().ok()?;
    let info = decoder.info()?;
    let (width, height) = (u32::from(info.width), u32::from(info.height));
    if (width, height) != size {
        return None;
    }
    let rgb = match info.pixel_format {
        jpeg_decoder::PixelFormat::RGB24 => pixels,
        jpeg_decoder::PixelFormat::L8 => pixels.into_iter().flat_map(|grey| [grey; 3]).collect(),
        _ => return None,
    };
    Pixels::new(width, height, rgb)
}

/// Width and height of a plain JPEG.
fn size(data: &[u8]) -> Option<(u32, u32)> {
    if data.len() > LARGEST {
        return None;
    }
    let mut reader = Reader::default();
    let mut rest = data.strip_prefix(&[0xFF, 0xD8])?;
    let mut is_first = true;
    loop {
        let [0xFF, kind, high, low, after @ ..] = rest else {
            return None;
        };
        let length = usize::from(u16::from_be_bytes([*high, *low]));
        let (body, after) = after.split_at_checked(length.checked_sub(2)?)?;
        rest = after;
        match kind {
            0xE0 if is_first => {
                let fits = body.len() == 14 && body.starts_with(b"JFIF\0") && body[12..] == [0, 0];
                fits.then_some(())?;
            }
            0xDB => reader.quantisation(body)?,
            0xC4 => reader.huffman(body)?,
            0xC0 => reader.frame(body)?,
            0xDD => {
                let body: [u8; 2] = body.try_into().ok()?;
                reader.restarts = body != [0, 0];
            }
            0xDA => {
                let frame = reader.frame.as_ref()?;
                let fits =
                    reader.scan_fits(body, &frame.components) && ends_well(rest, reader.restarts);
                return fits.then_some((frame.width, frame.height));
            }
            _ => return None,
        }
        is_first = false;
    }
}

/// What the segments said so far. Each reader gives `None` when one isn't plain.
#[derive(Default)]
struct Reader {
    quantisation: HashSet<u8>,
    huffman: HashSet<u8>,
    frame: Option<Frame>,
    restarts: bool,
}

struct Frame {
    width: u32,
    height: u32,
    /// Id, and number of the quantisation table.
    components: Vec<(u8, u8)>,
}

impl Reader {
    fn quantisation(&mut self, body: &[u8]) -> Option<()> {
        let (tables, rest) = body.as_chunks::<65>();
        if tables.is_empty() || !rest.is_empty() {
            return None;
        }
        for table in tables {
            if table[0] > 3 {
                return None;
            }
            self.quantisation.insert(table[0]);
        }
        Some(())
    }

    fn huffman(&mut self, mut rest: &[u8]) -> Option<()> {
        if rest.is_empty() {
            return None;
        }
        while let Some((name, after)) = rest.split_first() {
            let (counts, after) = after.split_first_chunk::<16>()?;
            let mut codes = 0u32;
            for (index, count) in counts.iter().enumerate() {
                codes = codes * 2 + u32::from(*count);
                if codes > 2 << index {
                    return None;
                }
            }
            let total = counts.iter().copied().map(usize::from).sum();
            let (values, after) = after.split_at_checked(total)?;
            let is_good = match name {
                0x00 | 0x01 => total <= 12 && values.iter().all(|value| *value <= 11),
                0x10 | 0x11 => {
                    let is_good =
                        |value: &u8| matches!(value, 0 | 0xF0) || (1..=10).contains(&(value & 15));
                    total <= 162 && values.iter().all(is_good)
                }
                _ => false,
            };
            if total == 0 || !is_good {
                return None;
            }
            self.huffman.insert(*name);
            rest = after;
        }
        Some(())
    }

    fn frame(&mut self, body: &[u8]) -> Option<()> {
        let [8, high, low, wide, narrow, count, rest @ ..] = body else {
            return None;
        };
        let side = |high: &u8, low: &u8| {
            let side = u32::from(u16::from_be_bytes([*high, *low]));
            (1..=LONGEST_SIDE).contains(&side).then_some(side)
        };
        let (height, width) = (side(high, low)?, side(wide, narrow)?);
        if self.frame.is_some() || !matches!(count, 1 | 3) || rest.len() != 3 * usize::from(*count)
        {
            return None;
        }
        let mut components: Vec<(u8, u8)> = vec![];
        for &[id, sampling, table] in rest.as_chunks().0 {
            let is_plain = match components.is_empty() {
                true => matches!(sampling, 0x11 | 0x12 | 0x21 | 0x22),
                false => sampling == 0x11,
            };
            if !is_plain || table > 3 || components.iter().any(|known| known.0 == id) {
                return None;
            }
            components.push((id, table));
        }
        self.frame = Some(Frame {
            width,
            height,
            components,
        });
        Some(())
    }

    /// The header of the picture itself: every component, in the same order, with tables that are there.
    fn scan_fits(&self, body: &[u8], components: &[(u8, u8)]) -> bool {
        let Some((count, rest)) = body.split_first() else {
            return false;
        };
        let Some((named, [0, 63, 0])) = rest.split_last_chunk::<3>() else {
            return false;
        };
        let is_there = |([own, tables], (id, table)): (&[u8; 2], &(u8, u8))| {
            own == id
                && self.quantisation.contains(table)
                && tables >> 4 <= 1
                && tables & 15 <= 1
                && self.huffman.contains(&(tables >> 4))
                && self.huffman.contains(&(0x10 | tables & 15))
        };
        usize::from(*count) == components.len()
            && named.len() == 2 * components.len()
            && named.as_chunks().0.iter().zip(components).all(is_there)
    }
}

/// From the first byte of the picture itself to EOI, which has to be the end of the file.
fn ends_well(data: &[u8], restarts: bool) -> bool {
    let (mut next, mut restart) = (0, 0);
    while let [byte, after, ..] = data[next..] {
        if byte != 0xFF {
            next += 1;
            continue;
        }
        match after {
            0x00 => {}
            after if restarts && after == 0xD0 + restart => restart = (restart + 1) % 8,
            0xD9 => return next > 0 && next + 2 == data.len(),
            _ => return false,
        }
        next += 2;
    }
    false
}

#[cfg(test)]
pub(super) mod tests {
    use base64::{Engine, engine::general_purpose::STANDARD};
    use serde::Deserialize;

    use super::*;

    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    pub struct Vectors {
        pub good: Vec<Example>,
        pub refused: Vec<Example>,
        pub good_signs: Vec<Example>,
        pub refused_signs: Vec<Example>,
    }

    #[derive(Deserialize)]
    pub struct Example {
        pub name: String,
        file: String,
        fingerprint: Option<String>,
        pub width: Option<u32>,
        pub height: Option<u32>,
        pub sign: Option<u32>,
    }

    impl Example {
        pub fn file(&self) -> Vec<u8> {
            STANDARD.decode(&self.file).unwrap()
        }
        pub fn fingerprint(&self) -> Option<Vec<u8>> {
            (self.fingerprint.as_ref()).map(|text| STANDARD.decode(text).unwrap())
        }
    }

    pub fn vectors() -> Vectors {
        let text = include_str!("../../../protocol/vectors/wallpaper-v1.json");
        serde_json::from_str(text).unwrap()
    }

    /// With a lot in it, so that it doesn't shrink to nothing.
    pub fn painted(width: u32, height: u32) -> Pixels {
        let mut state = 1u32;
        let mut noise = || {
            state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (state >> 24) as u8
        };
        let rgb = (0..width * height * 3).map(|_| noise()).collect();
        Pixels::new(width, height, rgb).unwrap()
    }

    #[test]
    fn the_reader_takes_and_refuses_the_same_files_as_everywhere() {
        let vectors = vectors();
        assert!(vectors.good.len() >= 9 && vectors.refused.len() >= 57);
        for example in vectors.good {
            let size = PlainJpeg::new(example.file()).map(|file| file.size());
            let expected = example.width.zip(example.height);
            assert_eq!(size, expected, "{}", example.name);
        }
        for example in vectors.refused {
            assert!(PlainJpeg::new(example.file()).is_none(), "{}", example.name);
        }
    }

    /// Whatever is cut off or changed: it never panics, and what is refused stays refused.
    #[test]
    fn damaged_files_are_only_refused() {
        for example in vectors().good {
            let file = example.file();
            for end in 0..file.len() {
                assert!(size(&file[..end]).is_none(), "{} to {end}", example.name);
            }
            for place in 0..file.len() {
                let mut file = file.clone();
                file[place] ^= 1 << (place % 8);
                if let Some(file) = PlainJpeg::new(file) {
                    // Decoding may fail, and may give another picture, but always of this size.
                    let remade = file.remade();
                    assert!(remade.is_none_or(|remade| remade.size == file.size));
                }
            }
        }
    }

    #[test]
    fn what_was_checked_can_be_drawn_and_what_we_make_passes_the_check() {
        for example in vectors().good {
            let file = PlainJpeg::new(example.file()).unwrap();
            let remade = file.remade().expect(&example.name);
            assert_eq!(remade.size, file.size, "{}", example.name);
        }
    }

    #[test]
    fn a_big_picture_becomes_a_small_one_and_keeps_its_colours() {
        // Left half red, right half blue.
        let (width, height) = (3000, 1000);
        let row = [[250, 10, 20].repeat(1500), [10, 20, 250].repeat(1500)].concat();
        let made =
            PlainJpeg::from_pixels(Pixels::new(width, height, row.repeat(1000)).unwrap()).unwrap();
        assert_eq!(made.size, (1280, 427));
        assert!(made.data.len() < 20_000);
        let pixels = jpeg_decoder::Decoder::new(Cursor::new(&made.data))
            .decode()
            .unwrap();
        for (column, colour) in [(100, [250, 10, 20]), (1200, [10, 20, 250])] {
            let at = (200 * 1280 + column) * 3;
            for (found, wanted) in pixels[at..at + 3].iter().zip(colour) {
                assert!(found.abs_diff(wanted) < 8, "{:?}", &pixels[at..at + 3]);
            }
        }
        // The worst there can be still goes.
        let noise = PlainJpeg::from_pixels(painted(1280, 1280)).unwrap();
        assert!(noise.data.len() > USUAL && noise.data.len() <= LARGEST);
        assert!(noise.remade().is_some(), "enough memory for the largest");
        let long = PlainJpeg::from_pixels(painted(5000, 1)).unwrap();
        assert_eq!(long.size, (1280, 1));
        assert_eq!(
            PlainJpeg::from_pixels(Pixels::plain([1, 2, 3]))
                .unwrap()
                .size,
            (16, 10)
        );
        assert!(Pixels::new(0, 5, vec![]).is_none() && Pixels::new(1, 1, vec![0; 4]).is_none());
        assert!(Pixels::new(u32::MAX, u32::MAX, vec![]).is_none());
    }
}
