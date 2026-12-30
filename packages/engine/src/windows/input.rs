//! Replays a viewer's mouse and keyboard on this PC.

use std::collections::BTreeSet;

use windows::Win32::{
    System::Power::{ES_DISPLAY_REQUIRED, ES_SYSTEM_REQUIRED, SetThreadExecutionState},
    UI::{
        Input::KeyboardAndMouse::*,
        WindowsAndMessaging::{
            GetSystemMetrics, SM_CXSCREEN, SM_CXVIRTUALSCREEN, SM_CYSCREEN, SM_CYVIRTUALSCREEN,
            SM_SWAPBUTTON, SM_XVIRTUALSCREEN, SM_YVIRTUALSCREEN,
        },
    },
};

use super::scancodes::{PAUSE, scan_code};
use crate::{
    message::{Button, Display, Key, Pointer, Scroll, modifier},
    session::HostInput,
};

/// A step of a mouse wheel, which moves three lines.
const NOTCH: f64 = 120.0;

/// Left Control, Shift, Alt and Windows, and what else counts as the same.
const MODIFIERS: [(u8, u16, u16); 4] = [
    (modifier::SHIFT, 0xE1, 0xE5),
    (modifier::CONTROL, 0xE0, 0xE4),
    (modifier::OPTION, 0xE2, 0xE6),
    (modifier::COMMAND, 0xE3, 0xE7),
];

/// Turns on a screen that is off, once. No call of Windows promises that, but it does it for a person at the PC. So the
/// pointer goes one step down and back up. That clicks and types nothing, and a locked PC stays locked.
pub fn wake_screen() {
    unsafe {
        SetThreadExecutionState(ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED);
        SendInput(&nudge(), size_of::<INPUT>() as i32);
    }
}

fn nudge() -> [INPUT; 2] {
    [1, -1].map(|step| mouse(0, step, MOUSEEVENTF_MOVE, 0))
}

type Post = Box<dyn Fn(&[INPUT]) + Send>;

pub struct Injector {
    keys: BTreeSet<u16>,
    buttons: BTreeSet<u8>,
    rest: (f64, f64),
    /// Where the display is that the viewer sees, in pixels. `None`: the main one.
    place: Option<Display>,
    clipboard: Box<dyn Fn(String) + Send>,
    /// Where events go. Tests look at them instead.
    post: Post,
}

impl Injector {
    pub fn new(clipboard: impl Fn(String) + Send + 'static) -> Self {
        Self::posting(clipboard, |events| {
            // Windows refuses while its own questions are on screen. There is nobody to tell.
            unsafe { SendInput(events, size_of::<INPUT>() as i32) };
        })
    }

    fn posting(
        clipboard: impl Fn(String) + Send + 'static,
        post: impl Fn(&[INPUT]) + Send + 'static,
    ) -> Self {
        Self {
            keys: BTreeSet::new(),
            buttons: BTreeSet::new(),
            rest: (0.0, 0.0),
            place: None,
            clipboard: Box::new(clipboard),
            post: Box::new(post),
        }
    }

    /// `x` and `y` are fractions of the display that is shown. The main one starts at 0, 0.
    fn at(&self, x: f64, y: f64, flags: MOUSE_EVENT_FLAGS, data: i32) -> INPUT {
        let size = |index| f64::from(unsafe { GetSystemMetrics(index) });
        let (across, down) = match &self.place {
            Some(own) => (
                (f64::from(own.x), f64::from(own.width)),
                (f64::from(own.y), f64::from(own.height)),
            ),
            None => ((0.0, size(SM_CXSCREEN)), (0.0, size(SM_CYSCREEN))),
        };
        let all = (size(SM_XVIRTUALSCREEN), size(SM_CXVIRTUALSCREEN));
        let high = (size(SM_YVIRTUALSCREEN), size(SM_CYVIRTUALSCREEN));
        mouse(
            spot(x, across, all),
            spot(y, down, high),
            flags | MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK,
            data,
        )
    }

    /// Some viewers only say that a modifier is held, without pressing its key. Hold it for this one event.
    fn with(&self, modifiers: u8, events: impl IntoIterator<Item = INPUT>) {
        let missing: Vec<u16> = MODIFIERS
            .iter()
            .filter(|(bit, left, right)| {
                modifiers & bit != 0 && !self.keys.contains(left) && !self.keys.contains(right)
            })
            .map(|(_, left, _)| *left)
            .collect();
        let hold = |down| missing.iter().filter_map(move |usage| key(*usage, down));
        let all: Vec<INPUT> = hold(true).chain(events).chain(hold(false)).collect();
        (self.post)(&all);
    }
}

impl HostInput for Injector {
    fn pointer(&mut self, pointer: Pointer) {
        (self.post)(&[self.at(pointer.x, pointer.y, MOUSE_EVENT_FLAGS(0), 0)]);
    }

    fn button(&mut self, button: Button) {
        let Some((flags, data)) = click(button.button, button.down) else {
            return;
        };
        if button.down {
            self.buttons.insert(button.button);
        } else {
            self.buttons.remove(&button.button);
        }
        // Windows counts double clicks itself.
        let event = self.at(button.x, button.y, flags, data);
        if button.down && matches!(button.button, 0 | 1) {
            self.with(button.modifiers, [event]);
        } else {
            (self.post)(&[event]);
        }
    }

    fn scroll(&mut self, scroll: Scroll) {
        if !scroll.dx.is_finite() || !scroll.dy.is_finite() {
            return;
        }
        // A line is a third of a notch, and about 27 pixels.
        let unit = if scroll.precise {
            NOTCH / 80.0
        } else {
            NOTCH / 3.0
        };
        let bounded = |value: f64| (value * unit).clamp(-100_000.0, 100_000.0);
        // Events carry whole units; keep the fraction so slow scrolling still moves. Sideways, Windows counts the other way.
        self.rest.0 -= bounded(scroll.dx);
        self.rest.1 += bounded(scroll.dy);
        let (x, y) = (self.rest.0.trunc(), self.rest.1.trunc());
        self.rest.0 -= x;
        self.rest.1 -= y;
        let events = [(MOUSEEVENTF_WHEEL, y), (MOUSEEVENTF_HWHEEL, x)]
            .into_iter()
            .filter(|(_, amount)| *amount != 0.0)
            .map(|(flag, amount)| mouse(0, 0, flag, amount as i32));
        self.with(scroll.modifiers, events);
    }

    fn key(&mut self, message: Key) {
        let Some(event) = key(message.usage, message.down) else {
            return;
        };
        if message.down {
            self.keys.insert(message.usage);
        } else if !self.keys.remove(&message.usage) {
            // Never pressed here, or already let go.
            return;
        }
        let is_modifier = (0xE0..=0xE7).contains(&message.usage);
        if message.down && !is_modifier {
            self.with(message.modifiers, [event]);
        } else {
            (self.post)(&[event]);
        }
    }

    fn text(&mut self, text: String) {
        let mut events = Vec::new();
        for unit in text.encode_utf16() {
            for flags in [KEYEVENTF_UNICODE, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP] {
                events.push(INPUT {
                    r#type: INPUT_KEYBOARD,
                    Anonymous: INPUT_0 {
                        ki: KEYBDINPUT {
                            wScan: unit,
                            dwFlags: flags,
                            ..Default::default()
                        },
                    },
                });
            }
        }
        if !events.is_empty() {
            (self.post)(&events);
        }
    }

    fn release_all(&mut self) {
        let keys = std::mem::take(&mut self.keys);
        let buttons = std::mem::take(&mut self.buttons);
        let mut events: Vec<INPUT> = keys.iter().filter_map(|usage| key(*usage, false)).collect();
        events.extend(
            buttons
                .iter()
                .filter_map(|number| click(*number, false))
                .map(|(flags, data)| mouse(0, 0, flags, data)),
        );
        if !events.is_empty() {
            (self.post)(&events);
        }
    }

    fn clipboard(&mut self, text: String) {
        (self.clipboard)(text);
    }

    fn shows(&mut self, display: &Display) {
        self.place = Some(*display);
    }

    fn let_go(&mut self, button: u8) {
        if self.buttons.remove(&button)
            && let Some((flags, data)) = click(button, false)
        {
            (self.post)(&[mouse(0, 0, flags, data)]);
        }
    }
}

fn key(usage: u16, down: bool) -> Option<INPUT> {
    let code = scan_code(usage)?;
    let mut flags = KEYEVENTF_SCANCODE;
    let mut virtual_key = VIRTUAL_KEY(0);
    if code & 0xE000 != 0 {
        flags |= KEYEVENTF_EXTENDEDKEY;
    }
    if usage == PAUSE {
        // By its scan code alone Windows takes it for Num Lock.
        (flags, virtual_key) = (KEYBD_EVENT_FLAGS(0), VK_PAUSE);
    }
    if !down {
        flags |= KEYEVENTF_KEYUP;
    }
    Some(INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 {
            ki: KEYBDINPUT {
                wVk: virtual_key,
                wScan: code & 0xFF,
                dwFlags: flags,
                ..Default::default()
            },
        },
    })
}

fn click(button: u8, down: bool) -> Option<(MOUSE_EVENT_FLAGS, i32)> {
    // For people who swapped the buttons, Windows swaps them again.
    let swapped = unsafe { GetSystemMetrics(SM_SWAPBUTTON) } != 0;
    let button = match button {
        0 if swapped => 1,
        1 if swapped => 0,
        other => other,
    };
    Some(match (button, down) {
        (0, true) => (MOUSEEVENTF_LEFTDOWN, 0),
        (0, false) => (MOUSEEVENTF_LEFTUP, 0),
        (1, true) => (MOUSEEVENTF_RIGHTDOWN, 0),
        (1, false) => (MOUSEEVENTF_RIGHTUP, 0),
        (2, true) => (MOUSEEVENTF_MIDDLEDOWN, 0),
        (2, false) => (MOUSEEVENTF_MIDDLEUP, 0),
        // Back and forward
        (3 | 4, true) => (MOUSEEVENTF_XDOWN, i32::from(button - 2)),
        (3 | 4, false) => (MOUSEEVENTF_XUP, i32::from(button - 2)),
        _ => return None,
    })
}

/// `fraction` of a display that begins at `start` and is `side` long, in the units of all screens together, which begin at `first` and are
/// `all` long.
fn spot(fraction: f64, (start, side): (f64, f64), (first, all): (f64, f64)) -> i32 {
    let pixel = start + (fraction * (side - 1.0)).round() - first;
    // Windows rounds down when it turns this back into pixels.
    (pixel * 65536.0 / all.max(1.0)).ceil() as i32
}

fn mouse(x: i32, y: i32, flags: MOUSE_EVENT_FLAGS, data: i32) -> INPUT {
    INPUT {
        r#type: INPUT_MOUSE,
        Anonymous: INPUT_0 {
            mi: MOUSEINPUT {
                dx: x,
                dy: y,
                mouseData: data as u32,
                dwFlags: flags,
                ..Default::default()
            },
        },
    }
}

#[cfg(test)]
mod tests {
    use std::sync::{Arc, Mutex};

    use super::*;

    /// Scan codes, negative when let go; mouse flags as they are.
    fn watched() -> (Injector, Arc<Mutex<Vec<i64>>>) {
        let seen = Arc::new(Mutex::new(Vec::new()));
        let own = seen.clone();
        let injector = Injector::posting(
            |_| {},
            move |events| {
                own.lock()
                    .unwrap()
                    .extend(events.iter().map(|event| unsafe {
                        if event.r#type == INPUT_KEYBOARD {
                            let key = event.Anonymous.ki;
                            i64::from(key.wScan)
                                * if key.dwFlags.contains(KEYEVENTF_KEYUP) {
                                    -1
                                } else {
                                    1
                                }
                        } else {
                            i64::from(event.Anonymous.mi.dwFlags.0) << 16
                        }
                    }));
            },
        );
        (injector, seen)
    }

    /// As Windows does it, from the place in an event back to a pixel.
    #[test]
    fn clicks_land_on_the_display_that_is_shown() {
        // The main one at 0, 0, one left of and above it, and one to the right.
        let displays = [
            ((0, 1920), (0, 1080)),
            ((-2560, 2560), (-360, 1440)),
            ((1920, 1080), (-200, 1920)),
        ];
        let first = |all: [i32; 3]| f64::from(all.into_iter().min().unwrap());
        let (left, top) = (first([0, -2560, 1920]), first([0, -360, -200]));
        let (wide, high) = (2560.0 + 1920.0 + 1080.0, 360.0 + 1720.0);
        for (across, down) in displays {
            for ((start, side), first, all) in [(across, left, wide), (down, top, high)] {
                for (fraction, pixel) in [(0.0, start), (1.0, start + side - 1)] {
                    let place = (f64::from(start), f64::from(side));
                    let sent = spot(fraction, place, (first, all));
                    let back = (f64::from(sent) * all / 65536.0).floor() + first;
                    assert_eq!(back, f64::from(pixel), "{start} {side} {fraction}");
                }
            }
        }
    }

    #[test]
    fn a_button_of_an_old_picture_is_let_go_where_the_pointer_is() {
        let (mut injector, seen) = watched();
        injector.let_go(0);
        assert!(seen.lock().unwrap().is_empty(), "nothing was pressed");
        let left = Button {
            x: 0.5,
            y: 0.5,
            button: 0,
            down: true,
            clicks: 1,
            modifiers: 0,
            display: None,
        };
        injector.button(left);
        seen.lock().unwrap().clear();
        injector.let_go(0);
        let up = click(0, false).unwrap().0;
        assert_eq!(*seen.lock().unwrap(), [i64::from(up.0) << 16]);
    }

    fn press(usage: u16, down: bool, modifiers: u8) -> Key {
        Key {
            usage,
            down,
            is_repeat: false,
            modifiers,
        }
    }

    #[test]
    fn nothing_stays_pressed() {
        let (mut injector, seen) = watched();
        injector.key(press(0xE1, true, 1));
        injector.key(press(0x04, true, 1));
        injector.button(Button {
            x: 0.5,
            y: 0.5,
            button: 0,
            down: true,
            clicks: 1,
            modifiers: 1,
            display: None,
        });
        seen.lock().unwrap().clear();
        injector.release_all();
        assert_eq!(
            *seen.lock().unwrap(),
            [-0x1E, -0x2A, i64::from(MOUSEEVENTF_LEFTUP.0) << 16]
        );
        injector.release_all();
        injector.key(press(0x04, false, 0));
        assert_eq!(seen.lock().unwrap().len(), 3);
    }

    #[test]
    fn waking_the_screen_only_moves_the_pointer_and_takes_that_back() {
        let moves = nudge().map(|event| {
            assert_eq!(event.r#type, INPUT_MOUSE);
            let mouse = unsafe { event.Anonymous.mi };
            assert_eq!((mouse.dwFlags, mouse.mouseData), (MOUSEEVENTF_MOVE, 0));
            (mouse.dx, mouse.dy)
        });
        assert_eq!(moves, [(0, 1), (0, -1)]);
    }

    #[test]
    fn text_is_typed_as_it_is() {
        let (mut injector, seen) = watched();
        injector.text("ب🙂".into());
        let units = [0x628, 0xD83D, 0xDE42];
        assert_eq!(
            *seen.lock().unwrap(),
            units.map(|unit| [unit, -unit]).concat()
        );
    }

    #[test]
    fn a_modifier_that_was_only_mentioned_is_held_for_that_key() {
        let (mut injector, seen) = watched();
        injector.key(press(0x06, true, modifier::CONTROL));
        injector.key(press(0x06, false, modifier::CONTROL));
        assert_eq!(*seen.lock().unwrap(), [0x1D, 0x2E, -0x1D, -0x2E]);
        seen.lock().unwrap().clear();
        injector.key(press(0xE4, true, modifier::CONTROL));
        injector.key(press(0x06, true, modifier::CONTROL));
        assert_eq!(*seen.lock().unwrap(), [0x1D, 0x2E]);
    }

    #[test]
    fn slow_scrolling_still_moves() {
        let (mut injector, seen) = watched();
        for _ in 0..10 {
            injector.scroll(Scroll {
                dx: 0.0,
                dy: 0.1,
                precise: true,
                modifiers: 0,
                display: None,
            });
        }
        assert_eq!(seen.lock().unwrap().len(), 1);
        injector.scroll(Scroll {
            dx: f64::NAN,
            dy: 1.0,
            precise: true,
            modifiers: 0,
            display: None,
        });
        assert_eq!(seen.lock().unwrap().len(), 1);
    }
}
