//! A computer's own wallpaper on its picture, for the apps in other languages. `lit.rs` does the drawing.

use std::sync::Arc;

#[cfg(not(windows))]
use crate::wallpaper::lit::{ScreenPlace, light, lit_or_dark};
use crate::wallpaper::{Pixels, PlainJpeg, guarded, lit::Bar};

/// A computer's own wallpaper, ready to be drawn on its picture.
#[derive(uniffi::Object)]
pub struct ScreenPicture(pub(crate) Pixels);

/// The dock, taskbar or side dock that a system shows, ready to be drawn over a wallpaper.
#[derive(uniffi::Object)]
pub struct BarPicture(pub(crate) Bar);

/// `jpeg`: the one from `Wallpapers.wallpaper`. `None` if it can't be opened, whatever the reason: the screen stays dark then.
#[uniffi::export]
pub fn open_screen_picture(jpeg: Vec<u8>) -> Option<Arc<ScreenPicture>> {
    let pixels = guarded(|| PlainJpeg::new(jpeg)?.pixels())?;
    Some(Arc::new(ScreenPicture(pixels)))
}

/// The same for a wallpaper that belongs to the app and that the app has read itself. `rgba`: red, green, blue and opacity for
/// each pixel. `None` when that isn't a picture.
#[cfg(not(windows))]
#[uniffi::export]
pub fn screen_picture_of(width: u32, height: u32, rgba: Vec<u8>) -> Option<Arc<ScreenPicture>> {
    let (pixels, rest) = rgba.as_chunks::<4>();
    if !rest.is_empty() {
        return None;
    }
    let rgb = pixels
        .iter()
        .flat_map(|[red, green, blue, _]| [*red, *green, *blue]);
    let pixels = Pixels::new(width, height, rgb.collect())?;
    Some(Arc::new(ScreenPicture(pixels)))
}

/// `rgba`: as above, with the colours not dimmed by the opacity.
#[cfg(not(windows))]
#[uniffi::export]
pub fn bar_picture_of(width: u32, height: u32, rgba: Vec<u8>) -> Option<Arc<BarPicture>> {
    Some(Arc::new(BarPicture(Bar::new(width, height, &rgba)?)))
}

/// The picture of a device with its black `screens` lit. They get the `wallpaper`, or look switched off without one. `bars`: one
/// for each screen to lay over the wallpaper, or `None` where none belongs. `rgba`: here the colours are dimmed by the opacity,
/// and so they are in what comes back. A wallpaper that can't be drawn counts as none. It takes a while, so not on the thread that draws.
#[cfg(not(windows))]
#[uniffi::export]
pub fn light_screens(
    width: u32,
    height: u32,
    mut rgba: Vec<u8>,
    screens: Vec<ScreenPlace>,
    wallpaper: Option<Arc<ScreenPicture>>,
    bars: Vec<Option<Arc<BarPicture>>>,
) -> Vec<u8> {
    let size = (width as usize, height as usize);
    let wallpaper = wallpaper.as_ref().map(|wallpaper| &wallpaper.0);
    let bars: Vec<Option<&Bar>> = bars.iter().map(|bar| Some(&bar.as_ref()?.0)).collect();
    swap_red_and_blue(&mut rgba);
    let lit = lit_or_dark(wallpaper, |wallpaper| {
        let mut lit = rgba.clone();
        light(&mut lit, size, &screens, wallpaper, &bars);
        Some(lit)
    });
    let mut rgba = lit.unwrap_or(rgba);
    swap_red_and_blue(&mut rgba);
    rgba
}

#[cfg(not(windows))]
fn swap_red_and_blue(pixels: &mut [u8]) {
    for pixel in pixels.as_chunks_mut::<4>().0 {
        pixel.swap(0, 2);
    }
}

#[cfg(all(test, not(windows)))]
mod tests {
    use super::*;

    /// All of a picture of 10 by 10 is one screen.
    fn screen() -> ScreenPlace {
        ScreenPlace {
            ratio: 1.0,
            corner: 0.0,
            points: vec![0.0, 0.0, 0.0, 1.0, 1.0, 0.0, 1.0, 1.0],
        }
    }

    #[test]
    fn colours_come_out_in_the_order_they_went_in() {
        let red = screen_picture_of(4, 4, [200, 100, 0, 255].repeat(16));
        assert!(red.is_some());
        let lit = light_screens(
            10,
            10,
            [0, 0, 0, 255].repeat(100),
            vec![screen()],
            red.clone(),
            vec![None],
        );
        assert_eq!(lit[55 * 4..][..4], [188, 94, 0, 255]);
        // A bar of plain blue hides it.
        let bar = bar_picture_of(4, 4, [0, 0, 200, 255].repeat(16));
        assert!(bar.is_some());
        let lit = light_screens(
            10,
            10,
            [0, 0, 0, 255].repeat(100),
            vec![screen()],
            red,
            vec![bar],
        );
        assert_eq!(lit[55 * 4..][..4], [0, 0, 188, 255]);
    }

    /// The thinnest one that may arrive. It is never made as big as the screen needs it: each pixel looks up its own place in it.
    #[test]
    fn a_wallpaper_as_thin_as_a_line_fills_any_screen() {
        for (width, height) in [(1, 1280), (1280, 1)] {
            let line = Pixels::new(width, height, [200, 100, 0].repeat(1280)).unwrap();
            let file = PlainJpeg::from_pixels(line).unwrap();
            assert_eq!(file.size(), (width, height));
            let wallpaper = open_screen_picture(file.data().to_vec());
            assert!(wallpaper.is_some());
            for ratio in [0.25, 1.6, 4.0] {
                let wide = ScreenPlace { ratio, ..screen() };
                let black = [0, 0, 0, 255].repeat(100);
                let paper = wallpaper.clone();
                let lit = light_screens(10, 10, black, vec![wide], paper, vec![None]);
                for pixel in lit.as_chunks::<4>().0 {
                    let near = |(found, right): (&u8, u8)| found.abs_diff(right) < 6;
                    let is_right = pixel.iter().zip([188, 94, 0, 255]).all(near);
                    assert!(is_right, "{width} x {height} on {ratio}: {pixel:?}");
                }
            }
        }
    }

    #[test]
    fn what_is_no_picture_is_refused() {
        assert!(screen_picture_of(4, 4, vec![0; 63]).is_none());
        assert!(screen_picture_of(4, 4, vec![0; 60]).is_none());
        assert!(bar_picture_of(0, 0, vec![]).is_none());
        assert!(open_screen_picture(vec![7; 40]).is_none());
        // Nothing is drawn when the size is wrong, and nothing breaks.
        let same = vec![7; 40];
        assert_eq!(
            light_screens(10, 10, same.clone(), vec![screen()], None, vec![]),
            same
        );
    }
}
