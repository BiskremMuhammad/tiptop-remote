//! Which displays this PC has, and pictures of the ones that a viewer wants to see.

use std::{
    sync::Arc,
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

use windows::{
    Win32::{
        Foundation::LUID,
        Graphics::{Dxgi::*, Gdi::*},
        UI::WindowsAndMessaging::EDD_GET_DEVICE_INTERFACE_NAME,
    },
    core::{Interface, PCWSTR, Result},
};

use super::{
    capture::{Capture, screen_named},
    encode::Screenshot,
    gpu::Gpu,
    steps::{answer, step},
};
use crate::{
    screens::{Screens, Seen, Wanted},
    video::VideoSender,
};

/// How often it looks whether a display came or went.
const LOOKS: Duration = Duration::from_secs(1);

/// As Windows writes it down: up to the first zero.
pub fn text(letters: &[u16]) -> String {
    let end = letters.iter().position(|letter| *letter == 0);
    String::from_utf16_lossy(&letters[..end.unwrap_or(letters.len())])
}

/// All that show a part of the desktop, the main one first. Places are in pixels, whatever the scale of each is.
pub fn seen() -> Vec<Seen> {
    let mut all = Vec::new();
    for number in 0.. {
        let Some(card) = device(None, number, 0) else {
            break;
        };
        let has = |flag: DISPLAY_DEVICE_STATE_FLAGS| card.StateFlags.contains(flag);
        if !has(DISPLAY_DEVICE_ATTACHED_TO_DESKTOP) || has(DISPLAY_DEVICE_MIRRORING_DRIVER) {
            continue;
        }
        let mut mode = DEVMODEW {
            dmSize: size_of::<DEVMODEW>() as u16,
            ..Default::default()
        };
        let name = PCWSTR(card.DeviceName.as_ptr());
        let is_there = unsafe {
            EnumDisplaySettingsExW(
                name,
                ENUM_CURRENT_SETTINGS,
                &mut mode,
                ENUM_DISPLAY_SETTINGS_FLAGS(0),
            )
        };
        if !is_there.as_bool() || mode.dmPelsWidth == 0 || mode.dmPelsHeight == 0 {
            continue;
        }
        let place = unsafe { mode.Anonymous1.Anonymous2.dmPosition };
        let one = Seen {
            key: monitors(name),
            handle: text(&card.DeviceName),
            x: place.x,
            y: place.y,
            width: mode.dmPelsWidth,
            height: mode.dmPelsHeight,
        };
        if has(DISPLAY_DEVICE_PRIMARY_DEVICE) {
            all.insert(0, one);
        } else {
            all.push(one);
        }
    }
    all
}

/// The monitors that show this part of the desktop: their kind and the socket they hang on. More than one when they show the same.
/// `DISPLAY1` and the like say nothing, because Windows gives them out anew.
fn monitors(name: PCWSTR) -> Option<String> {
    let mut all = Vec::new();
    for number in 0.. {
        let Some(one) = device(Some(name), number, EDD_GET_DEVICE_INTERFACE_NAME) else {
            break;
        };
        // For a monitor this flag means that it is on.
        if one.StateFlags.contains(DISPLAY_DEVICE_ATTACHED_TO_DESKTOP) {
            all.push(text(&one.DeviceID));
        }
    }
    all.sort();
    let is_known = !all.is_empty() && all.iter().all(|one| !one.is_empty());
    is_known.then(|| all.join("|"))
}

fn device(of: Option<PCWSTR>, number: u32, flags: u32) -> Option<DISPLAY_DEVICEW> {
    let mut found = DISPLAY_DEVICEW {
        cb: size_of::<DISPLAY_DEVICEW>() as u32,
        ..Default::default()
    };
    let of = of.unwrap_or(PCWSTR::null());
    let is_there = unsafe { EnumDisplayDevicesW(of, number, &mut found, flags) };
    is_there.as_bool().then_some(found)
}

/// One graphics card, and what was made for it. A display can only be copied on the card that it hangs on.
pub struct Card {
    id: LUID,
    gpu: Arc<Gpu>,
}

impl Card {
    pub fn new(adapter: &IDXGIAdapter1) -> Result<Self> {
        let gpu = Arc::new(Gpu::new(Some(&adapter.cast()?))?);
        let id = unsafe { adapter.GetDesc1()? }.AdapterLuid;
        Ok(Self { id, gpu })
    }

    pub fn gpu(&self) -> Arc<Gpu> {
        self.gpu.clone()
    }
}

/// Takes pictures of what the session wants to show, until it is over.
pub struct Captures(Arc<Screens>, Option<JoinHandle<()>>);

impl Captures {
    /// `card`: the one of the display that is shown first.
    pub fn start(
        screens: Arc<Screens>,
        video: Arc<VideoSender<Screenshot>>,
        card: Card,
    ) -> std::io::Result<Self> {
        let own = screens.clone();
        let work = move || {
            let (mut cards, mut running) = (vec![card], Vec::<(Wanted, Capture)>::new());
            let mut looked = Instant::now();
            while let Some(wanted) = screens.wanted(LOOKS.saturating_sub(looked.elapsed())) {
                running.retain(|(one, _)| wanted.contains(one));
                for one in wanted {
                    if running.iter().any(|(own, _)| *own == one) {
                        continue;
                    }
                    let begun = begin(&screens, &video, &mut cards, &one);
                    step(&format!("display {}: {}", one.id, answer(&begun)));
                    // The next look tries again.
                    if let Ok(capture) = begun {
                        running.push((one, capture));
                    }
                }
                if looked.elapsed() >= LOOKS {
                    screens.see(seen());
                    looked = Instant::now();
                }
            }
        };
        let thread = thread::Builder::new().name("tiptop-displays".into());
        Ok(Self(own, Some(thread.spawn(work)?)))
    }
}

impl Drop for Captures {
    fn drop(&mut self) {
        self.0.end();
        if let Some(thread) = self.1.take() {
            let _ = thread.join();
        }
    }
}

fn begin(
    screens: &Arc<Screens>,
    video: &Arc<VideoSender<Screenshot>>,
    cards: &mut Vec<Card>,
    wanted: &Wanted,
) -> Result<Capture> {
    let (adapter, output) = screen_named(&wanted.handle)?;
    let id = unsafe { adapter.GetDesc1()? }.AdapterLuid;
    let known = cards.iter().find(|card| card.id == id).map(Card::gpu);
    let gpu = match known {
        Some(gpu) => gpu,
        None => {
            step("this display hangs on another graphics card");
            let card = Card::new(&adapter)?;
            let gpu = card.gpu();
            cards.push(card);
            gpu
        }
    };
    let (screens, video, from) = (screens.clone(), video.clone(), wanted.clone());
    let submit = move |picture| screens.submit(&video, &from, picture);
    let capture = Capture::start(gpu, output, &wanted.handle, submit);
    Ok(capture.map_err(|_| DXGI_ERROR_NOT_CURRENTLY_AVAILABLE)?)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The machine's real ones, whatever they are.
    #[test]
    fn the_real_displays_are_found_and_stay_the_same() {
        let all = seen();
        println!("{all:?}");
        let Some(main) = all.first() else {
            return println!("No screen here");
        };
        assert_eq!((main.x, main.y), (0, 0));
        assert_eq!(all, seen());
        for one in &all {
            let (_, output) = screen_named(&one.handle).unwrap();
            let place = unsafe { output.GetDesc() }.unwrap().DesktopCoordinates;
            let size = (place.right - place.left, place.bottom - place.top);
            assert_eq!((place.left, place.top), (one.x, one.y));
            assert_eq!(size, (one.width as i32, one.height as i32));
        }
        assert!(screen_named(r"\\.\NOTHING").is_err());
    }
}
