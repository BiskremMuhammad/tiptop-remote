//! Where the other computer's picture is in the room that this one has for it: as big as fits, then zoomed and moved by the
//! person. Drawing and the pointer both ask here, so a click always lands on what is under it.

/// A graphics card draws nothing larger.
const LARGEST: f64 = 32_767.0;
const FURTHEST: f64 = 5.0;

/// All in real pixels, from the room's top left.
pub struct Viewport {
    room: (f64, f64),
    picture: (u32, u32),
    zoom: f64,
    /// Which part of the picture is in the middle of the room, from 0 to 1. So it stays there when either size changes.
    middle: (f64, f64),
}

impl Viewport {
    pub fn new(room: (u32, u32)) -> Self {
        Self {
            room: sides(room),
            picture: (0, 0),
            zoom: 1.0,
            middle: (0.5, 0.5),
        }
    }

    pub fn set_room(&mut self, room: (u32, u32)) {
        self.room = sides(room);
        self.zoom = self.zoom.min(self.furthest());
    }

    pub fn set_picture(&mut self, picture: (u32, u32)) {
        self.picture = picture;
        self.zoom = self.zoom.min(self.furthest());
    }

    /// 1 is as big as fits. What is under this point stays there, as far as the picture's edges allow. Returns the zoom it has now.
    pub fn zoom(&mut self, to: f64, (x, y): (f64, f64)) -> f64 {
        if to.is_finite() && x.is_finite() && y.is_finite() {
            let ((left, top), (width, height)) = self.exact();
            let part = |at: f64, start: f64, length: f64| ((at - start) / length).clamp(0.0, 1.0);
            let (across, down) = (part(x, left, width), part(y, top, height));
            self.zoom = to.clamp(1.0, self.furthest());
            let (_, (width, height)) = self.exact();
            self.put((x - across * width, y - down * height));
        }
        self.zoom
    }

    /// Returns how far it really moved. It stops at its edges, and doesn't move at all where all of it fits.
    pub fn move_by(&mut self, dx: f64, dy: f64) -> (f64, f64) {
        if !dx.is_finite() || !dy.is_finite() {
            return (0.0, 0.0);
        }
        let ((left, top), _) = self.exact();
        self.put((left + dx, top + dy));
        let (now, _) = self.exact();
        // What is left of a calculation at the edge is no movement.
        let moved = |by: f64| if by.abs() > 1e-6 { by } else { 0.0 };
        (moved(now.0 - left), moved(now.1 - top))
    }

    /// Where to draw it: x, y, width, height, in whole pixels.
    pub fn place(&self) -> [f64; 4] {
        let ((left, top), (width, height)) = self.exact();
        let (width, height) = (width.round(), height.round());
        let start = |exact: f64, length: f64, room: f64| match length <= room {
            true => ((room - length) / 2.0).round(),
            false => exact.round().clamp(room - length, 0.0),
        };
        [
            start(left, width, self.room.0),
            start(top, height, self.room.1),
            width,
            height,
        ]
    }

    /// The pixel of the other screen that is drawn here, as `PROTOCOL.md` has it: 0 is the first one and 1 the last. Beside the
    /// picture it is the nearest one.
    pub fn spot(&self, (x, y): (f64, f64)) -> (f64, f64) {
        let [left, top, width, height] = self.place();
        let part = |at: f64, start: f64, length: f64, pixels: u32| {
            let last = f64::from(pixels) - 1.0;
            if last < 1.0 || !at.is_finite() {
                return 0.0;
            }
            let pixel = ((at - start) / length * f64::from(pixels)).floor();
            pixel.clamp(0.0, last) / last
        };
        (
            part(x, left, width, self.picture.0),
            part(y, top, height, self.picture.1),
        )
    }

    /// The way back from [`Self::spot`]: where that place is drawn, for a pointer that is drawn over the picture. The middle of the pixel
    /// that a click there hits. It may be outside of the room.
    pub fn point(&self, (x, y): (f64, f64)) -> (f64, f64) {
        let [left, top, width, height] = self.place();
        let along = |part: f64, start: f64, length: f64, pixels: u32| {
            let part = if part.is_finite() {
                part.clamp(0.0, 1.0)
            } else {
                0.0
            };
            let all = f64::from(pixels.max(1));
            start + (part * (all - 1.0) + 0.5) / all * length
        };
        (
            along(x, left, width, self.picture.0),
            along(y, top, height, self.picture.1),
        )
    }

    fn fitted(&self) -> (f64, f64) {
        let (width, height) = sides(self.picture);
        let scale = (self.room.0 / width).min(self.room.1 / height);
        (width * scale, height * scale)
    }

    fn furthest(&self) -> f64 {
        let (width, height) = self.fitted();
        (LARGEST / width.max(height)).clamp(1.0, FURTHEST)
    }

    /// Its top left and its size, before rounding, so that many small steps don't add up to a wrong place.
    fn exact(&self) -> ((f64, f64), (f64, f64)) {
        let fitted = self.fitted();
        let (width, height) = (fitted.0 * self.zoom, fitted.1 * self.zoom);
        let start = |room: f64, length: f64, middle: f64| match length <= room {
            true => (room - length) / 2.0,
            false => (room / 2.0 - middle * length).clamp(room - length, 0.0),
        };
        let left = start(self.room.0, width, self.middle.0);
        let top = start(self.room.1, height, self.middle.1);
        ((left, top), (width, height))
    }

    fn put(&mut self, (left, top): (f64, f64)) {
        let (_, (width, height)) = self.exact();
        self.middle = (
            (self.room.0 / 2.0 - left) / width,
            (self.room.1 / 2.0 - top) / height,
        );
        // Nothing beyond the edges is kept, or another size would show another part than the one that was on the screen.
        let ((left, top), _) = self.exact();
        self.middle = (
            (self.room.0 / 2.0 - left) / width,
            (self.room.1 / 2.0 - top) / height,
        );
    }
}

fn sides((width, height): (u32, u32)) -> (f64, f64) {
    (f64::from(width.max(1)), f64::from(height.max(1)))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn viewport(picture: (u32, u32), room: (u32, u32)) -> Viewport {
        let mut viewport = Viewport::new(room);
        viewport.set_picture(picture);
        viewport
    }

    #[test]
    fn a_picture_keeps_its_shape() {
        let place = |picture, room| viewport(picture, room).place();
        assert_eq!(place((1600, 1000), (800, 600)), [0.0, 50.0, 800.0, 500.0]);
        assert_eq!(place((1000, 1000), (800, 600)), [100.0, 0.0, 600.0, 600.0]);
    }

    /// The hosts turn 0 to 1 into 0 to the last pixel. That pixel has to be the one drawn under the pointer.
    #[test]
    fn a_click_lands_on_the_pixel_under_the_pointer() {
        for picture in [
            (1920, 1080),
            (2560, 1600),
            (3840, 2160),
            (1080, 1920),
            (1366, 768),
        ] {
            for room in [
                (1920, 1080),
                (1280, 752),
                (1001, 701),
                (3840, 2112),
                (640, 1300),
            ] {
                for zoom in [1.0, 1.05, 1.25, 1.5, 2.0, 3.0, 3.7, 4.0, 5.0] {
                    let mut viewport = viewport(picture, room);
                    let (wide, high) = sides(room);
                    // Into each corner and somewhere in between.
                    for around in [
                        (0.0, 0.0),
                        (wide, high),
                        (wide, 0.0),
                        (wide * 0.3, high * 0.6),
                    ] {
                        viewport.zoom(1.0, (0.0, 0.0));
                        viewport.zoom(zoom, around);
                        check(&viewport, picture, room);
                    }
                }
            }
        }
    }

    fn check(viewport: &Viewport, picture: (u32, u32), room: (u32, u32)) {
        let [left, top, width, height] = viewport.place();
        let axis = |start: f64, length: f64, pixels: u32, room: u32, spot: &dyn Fn(f64) -> f64| {
            let (all, one) = (f64::from(pixels), length / f64::from(pixels));
            let (first, last) = (start.max(0.0), (start + length).min(f64::from(room)));
            // Everything, with both edges of what is to be seen.
            let steps = (0..=97).map(|step| first + (last - first) * f64::from(step) / 97.0);
            for at in steps.chain([first + 0.5, last - 0.5]) {
                let there = (spot(at) * (all - 1.0)).round();
                let drawn = start + there * one;
                assert!(
                    at >= drawn - 1e-6 && at <= drawn + one + 1e-6,
                    "{picture:?} in {room} at {at}: pixel {there} is drawn at {drawn}"
                );
            }
        };
        axis(left, width, picture.0, room.0, &|x| {
            viewport.spot((x, 0.0)).0
        });
        axis(top, height, picture.1, room.1, &|y| {
            viewport.spot((0.0, y)).1
        });
    }

    /// The app draws its own pointer in mouse mode. It has to be where the click goes.
    #[test]
    fn a_drawn_pointer_is_where_its_click_lands() {
        for picture in [(1920, 1080), (2560, 1600), (1080, 1920)] {
            let mut viewport = viewport(picture, (1281, 777));
            for zoom in [1.0, 1.7, 3.0, 5.0] {
                viewport.zoom(zoom, (900.0, 200.0));
                let last = (f64::from(picture.0) - 1.0, f64::from(picture.1) - 1.0);
                for step in 0..=1000 {
                    let part = f64::from(step) / 1000.0;
                    let back = viewport.spot(viewport.point((part, part)));
                    // The host rounds to a pixel in the same way.
                    assert_eq!((back.0 * last.0).round(), (part * last.0).round(), "{zoom}");
                    assert_eq!((back.1 * last.1).round(), (part * last.1).round(), "{zoom}");
                }
            }
        }
    }

    #[test]
    fn every_corner_can_be_clicked() {
        let mut viewport = viewport((2560, 1440), (1280, 800));
        for zoom in [1.0, 2.0, 5.0] {
            viewport.zoom(zoom, (640.0, 400.0));
            viewport.move_by(1e6, 1e6);
            assert_eq!(viewport.spot((0.0, 0.0)), (0.0, 0.0), "{zoom}");
            viewport.move_by(-1e6, -1e6);
            assert_eq!(viewport.spot((1279.9, 799.9)), (1.0, 1.0), "{zoom}");
        }
        // Beside the picture it is the nearest pixel, and before the first picture nothing.
        viewport.zoom(1.0, (0.0, 0.0));
        assert_eq!(viewport.spot((-50.0, 9_000.0)), (0.0, 1.0));
        assert_eq!(Viewport::new((800, 600)).spot((400.0, 300.0)), (0.0, 0.0));
    }

    #[test]
    fn what_is_under_the_pointer_stays_there() {
        let mut viewport = viewport((2560, 1600), (1280, 800));
        let (at, before) = ((400.0, 700.0), viewport.spot((400.0, 700.0)));
        // As a touchpad does it, in many small steps, in and out.
        for step in 0..400 {
            viewport.zoom(1.0 + f64::from(step) / 100.0, at);
            let now = viewport.spot(at);
            let off = ((now.0 - before.0) * 2559.0, (now.1 - before.1) * 1599.0);
            assert!(off.0.abs() <= 2.0 && off.1.abs() <= 2.0, "{step}: {off:?}");
        }
        assert_eq!(viewport.zoom(1.0, at), 1.0);
        assert_eq!(viewport.place(), [0.0, 0.0, 1280.0, 800.0]);
    }

    #[test]
    fn it_never_leaves_a_gap_and_says_when_it_stops() {
        let mut viewport = viewport((1920, 1080), (1920, 1080));
        // Exactly nothing where it stops, because the app compares with that.
        let mut went = |by: (f64, f64), expected: (f64, f64), place: [f64; 4]| {
            let moved = viewport.move_by(by.0, by.1);
            for (moved, expected) in [(moved.0, expected.0), (moved.1, expected.1)] {
                let is_right = match expected == 0.0 {
                    true => moved == 0.0,
                    false => (moved - expected).abs() < 1e-6,
                };
                assert!(is_right, "{by:?}: {moved}, not {expected}");
            }
            assert_eq!(viewport.place(), place, "{by:?}");
            viewport.zoom(2.0, (960.0, 540.0));
        };
        // All of it is there already.
        went((30.0, 30.0), (0.0, 0.0), [0.0, 0.0, 1920.0, 1080.0]);
        let place = |left, top| [left, top, 3840.0, 2160.0];
        went((0.0, 500.0), (0.0, 500.0), place(-960.0, -40.0));
        went((0.0, 500.0), (0.0, 40.0), place(-960.0, 0.0));
        // Now the bar is next, and sideways it still goes.
        went((0.0, 500.0), (0.0, 0.0), place(-960.0, 0.0));
        went((10.0, 500.0), (10.0, 0.0), place(-950.0, 0.0));
        // Back at once, however far somebody pushed.
        went((-10.0, -1.0), (-10.0, -1.0), place(-960.0, -1.0));
        went((-5_000.0, 0.0), (-960.0, 0.0), place(-1920.0, -1.0));
        // Parts of a pixel add up.
        for _ in 0..8 {
            viewport.move_by(0.25, 0.0);
        }
        assert_eq!(viewport.place(), place(-1918.0, -1.0));
    }

    #[test]
    fn another_size_keeps_the_middle() {
        let mut viewport = viewport((1920, 1080), (1920, 1080));
        viewport.zoom(3.0, (1500.0, 300.0));
        let middle = viewport.spot((960.0, 540.0));
        viewport.set_room((1280, 720));
        let now = viewport.spot((640.0, 360.0));
        assert!((now.0 - middle.0).abs() < 0.002 && (now.1 - middle.1).abs() < 0.002);
        viewport.set_picture((3840, 2160));
        let now = viewport.spot((640.0, 360.0));
        assert!((now.0 - middle.0).abs() < 0.002 && (now.1 - middle.1).abs() < 0.002);
    }

    /// How far somebody pushed beyond an edge doesn't matter afterwards.
    #[test]
    fn another_size_after_a_push_beyond_the_edge_shows_the_same() {
        for side in [1.0, -1.0] {
            let [pushed, stopped] = [(1e6, 1e6), (500.0, 750.0)].map(|by| {
                let mut viewport = viewport((1000, 1000), (1000, 500));
                viewport.zoom(4.0, (500.0, 250.0));
                viewport.move_by(side * by.0, side * by.1);
                viewport.set_room((500, 500));
                viewport.place()
            });
            assert_eq!(pushed, stopped);
        }
    }

    #[test]
    fn nonsense_changes_nothing() {
        let mut viewport = viewport((1920, 1080), (1920, 1080));
        assert_eq!(viewport.zoom(100.0, (0.0, 0.0)), 5.0);
        let place = viewport.place();
        assert_eq!(viewport.zoom(f64::NAN, (0.0, 0.0)), 5.0);
        assert_eq!(viewport.zoom(2.0, (f64::INFINITY, 0.0)), 5.0);
        assert_eq!(viewport.move_by(f64::NAN, 0.0), (0.0, 0.0));
        assert_eq!(viewport.place(), place);
        assert_eq!(viewport.zoom(-3.0, (0.0, 0.0)), 1.0);
        // On an 8K panel a graphics card couldn't draw five times that.
        viewport.set_room((7680, 4320));
        let zoom = viewport.zoom(5.0, (0.0, 0.0));
        assert!(zoom > 4.2 && viewport.place()[2] <= LARGEST);
    }
}
