//! How Windows lays a wallpaper on the main screen.

use super::{Pixels, jpeg::LONGEST_SIDE};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Position {
    Center,
    Tile,
    Stretch,
    Fit,
    Fill,
    /// One picture over all screens.
    Span,
}

/// Left, top, width and height, in pixels.
pub type Area = (i32, i32, u32, u32);

/// The main screen in small, and where on it the picture lies.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Layout {
    screen: (u32, u32),
    /// The size that the picture needs. Scale it to this before [`Layout::draw`].
    pub picture: (u32, u32),
    at: (i64, i64),
    tiles: bool,
}

/// More than any picture of a screen needs.
const MOST_PIXELS: u64 = 1 << 26;
/// Of the picture itself. A small file can hold one of 60,000 by 60,000, which takes more memory than a PC has. Also in
/// `OwnWallpaper.swift`.
const LARGEST_PICTURE: u64 = 100_000_000;

impl Layout {
    /// `all`: around all screens. `None` when something is empty, or the picture would be far too big.
    pub fn new(position: Position, picture: (u32, u32), main: Area, all: Area) -> Option<Self> {
        let area = if position == Position::Span {
            all
        } else {
            main
        };
        if [picture.0, picture.1, main.2, main.3, area.2, area.3].contains(&0) {
            return None;
        }
        if u64::from(picture.0) * u64::from(picture.1) > LARGEST_PICTURE {
            return None;
        }
        let small = (f64::from(LONGEST_SIDE) / f64::from(main.2.max(main.3))).min(1.0);
        let (wide, tall) = (f64::from(area.2) * small, f64::from(area.3) * small);
        let own = (f64::from(picture.0), f64::from(picture.1));
        let (across, down) = (wide / own.0, tall / own.1);
        let (across, down) = match position {
            Position::Center | Position::Tile => (small, small),
            Position::Stretch => (across, down),
            Position::Fit => (across.min(down), across.min(down)),
            Position::Fill | Position::Span => (across.max(down), across.max(down)),
        };
        let size = |side: f64| side.round().max(1.0) as u32;
        let scaled = (size(own.0 * across), size(own.1 * down));
        if u64::from(scaled.0) * u64::from(scaled.1) > MOST_PIXELS {
            return None;
        }
        let middle = |room: f64, side: u32, before: i32| {
            ((room - f64::from(side)) / 2.0 - f64::from(before) * small).round() as i64
        };
        let at = match position {
            Position::Tile => (0, 0),
            _ => (
                middle(wide, scaled.0, main.0 - area.0),
                middle(tall, scaled.1, main.1 - area.1),
            ),
        };
        Some(Self {
            screen: (
                size(f64::from(main.2) * small),
                size(f64::from(main.3) * small),
            ),
            picture: scaled,
            at,
            tiles: position == Position::Tile,
        })
    }

    /// `rgb`: the picture, already of the size in `picture`. `colour`: what lies behind it.
    pub fn draw(&self, rgb: &[u8], colour: [u8; 3]) -> Option<Pixels> {
        let (width, height) = (i64::from(self.picture.0), i64::from(self.picture.1));
        if rgb.len() as i64 != width * height * 3 {
            return None;
        }
        let place = |on_screen: u32, at: i64, side: i64| {
            let place = i64::from(on_screen) - at;
            match self.tiles {
                true => Some(place.rem_euclid(side)),
                false => (0..side).contains(&place).then_some(place),
            }
        };
        let mut drawn = Vec::with_capacity((self.screen.0 * self.screen.1 * 3) as usize);
        for y in 0..self.screen.1 {
            let row = place(y, self.at.1, height);
            for x in 0..self.screen.0 {
                let pixel = row.zip(place(x, self.at.0, width)).map(|(row, column)| {
                    let at = ((row * width + column) * 3) as usize;
                    [rgb[at], rgb[at + 1], rgb[at + 2]]
                });
                drawn.extend(pixel.unwrap_or(colour));
            }
        }
        Pixels::new(self.screen.0, self.screen.1, drawn)
    }
}

#[cfg(test)]
mod tests {
    use super::{Position::*, *};

    const MAIN: Area = (0, 0, 2560, 1440);
    /// A second screen on the left, somewhat higher up.
    const ALL: Area = (-1920, -100, 4480, 1540);

    fn layout(position: Position, picture: (u32, u32)) -> Layout {
        Layout::new(position, picture, MAIN, ALL).unwrap()
    }

    #[test]
    fn a_picture_lies_where_windows_lays_it() {
        // Position, size of the picture, its size on the small screen, and where.
        let cases = [
            (Fill, (3840, 2160), (1280, 720), (0, 0)),
            (Fill, (1000, 1000), (1280, 1280), (0, -280)),
            (Fit, (1000, 1000), (720, 720), (280, 0)),
            (Stretch, (1000, 1000), (1280, 720), (0, 0)),
            (Center, (1000, 1000), (500, 500), (390, 110)),
            (Center, (4000, 3000), (2000, 1500), (-360, -390)),
            (Tile, (1000, 1000), (500, 500), (0, 0)),
            (Span, (4480, 1540), (2240, 770), (-960, -50)),
        ];
        for (position, picture, scaled, at) in cases {
            let found = layout(position, picture);
            assert_eq!(found.screen, (1280, 720));
            assert_eq!((found.picture, found.at), (scaled, at), "{position:?}");
        }
        let upright = Layout::new(Fill, (100, 100), (0, 0, 1080, 1920), ALL).unwrap();
        assert_eq!(
            (upright.screen, upright.picture),
            ((720, 1280), (1280, 1280))
        );
        // A small screen isn't blown up.
        let small = Layout::new(Fill, (1600, 1200), (0, 0, 800, 600), ALL).unwrap();
        assert_eq!((small.screen, small.picture), ((800, 600), (800, 600)));
        assert!(Layout::new(Fill, (0, 100), MAIN, ALL).is_none());
        assert!(Layout::new(Fill, (100_000, 1), MAIN, ALL).is_none());
        assert!(Layout::new(Fill, (10_000, 10_000), MAIN, ALL).is_some());
        for huge in [(10_001, 10_000), (60_000, 60_000), (u32::MAX, u32::MAX)] {
            assert!(Layout::new(Fill, huge, MAIN, ALL).is_none(), "{huge:?}");
        }
    }

    #[test]
    fn the_colour_shows_around_it_and_tiles_repeat() {
        let screen = (0, 0, 4, 3);
        let (red, blue) = ([255, 0, 0], [0, 0, 255]);
        let draw = |position, size: (u32, u32), rgb: &[[u8; 3]]| {
            let layout = Layout::new(position, size, screen, screen).unwrap();
            assert_eq!(layout.picture, size);
            layout.draw(rgb.as_flattened(), blue).unwrap()
        };
        let row = |colours: [[u8; 3]; 4]| colours.concat();
        let around = row([blue; 4]);
        let expected = [&around[..], &row([blue, red, red, blue]), &around].concat();
        let expected = Pixels::new(4, 3, expected).unwrap();
        assert!(draw(Center, (2, 1), &[red; 2]) == expected);

        let green = [0, 255, 0];
        let expected = row([red, green, red, green]).repeat(3);
        let expected = Pixels::new(4, 3, expected).unwrap();
        assert!(draw(Tile, (2, 1), &[red, green]) == expected);
        let layout = Layout::new(Center, (2, 1), screen, screen).unwrap();
        assert!(layout.draw(&[0; 5], blue).is_none());
    }
}
