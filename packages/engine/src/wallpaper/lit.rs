//! What is on the screen in a device's picture. The pictures come with black screens, and a file next to them says where those
//! are. The light is added to what is there, as a real screen does it, so the reflections on the glass stay.

use super::{Pixels, guarded};

/// One screen in a picture.
#[derive(Debug, Clone, PartialEq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct ScreenPlace {
    /// Width and corner radius, when its height is 1.
    pub ratio: f32,
    pub corner: f32,
    /// x and y as parts of the picture: top, then bottom, from left to right. Four points, or more on a bent screen.
    pub points: Vec<f32>,
}

/// What the system of a computer always shows, such as its dock. It lies over a whole screen and is empty everywhere else.
pub struct Bar {
    /// Already dimmed by how much it covers.
    colour: Pixels,
    /// How much of what is below it hides, the same in all three parts.
    cover: Pixels,
}

impl Bar {
    /// `rgba`: red, green, blue and opacity for each pixel. `None` when that isn't a picture.
    pub fn new(width: u32, height: u32, rgba: &[u8]) -> Option<Self> {
        let (pixels, rest) = rgba.as_chunks::<4>();
        if !rest.is_empty() {
            return None;
        }
        let dimmed = |colour: u8, cover: u8| (u16::from(colour) * u16::from(cover) + 127) / 255;
        let colour = pixels.iter().flat_map(|[red, green, blue, cover]| {
            [red, green, blue].map(|colour| dimmed(*colour, *cover) as u8)
        });
        let cover = pixels.iter().flat_map(|pixel| [pixel[3]; 3]);
        Some(Self {
            colour: Pixels::new(width, height, colour.collect())?,
            cover: Pixels::new(width, height, cover.collect())?,
        })
    }

    /// `None` if it is small enough already.
    fn within(&self, most: u32) -> Option<Self> {
        Some(Self {
            colour: self.colour.within(most)?,
            cover: self.cover.within(most)?,
        })
    }

    #[inline]
    fn over(&self, below: [f64; 3], u: f64, v: f64) -> [f64; 3] {
        let around = self.cover.around(u, v);
        let [cover] = self.cover.mixed(&around);
        // Most of it is empty.
        if cover == 0.0 {
            return below;
        }
        let colour: [f64; 3] = self.colour.mixed(&around);
        std::array::from_fn(|part| colour[part] + below[part] * (1.0 - cover / 255.0))
    }
}

/// Behind glass, no screen is as bright as its picture.
const BRIGHTNESS: f64 = 0.94;
/// Looks at so many places in each pixel, across and down.
const SAMPLES: usize = 3;
/// The ones in the corners of the pixel.
const OUTERMOST: [usize; 4] = [
    0,
    SAMPLES - 1,
    SAMPLES * (SAMPLES - 1),
    SAMPLES * SAMPLES - 1,
];

type Point = (f64, f64);

/// Without a `wallpaper` a screen looks switched off, and has no bar either. `bars`: one for each screen, or `None` where
/// none belongs. `picture`: blue, green, red and opacity, dimmed by the opacity.
pub fn light(
    picture: &mut [u8],
    size: (usize, usize),
    screens: &[ScreenPlace],
    wallpaper: Option<&Pixels>,
    bars: &[Option<&Bar>],
) {
    let (width, height) = size;
    if picture.len() != width * height * 4 {
        return;
    }
    for (number, screen) in screens.iter().enumerate() {
        let points: Vec<Point> = (screen.points.as_chunks::<2>().0.iter())
            .map(|[x, y]| (f64::from(*x) * width as f64, f64::from(*y) * height as f64))
            .collect();
        let (left, right) = ends(points.iter().map(|point| point.0), width);
        let (top, bottom) = ends(points.iter().map(|point| point.1), height);
        let is_whole = points.len() >= 4 && points.len().is_multiple_of(2);
        let has_ratio = screen.ratio > 0.0;
        if !is_whole || left == right || top == bottom || !has_ratio {
            continue;
        }
        // Twice as many as there is room for: enough to stay sharp, and few enough not to flicker while it turns. A picture
        // of another shape is bigger than the screen, because it fills it.
        let most = |ratio: f64| {
            let wide = ((right - left) as f64).max((bottom - top) as f64 * ratio);
            (2.0 * wide.max(wide / ratio)).ceil() as u32
        };
        let small = wallpaper.and_then(|full| full.within(most(full.ratio())));
        let bar = bars.get(number).copied().flatten();
        let small_bar = bar.and_then(|full| full.within(most(full.colour.ratio())));
        let wallpaper = small.as_ref().or(wallpaper);
        let ratio = f64::from(screen.ratio);
        let own = wallpaper.map_or(ratio, Pixels::ratio);
        let shown = Shown {
            ratio,
            corner: f64::from(screen.corner),
            wallpaper,
            share: ((ratio / own).min(1.0), (own / ratio).min(1.0)),
            bar: small_bar.as_ref().or(bar),
        };
        let columns = points.as_chunks::<2>().0;
        let pieces = (columns.len() - 1) as f64;
        let mut light = vec![[0.0; 3]; (right - left) * (bottom - top)];
        for (number, pair) in columns.windows(2).enumerate() {
            let [[top_left, bottom_left], [top_right, bottom_right]] = [pair[0], pair[1]];
            let Some(way) = Way::back([top_left, top_right, bottom_right, bottom_left]) else {
                continue;
            };
            let all = [top_left, top_right, bottom_right, bottom_left];
            let (from, to) = ends(all.iter().map(|point| point.0), width);
            for y in top..bottom {
                for x in from.max(left)..to.min(right) {
                    let sum = &mut light[(y - top) * (right - left) + x - left];
                    let colour = |sample: usize| {
                        let part = |number: usize| (number as f64 + 0.5) / SAMPLES as f64;
                        let (u, v) = way.to((
                            x as f64 + part(sample % SAMPLES),
                            y as f64 + part(sample / SAMPLES),
                        ))?;
                        shown.colour((number as f64 + u) / pieces, v)
                    };
                    let mut add = |colour: [f64; 3], weight: f64| {
                        for (sum, colour) in sum.iter_mut().zip(colour) {
                            *sum += colour * weight;
                        }
                    };
                    // With its outermost places on the screen, all of the pixel is, and these four are enough.
                    if let [Some(a), Some(b), Some(c), Some(d)] = OUTERMOST.map(colour) {
                        let weight = (SAMPLES * SAMPLES) as f64 / OUTERMOST.len() as f64;
                        add(
                            std::array::from_fn(|part| a[part] + b[part] + c[part] + d[part]),
                            weight,
                        );
                    } else {
                        for colour in (0..SAMPLES * SAMPLES).filter_map(colour) {
                            add(colour, 1.0);
                        }
                    }
                }
            }
        }
        for (place, light) in light.iter().enumerate() {
            let (x, y) = (left + place % (right - left), top + place / (right - left));
            let [blue, green, red, alpha] = &mut picture.as_chunks_mut::<4>().0[y * width + x];
            for (own, light) in [red, green, blue].into_iter().zip(light) {
                let light = light * BRIGHTNESS / ((SAMPLES * SAMPLES) as f64 * 255.0);
                let room = f64::from(alpha.saturating_sub(*own));
                *own = (f64::from(*own) + light * room).round() as u8;
            }
        }
    }
}

/// The first pixel that these places touch, and the first after them.
fn ends(places: impl Iterator<Item = f64> + Clone, most: usize) -> (usize, usize) {
    let first = places.clone().fold(f64::INFINITY, f64::min);
    let last = places.fold(f64::NEG_INFINITY, f64::max);
    if !(first.is_finite() && last.is_finite()) {
        return (0, 0);
    }
    let within = |place: f64| place.clamp(0.0, most as f64) as usize;
    (within(first.floor()), within(last.ceil()))
}

struct Shown<'a> {
    ratio: f64,
    corner: f64,
    wallpaper: Option<&'a Pixels>,
    /// How much of the wallpaper's width and height it shows. It fills the screen, and what doesn't fit is cut off on both sides.
    share: (f64, f64),
    bar: Option<&'a Bar>,
}

impl Shown<'_> {
    /// `None` outside its round corners. `u` and `v`: parts of its width and height.
    #[inline]
    fn colour(&self, u: f64, v: f64) -> Option<[f64; 3]> {
        let into = |place: f64, side: f64| {
            let nearest = place.min(side - place);
            (self.corner - nearest).max(0.0)
        };
        let (x, y) = (into(u * self.ratio, self.ratio), into(v, 1.0));
        if x > 0.0 && y > 0.0 && x.hypot(y) > self.corner {
            return None;
        }
        let Some(wallpaper) = self.wallpaper else {
            return Some(off(u, v));
        };
        let cut = |place: f64, share: f64| 0.5 + (place - 0.5) * share;
        let around = wallpaper.around(cut(u, self.share.0), cut(v, self.share.1));
        let below = wallpaper.mixed(&around);
        Some(self.bar.map_or(below, |bar| bar.over(below, u, v)))
    }
}

/// Switched off, with a little light from the room. The same in light and dark.
fn off(u: f64, v: f64) -> [f64; 3] {
    const MIDDLE: [f64; 3] = [0x2A as f64, 0x23 as f64, 0x1F as f64];
    const EDGE: [f64; 3] = [0x17 as f64, 0x13 as f64, 0x11 as f64];
    let far = ((u - 0.5).hypot(v - 0.4) / 0.72).min(1.0);
    std::array::from_fn(|part| MIDDLE[part] + (EDGE[part] - MIDDLE[part]) * far)
}

/// From a place in the picture back to where that is on the flat screen.
struct Way([f64; 9]);

impl Way {
    /// `corners`: top left, top right, bottom right, bottom left.
    fn back(corners: [Point; 4]) -> Option<Self> {
        let [(x0, y0), (x1, y1), (x2, y2), (x3, y3)] = corners;
        // From the flat screen into the picture first, as in Heckbert's "Fundamentals of Texture Mapping".
        let (dx1, dy1, dx2, dy2) = (x1 - x2, y1 - y2, x3 - x2, y3 - y2);
        let (sx, sy) = (x0 - x1 + x2 - x3, y0 - y1 + y2 - y3);
        let area = dx1 * dy2 - dx2 * dy1;
        if area.abs() < 1e-9 {
            return None;
        }
        let g = (sx * dy2 - dx2 * sy) / area;
        let h = (dx1 * sy - sx * dy1) / area;
        let (a, b, c) = (x1 - x0 + g * x1, x3 - x0 + h * x3, x0);
        let (d, e, f) = (y1 - y0 + g * y1, y3 - y0 + h * y3, y0);
        // Turned around. The scale doesn't matter, because `to` divides by it.
        Some(Self([
            e - f * h,
            c * h - b,
            b * f - c * e,
            f * g - d,
            a - c * g,
            c * d - a * f,
            d * h - e * g,
            b * g - a * h,
            a * e - b * d,
        ]))
    }

    /// `None` outside of it.
    #[inline]
    fn to(&self, (x, y): Point) -> Option<Point> {
        let [a, b, c, d, e, f, g, h, i] = self.0;
        let scale = 1.0 / (g * x + h * y + i);
        let place = ((a * x + b * y + c) * scale, (d * x + e * y + f) * scale);
        let is_on = |part: f64| (0.0..1.0).contains(&part);
        (is_on(place.0) && is_on(place.1)).then_some(place)
    }
}

/// Draws a device with this wallpaper. If anything goes wrong with it, the device comes with dark screens instead.
pub fn lit_or_dark<W: Copy, T>(
    wallpaper: Option<W>,
    draw: impl Fn(Option<W>) -> Option<T>,
) -> Option<T> {
    guarded(|| draw(wallpaper)).or_else(|| {
        wallpaper?;
        guarded(|| draw(None))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const SIZE: (usize, usize) = (100, 100);

    fn black() -> Vec<u8> {
        [0, 0, 0, 255].repeat(SIZE.0 * SIZE.1)
    }

    fn colour(picture: &[u8], x: usize, y: usize) -> [u8; 3] {
        let at = (y * SIZE.0 + x) * 4;
        [picture[at + 2], picture[at + 1], picture[at]]
    }

    fn flat(ratio: f32, corner: f32) -> ScreenPlace {
        // From 20 to 80 across, and from 30 to 70 down.
        let points = vec![0.2, 0.3, 0.2, 0.7, 0.8, 0.3, 0.8, 0.7];
        ScreenPlace {
            ratio,
            corner,
            points,
        }
    }

    /// Red, green and blue side by side, as wide as `ratio`.
    fn stripes(width: u32, height: u32) -> Pixels {
        let row = (0..width).flat_map(|x| match x * 3 / width {
            0 => [200, 0, 0],
            1 => [0, 200, 0],
            _ => [0, 0, 200],
        });
        let row: Vec<u8> = row.collect();
        Pixels::new(width, height, row.repeat(height as usize)).unwrap()
    }

    #[test]
    fn a_wallpaper_fills_the_screen_and_nothing_else() {
        let mut picture = black();
        light(
            &mut picture,
            SIZE,
            &[flat(1.5, 0.0)],
            Some(&stripes(300, 200)),
            &[],
        );
        assert_eq!(colour(&picture, 25, 50), [188, 0, 0]);
        assert_eq!(colour(&picture, 50, 50), [0, 188, 0]);
        assert_eq!(colour(&picture, 75, 50), [0, 0, 188]);
        for (x, y) in [(19, 50), (80, 50), (50, 29), (50, 70)] {
            assert_eq!(colour(&picture, x, y), [0; 3], "{x} {y}");
        }
        assert_ne!(colour(&picture, 20, 30), [0; 3]);
        assert!(
            picture
                .as_chunks::<4>()
                .0
                .iter()
                .all(|pixel| pixel[3] == 255)
        );
    }

    #[test]
    fn what_does_not_fit_is_cut_off_on_both_sides() {
        let mut picture = black();
        // Three times as wide as the screen, so only the middle is left.
        light(
            &mut picture,
            SIZE,
            &[flat(1.5, 0.0)],
            Some(&stripes(900, 200)),
            &[],
        );
        for x in [24, 50, 76] {
            assert_eq!(colour(&picture, x, 50), [0, 188, 0], "{x}");
        }
        // Higher than the screen: all three are there.
        let mut picture = black();
        light(
            &mut picture,
            SIZE,
            &[flat(1.5, 0.0)],
            Some(&stripes(300, 900)),
            &[],
        );
        assert_eq!(colour(&picture, 25, 50), [188, 0, 0]);
        assert_eq!(colour(&picture, 75, 50), [0, 0, 188]);
    }

    #[test]
    fn corners_are_round() {
        let mut picture = black();
        light(
            &mut picture,
            SIZE,
            &[flat(1.5, 0.25)],
            Some(&stripes(300, 200)),
            &[],
        );
        assert_eq!(colour(&picture, 20, 30), [0; 3]);
        assert_eq!(colour(&picture, 79, 69), [0; 3]);
        assert_eq!(colour(&picture, 20, 50), [188, 0, 0]);
        assert_eq!(colour(&picture, 32, 30), [188, 0, 0]);
    }

    #[test]
    fn switched_off_it_is_brightest_above_the_middle() {
        let mut picture = black();
        light(&mut picture, SIZE, &[flat(1.5, 0.0)], None, &[]);
        let middle = colour(&picture, 50, 46);
        assert!(
            middle[0].abs_diff(39) <= 1 && middle[2].abs_diff(29) <= 1,
            "{middle:?}"
        );
        let corner = colour(&picture, 79, 69);
        assert!(corner[0] < 25 && corner[0] >= 21, "{corner:?}");
    }

    #[test]
    fn reflections_stay_and_nothing_gets_lighter_than_white() {
        let mut picture = [100, 100, 100, 255].repeat(SIZE.0 * SIZE.1);
        let white = Pixels::plain([255; 3]);
        light(&mut picture, SIZE, &[flat(1.6, 0.0)], Some(&white), &[]);
        assert_eq!(colour(&picture, 50, 50), [246; 3]);
        // See-through stays see-through.
        let mut picture = [0; 4].repeat(SIZE.0 * SIZE.1);
        light(&mut picture, SIZE, &[flat(1.6, 0.0)], Some(&white), &[]);
        assert!(picture.iter().all(|part| *part == 0));
    }

    /// Far on the left is smaller, so its half of the wallpaper is too.
    #[test]
    fn a_turned_screen_is_seen_from_the_side() {
        let points = vec![0.2, 0.4, 0.2, 0.6, 0.8, 0.2, 0.8, 0.8];
        let screen = ScreenPlace {
            ratio: 1.5,
            corner: 0.0,
            points,
        };
        let mut picture = black();
        let halves = [[200, 0, 0].repeat(150), [0, 0, 200].repeat(150)].concat();
        let halves = Pixels::new(300, 200, halves.repeat(200)).unwrap();
        light(&mut picture, SIZE, &[screen], Some(&halves), &[]);
        // Three times as high on the right, so the middle is at a quarter of the way.
        assert_eq!(colour(&picture, 32, 50), [188, 0, 0]);
        assert_eq!(colour(&picture, 38, 50), [0, 0, 188]);
        assert_eq!(colour(&picture, 25, 35), [0; 3]);
    }

    /// Cut into pieces as a bent one is, a flat screen looks the same, without lines between the pieces.
    #[test]
    fn a_bent_screen_has_no_seams() {
        let points = (0..=12).flat_map(|number| {
            let x = 0.2 + 0.6 * number as f32 / 12.0;
            [x, 0.3, x, 0.7]
        });
        let bent = ScreenPlace {
            points: points.collect(),
            ..flat(1.5, 0.1)
        };
        let (mut one, mut other) = (black(), black());
        light(
            &mut one,
            SIZE,
            &[flat(1.5, 0.1)],
            Some(&stripes(300, 200)),
            &[],
        );
        light(&mut other, SIZE, &[bent], Some(&stripes(300, 200)), &[]);
        let is_near = |(one, other): (&u8, &u8)| one.abs_diff(*other) <= 2;
        assert!(one.iter().zip(&other).all(is_near));
    }

    #[test]
    fn a_broken_list_draws_nothing() {
        let (nan, flat) = (f32::NAN, flat(1.5, 0.0));
        let with = |points: Vec<f32>| ScreenPlace {
            points,
            ..flat.clone()
        };
        let on_a_line = vec![0.2, 0.2, 0.4, 0.4, 0.6, 0.6, 0.8, 0.8];
        for screen in [
            with(vec![]),
            with(vec![0.2, 0.3, 0.2, 0.7]),
            with(vec![0.2, 0.3, 0.2, 0.7, 0.8, 0.3]),
            with(vec![nan; 8]),
            with(on_a_line),
            with(vec![2.0, 2.0, 2.0, 3.0, 3.0, 2.0, 3.0, 3.0]),
            ScreenPlace {
                ratio: nan,
                ..flat.clone()
            },
        ] {
            let mut picture = black();
            light(&mut picture, SIZE, &[screen], None, &[]);
            assert!(picture == black());
        }
        light(&mut [0; 7], SIZE, &[flat], None, &[]);
    }

    /// Along the bottom: solid yellow over the lowest quarter, and half see-through white over the one above it.
    fn bar() -> Bar {
        let rows = [[0; 4], [0; 4], [255, 255, 255, 128], [200, 200, 0, 255]];
        let rgba: Vec<u8> = (0..200).flat_map(|y| rows[y / 50].repeat(300)).collect();
        Bar::new(300, 200, &rgba).unwrap()
    }

    #[test]
    fn the_bar_lies_over_the_wallpaper() {
        let mut picture = black();
        let (blue, bar) = (Pixels::plain([0, 0, 200]), bar());
        let screens = [
            flat(1.5, 0.0),
            ScreenPlace {
                points: vec![0.2, 0.75, 0.2, 0.95, 0.8, 0.75, 0.8, 0.95],
                ..flat(4.5, 0.0)
            },
        ];
        light(
            &mut picture,
            SIZE,
            &screens,
            Some(&blue),
            &[Some(&bar), None],
        );
        assert_eq!(colour(&picture, 50, 40), [0, 0, 188]);
        let half = colour(&picture, 50, 55);
        assert!(
            half[0].abs_diff(120) <= 1 && half[2].abs_diff(214) <= 1,
            "{half:?}"
        );
        assert_eq!(colour(&picture, 50, 66), [188, 188, 0]);
        // The other screen has none.
        assert_eq!(colour(&picture, 50, 93), [0, 0, 188]);
    }

    #[test]
    fn a_screen_that_is_off_has_no_bar() {
        let (mut with, mut without) = (black(), black());
        light(&mut with, SIZE, &[flat(1.5, 0.0)], None, &[Some(&bar())]);
        light(&mut without, SIZE, &[flat(1.5, 0.0)], None, &[]);
        assert!(with == without);
    }

    #[test]
    fn a_broken_bar_is_none() {
        assert!(Bar::new(2, 1, &[0; 8]).is_some());
        for (width, height, count) in [(2, 1, 7), (2, 1, 4), (0, 1, 0), (u32::MAX, u32::MAX, 8)] {
            assert!(Bar::new(width, height, &vec![0; count]).is_none());
        }
    }

    #[test]
    fn a_wallpaper_that_cannot_be_drawn_leaves_the_screens_dark() {
        let draw = |wallpaper: Option<&str>| match wallpaper {
            Some("broken") => panic!("a mistake in the drawing"),
            Some(name) => Some(name.to_string()),
            None => Some("dark".into()),
        };
        for (wallpaper, drawn) in [
            (Some("dunes"), "dunes"),
            (Some("broken"), "dark"),
            (None, "dark"),
        ] {
            assert_eq!(lit_or_dark(wallpaper, draw).as_deref(), Some(drawn));
        }
        // Not even without one: then there is no picture, and still no panic.
        let never = |_: Option<&str>| -> Option<()> { panic!("a mistake in the drawing") };
        assert!(lit_or_dark(Some("dunes"), never).is_none());
        assert!(lit_or_dark(None, never).is_none());
    }
}
