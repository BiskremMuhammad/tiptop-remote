//! The one key that is Tiptop's own: right Alt, or what the person chose. Held with one of our letters it does something here. Held alone for
//! half a second it shows the list of them. With every other key or a click it goes to the other computer, ahead of that, as if it was never
//! ours. Android and the Mac have the same in `OwnKey`.

use std::time::{Duration, Instant};

use windows::Win32::{
    Foundation::HWND,
    UI::{
        Input::KeyboardAndMouse::{
            GetKeyboardLayout, HKL, MAPVK_VK_TO_VSC, MapVirtualKeyExW, ToUnicodeEx, VK_CONTROL,
            VK_LCONTROL, VK_MENU, VK_RMENU, VK_SHIFT,
        },
        WindowsAndMessaging::GetWindowThreadProcessId,
    },
};

use super::{ALT_GR_CONTROL, CAPS_LOCK, Pressed, Target, usage};
use crate::message::Key;

/// Which key it is.
#[derive(Clone, Copy, PartialEq, Eq, Debug, uniffi::Enum)]
pub enum OwnKey {
    RightAlt,
    RightControl,
    Off,
}

impl OwnKey {
    fn usage(self) -> Option<u16> {
        match self {
            Self::RightAlt => Some(RIGHT_ALT),
            Self::RightControl => Some(0xE4),
            Self::Off => None,
        }
    }
}

const RIGHT_ALT: u16 = 0xE6;
const MODIFIERS: std::ops::RangeInclusive<u16> = 0xE0..=0xE7;
/// Narrator's own keys, which come first.
const INSERT: u16 = 0x49;
const NARRATOR: [u16; 2] = [CAPS_LOCK, INSERT];
/// Until the list shows.
const PATIENCE: Duration = Duration::from_millis(500);
/// A key that is held repeats at least this often, on the slowest setting of Windows. After a longer pause it was pressed anew, and Windows
/// holds it for the person (Sticky Keys).
const REPEATS_WITHIN: Duration = Duration::from_millis(1200);

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Phase {
    Up,
    /// Down since then, and the other computer doesn't know.
    Waiting(Instant),
    /// The same, and the list doesn't come any more.
    Used,
    Listed,
    /// The other computer has it.
    Through,
}

pub struct Own {
    pub phase: Phase,
    /// Nothing: the person didn't choose, and the keyboard in use decides.
    chosen: Option<OwnKey>,
    /// The keyboard in use writes characters with the right Alt.
    writes: bool,
    /// Off while the app asks something.
    is_on: bool,
    /// The one that is down. What counts may change meanwhile.
    held: u16,
    last: Instant,
    layouts: Vec<(isize, bool)>,
}

impl Own {
    pub fn new() -> Self {
        Self {
            phase: Phase::Up,
            chosen: None,
            writes: false,
            is_on: true,
            held: 0,
            last: Instant::now(),
            layouts: Vec::new(),
        }
    }

    fn usage(&self) -> Option<u16> {
        self.chosen.unwrap_or(now(self.writes)).usage()
    }

    /// Asked before every key that may be ours, because the person may have changed the keyboard's language meanwhile.
    pub fn look_at_keyboard(&mut self, window: HWND) {
        let layout = layout_of(window);
        let known = self
            .layouts
            .iter()
            .find(|known| known.0 == layout.0 as isize);
        self.writes = match known {
            Some((_, writes)) => *writes,
            None => {
                let writes = writes_with_right_alt(layout);
                self.layouts.push((layout.0 as isize, writes));
                writes
            }
        };
    }
}

/// What counts as long as nobody chose.
fn now(writes: bool) -> OwnKey {
    if writes {
        OwnKey::RightControl
    } else {
        OwnKey::RightAlt
    }
}

/// The same for the keyboard that types into this window now.
pub fn without_choice(window: HWND) -> OwnKey {
    now(writes_with_right_alt(layout_of(window)))
}

fn layout_of(window: HWND) -> HKL {
    unsafe { GetKeyboardLayout(GetWindowThreadProcessId(window, None)) }
}

/// Such as @ in German and ą in Polish. Arabic and Russian only write their currency with it, and whoever changes between those and English
/// keeps one key.
fn writes_with_right_alt(layout: HKL) -> bool {
    written_with_right_alt(layout).any(|written| !is_currency(written))
}

/// What Unicode 17 has as a currency sign (Sc), and the rest of the block that is kept for more of them. Windows' own tables may be older than a
/// sign that its keyboards write.
fn is_currency(sign: char) -> bool {
    matches!(
        u32::from(sign),
        0x24 | 0xA2..=0xA5
            | 0x58F
            | 0x60B
            | 0x7FE..=0x7FF
            | 0x9F2..=0x9F3
            | 0x9FB
            | 0xAF1
            | 0xBF9
            | 0xE3F
            | 0x17DB
            | 0x20A0..=0x20CF
            | 0xA838
            | 0xFDFC
            | 0xFE69
            | 0xFF04
            | 0xFFE0..=0xFFE1
            | 0xFFE5..=0xFFE6
            | 0x11FDD..=0x11FE0
            | 0x1E2FF
            | 0x1ECB0
    )
}

fn written_with_right_alt(layout: HKL) -> impl Iterator<Item = char> {
    /// So that asking doesn't change what the next key writes.
    const LEAVE_AS_IT_IS: u32 = 1 << 2;
    // Digits, letters and signs. Not the number pad, nor what no keyboard has.
    let keys = (0x30..=0x5A).chain(0xBA..=0xE2);
    keys.flat_map(|key| [(key, 0), (key, 0x80)])
        .filter_map(move |(key, shift)| {
            let mut state = [0; 256];
            for held in [VK_CONTROL, VK_LCONTROL, VK_MENU, VK_RMENU] {
                state[usize::from(held.0)] = 0x80;
            }
            state[usize::from(VK_SHIFT.0)] = shift;
            let mut written = [0; 8];
            let count = unsafe {
                let place = MapVirtualKeyExW(key, MAPVK_VK_TO_VSC, Some(layout));
                if place == 0 {
                    return None;
                }
                let layout = Some(layout);
                ToUnicodeEx(key, place, &state, &mut written, LEAVE_AS_IT_IS, layout)
            };
            // Less than nothing is an accent for the next letter.
            char::from_u32(written[0].into()).filter(|written| count != 0 && !written.is_control())
        })
}

/// Which of ours a key is. Digits count by their place. For letters `name` is Windows' own for the key: the letter that the keyboard writes, and
/// where it writes no Latin ones, as in Arabic, the one that is printed there too.
fn letter(usage: u16, name: u32) -> Option<u8> {
    match usage {
        0x1E..=0x26 => Some(b'1' + (usage - 0x1E) as u8),
        0x59..=0x61 => Some(b'1' + (usage - 0x59) as u8),
        _ => b"DSGFMCL"
            .iter()
            .copied()
            .find(|letter| u32::from(*letter) == name),
    }
}

impl Target {
    /// Before anything else hears of a key. Nothing: it goes on its way. Otherwise whether Windows doesn't get it. `name` is Windows' own for it.
    pub fn own_key(
        &mut self,
        code: u32,
        extended: bool,
        down: bool,
        name: u32,
        caps_lock: bool,
    ) -> Option<bool> {
        self.wait();
        let Some(usage) = usage(code, extended) else {
            // The Control that comes along with it.
            let is_ours = code == ALT_GR_CONTROL.0 && self.own.usage() == Some(RIGHT_ALT);
            return (is_ours && down && self.own.is_on).then_some(true);
        };
        if self.own.phase != Phase::Up && usage == self.own.held {
            return self.own_key_again(down, caps_lock);
        }
        let is_known = [&self.held, &self.windows, &self.dropped]
            .iter()
            .any(|keys| keys.contains(&usage));
        if !down || is_known || !self.own.is_on {
            return None;
        }
        let is_alone = !self
            .held
            .iter()
            .chain(&self.windows)
            .chain(&self.dropped)
            .any(|key| {
                (MODIFIERS.contains(key) || NARRATOR.contains(key)) && *key != self.own.held
            });
        if self.own.phase == Phase::Up {
            if self.own.usage() != Some(usage) || !is_alone && !self.is_on {
                return None;
            }
            (self.own.held, self.own.last) = (usage, Instant::now());
            if is_alone {
                self.own.phase = Phase::Waiting(self.own.last);
                return Some(true);
            }
            self.own.phase = Phase::Through;
            return None;
        }
        if is_alone && let Some(letter) = letter(usage, name) {
            // Nobody gets its repeats and its release.
            self.dropped.insert(usage);
            if let Phase::Waiting(_) = self.own.phase {
                self.own.phase = Phase::Used;
            }
            (self.send)(Pressed::Shortcut(letter));
            return Some(true);
        }
        if self.own.phase == Phase::Listed {
            self.dropped.insert(usage);
            return Some(usage != CAPS_LOCK);
        }
        self.go_through(caps_lock);
        None
    }

    /// Its repeats and its release.
    fn own_key_again(&mut self, down: bool, caps_lock: bool) -> Option<bool> {
        let phase = self.own.phase;
        if down {
            let is_new = self.own.last.elapsed() > REPEATS_WITHIN;
            self.own.last = Instant::now();
            if is_new {
                self.close_list();
            }
            return (phase != Phase::Through).then_some(true);
        }
        self.own.phase = Phase::Up;
        match phase {
            Phase::Through => return None,
            Phase::Listed => (self.send)(Pressed::List(false)),
            // Alone and short: some keyboards change the language with it.
            Phase::Waiting(_) if self.is_on => {
                self.send_own(true, caps_lock);
                self.send_own(false, caps_lock);
            }
            _ => {}
        }
        Some(true)
    }

    /// Whether half a second is over.
    pub fn wait(&mut self) {
        if let Phase::Waiting(since) = self.own.phase
            && since.elapsed() >= PATIENCE
        {
            // Nothing stays pressed there while the list shows.
            self.release();
            self.own.phase = Phase::Listed;
            (self.send)(Pressed::List(true));
        }
    }

    /// Another key or a click goes to the other computer, and ours before that.
    pub fn go_through(&mut self, caps_lock: bool) {
        if !matches!(self.own.phase, Phase::Waiting(_) | Phase::Used) {
            return;
        }
        self.own.phase = if self.is_on {
            Phase::Through
        } else {
            Phase::Used
        };
        if self.is_on {
            self.send_own(true, caps_lock);
        }
    }

    fn send_own(&mut self, down: bool, caps_lock: bool) {
        let usage = self.own.held;
        if down {
            self.held.insert(usage);
        } else {
            self.held.remove(&usage);
        }
        (self.send)(Pressed::Key(Key {
            usage: self.change(usage),
            down,
            is_repeat: false,
            modifiers: self.modifiers(caps_lock),
        }));
    }

    /// This key was let go over another window. If it was ours, it is up now.
    pub fn own_key_passed_by(&mut self, usage: u16) {
        if usage != self.own.held || self.own.phase == Phase::Up {
            return;
        }
        if self.own.phase == Phase::Through {
            self.send_own(false, false);
        }
        self.forget_own_key();
    }

    /// Everything there was let go. Ours is still down here, and goes there again only with the next key.
    pub fn own_key_released(&mut self) {
        if self.own.phase == Phase::Through {
            self.dropped.remove(&self.own.held);
            self.own.phase = Phase::Used;
        }
    }

    /// Something was picked in the list, or it was closed. It doesn't come again before the key was let go.
    pub fn close_list(&mut self) {
        if self.own.phase == Phase::Listed {
            self.own.phase = Phase::Used;
            (self.send)(Pressed::List(false));
        }
    }

    /// Whoever holds it now has to press it anew: nobody may ever tell that it was let go.
    pub fn forget_own_key(&mut self) {
        if self.own.phase == Phase::Up {
            return;
        }
        self.close_list();
        self.held.remove(&self.own.held);
        self.dropped.insert(self.own.held);
        self.own.phase = Phase::Up;
    }

    pub fn take_own_key(&mut self, on: bool) {
        self.own.is_on = on;
        if on {
            return;
        }
        if self.own.phase == Phase::Through {
            self.release();
        }
        self.forget_own_key();
    }

    pub fn choose_own_key(&mut self, chosen: Option<OwnKey>) {
        if self.own.chosen == chosen {
            return;
        }
        self.own.chosen = chosen;
        if self.own.phase == Phase::Through {
            self.release();
        }
        self.forget_own_key();
    }
}

#[cfg(test)]
mod tests {
    use std::sync::mpsc::Receiver;

    use windows::Win32::UI::Input::KeyboardAndMouse::{KLF_NOTELLSHELL, LoadKeyboardLayoutW};
    use windows::core::HSTRING;

    use super::{
        super::tests::{A, CONTROL, OURS, SHIFT, listening},
        *,
    };

    const ALT: u32 = 0x38;
    const D: u32 = 0x20;
    const LIST: Option<(u16, bool)> = Some((OURS, true));
    const NO_LIST: Option<(u16, bool)> = Some((OURS, false));
    const DOWN: Option<(u16, bool)> = Some((RIGHT_ALT, true));
    const UP: Option<(u16, bool)> = Some((RIGHT_ALT, false));

    fn ours(letter: u8) -> Option<(u16, bool)> {
        Some((OURS + u16::from(letter), true))
    }

    /// As the hook does it. Whether Windows doesn't get it.
    fn key(target: &mut Target, code: u32, extended: bool, down: bool) -> bool {
        let name = match code {
            D => b'D',
            A => b'A',
            _ => 0,
        };
        target
            .own_key(code, extended, down, name.into(), false)
            .unwrap_or_else(|| target.take(code, extended, down, false))
    }
    fn own(target: &mut Target, down: bool) {
        assert!(key(target, ALT, true, down));
    }
    fn tap(target: &mut Target, code: u32) {
        assert!(key(target, code, false, true) && key(target, code, false, false));
    }
    fn long(target: &mut Target) {
        target.own.phase = Phase::Waiting(Instant::now() - PATIENCE);
        target.wait();
        assert_eq!(target.own.phase, Phase::Listed);
    }
    fn sent(from: &Receiver<Option<(u16, bool)>>) -> Vec<Option<(u16, bool)>> {
        from.try_iter().collect()
    }
    fn is_free(target: &Target) -> bool {
        target.own.phase == Phase::Up
            && target.held.is_empty()
            && target.dropped.is_empty()
            && target.windows.is_empty()
    }

    #[test]
    fn our_letters_never_arrive_and_everything_else_does() {
        let (mut target, from) = listening();
        own(&mut target, true);
        own(&mut target, true);
        assert_eq!(sent(&from), [], "nobody knows yet");
        tap(&mut target, D);
        assert!(key(&mut target, D, false, true) && key(&mut target, D, false, true));
        assert!(key(&mut target, D, false, false));
        assert_eq!(
            sent(&from),
            [ours(b'D'), ours(b'D')],
            "its repeats do nothing"
        );
        // Another key: ours goes there first, and one of ours still does what it does.
        tap(&mut target, A);
        tap(&mut target, D);
        own(&mut target, false);
        let all = [DOWN, Some((4, true)), Some((4, false)), ours(b'D'), UP];
        assert_eq!(sent(&from), all);
        assert!(is_free(&target));

        // Alone and short.
        own(&mut target, true);
        own(&mut target, false);
        assert_eq!(sent(&from), [DOWN, UP]);
        // A click with it.
        own(&mut target, true);
        target.go_through(false);
        target.go_through(false);
        assert_eq!(target.modifiers(false), 4);
        own(&mut target, false);
        assert_eq!(sent(&from), [DOWN, UP]);
        assert!(is_free(&target));
    }

    /// Each of these changes the display, and everything there is let go at that.
    #[test]
    fn held_through_a_change_of_display_it_stays_ours() {
        for through in [false, true] {
            let (mut target, from) = listening();
            assert!(key(&mut target, A, false, true));
            own(&mut target, true);
            if through {
                target.go_through(false);
            }
            sent(&from);
            for _ in 0..3 {
                tap(&mut target, D);
                target.release();
                // Still held, and it doesn't begin again.
                assert!(key(&mut target, A, false, true));
                own(&mut target, true);
                assert_eq!(sent(&from), [ours(b'D'), None]);
            }
            assert_eq!(target.modifiers(false), 0);
            own(&mut target, false);
            assert!(key(&mut target, A, false, false));
            assert_eq!(sent(&from), []);
            assert!(is_free(&target));
        }
    }

    #[test]
    fn with_another_modifier_it_is_a_usual_key() {
        let (mut target, from) = listening();
        assert!(key(&mut target, SHIFT, false, true));
        own(&mut target, true);
        tap(&mut target, D);
        assert!(key(&mut target, SHIFT, false, false));
        own(&mut target, false);
        own(&mut target, true);
        assert!(key(&mut target, CONTROL, false, true));
        tap(&mut target, D);
        assert!(key(&mut target, CONTROL, false, false));
        own(&mut target, false);
        let all = [
            Some((0xE1, true)),
            DOWN,
            Some((7, true)),
            Some((7, false)),
            Some((0xE1, false)),
            UP,
            DOWN,
            Some((0xE0, true)),
            Some((7, true)),
            Some((7, false)),
            Some((0xE0, false)),
            UP,
        ];
        assert_eq!(sent(&from), all);
        assert!(is_free(&target));
    }

    /// The Insert key, and Caps Lock.
    #[test]
    fn narrators_own_keys_come_first() {
        for (code, extended, usage) in [(0x3A, false, CAPS_LOCK), (0x52, true, INSERT)] {
            let (mut target, from) = listening();
            key(&mut target, code, extended, true);
            own(&mut target, true);
            assert_eq!(target.own.phase, Phase::Through, "no list comes");
            tap(&mut target, D);
            own(&mut target, false);
            key(&mut target, code, extended, false);
            let usual = [Some((7, true)), Some((7, false))];
            let told = [
                &[Some((usage, true)), DOWN][..],
                &usual,
                &[UP, Some((usage, false))],
            ];
            assert_eq!(sent(&from), told.concat());
            assert!(is_free(&target));

            // Held after ours, before the list and in it.
            own(&mut target, true);
            key(&mut target, code, extended, true);
            tap(&mut target, D);
            key(&mut target, code, extended, false);
            own(&mut target, false);
            assert!(!sent(&from).contains(&ours(b'D')));
            own(&mut target, true);
            long(&mut target);
            key(&mut target, code, extended, true);
            tap(&mut target, D);
            key(&mut target, code, extended, false);
            tap(&mut target, D);
            own(&mut target, false);
            assert_eq!(sent(&from), [None, LIST, ours(b'D'), NO_LIST]);
            assert!(is_free(&target));

            // Over an open panel they are Windows' own.
            target.switch(false);
            sent(&from);
            assert!(!key(&mut target, code, extended, true));
            assert!(!key(&mut target, ALT, true, true));
            assert!(!key(&mut target, D, false, true) && !key(&mut target, D, false, false));
            assert!(!key(&mut target, ALT, true, false));
            assert!(!key(&mut target, code, extended, false));
            assert_eq!(sent(&from), []);
            assert!(is_free(&target));
        }
    }

    #[test]
    fn let_go_over_another_window_it_is_up() {
        for through in [false, true] {
            let (mut target, from) = listening();
            own(&mut target, true);
            if through {
                tap(&mut target, A);
            } else {
                long(&mut target);
            }
            sent(&from);
            target.pass_by(ALT, true, false);
            assert_eq!(sent(&from), [if through { UP } else { NO_LIST }]);
            assert!(is_free(&target));
            tap(&mut target, D);
            assert_eq!(sent(&from), [Some((7, true)), Some((7, false))]);
        }
    }

    #[test]
    fn nothing_stays_pressed_there_while_the_list_shows() {
        let (mut target, from) = listening();
        assert!(key(&mut target, A, false, true));
        own(&mut target, true);
        long(&mut target);
        assert_eq!(sent(&from), [Some((4, true)), None, LIST]);
        // The app takes the keys too. Others do nothing, and one that was down before ends for nobody.
        target.switch(false);
        assert!(key(&mut target, A, false, false));
        for code in [A, SHIFT, CONTROL] {
            tap(&mut target, code);
        }
        own(&mut target, true);
        assert_eq!(target.own.phase, Phase::Listed);
        assert_eq!(sent(&from), [None]);
        // It stays until the app says so: the letter may have nothing to do.
        tap(&mut target, D);
        assert_eq!(sent(&from), [ours(b'D')]);
        target.close_list();
        target.switch(true);
        tap(&mut target, D);
        target.wait();
        own(&mut target, false);
        assert_eq!(sent(&from), [NO_LIST, ours(b'D')]);
        assert!(is_free(&target));

        // Letting go closes it.
        own(&mut target, true);
        long(&mut target);
        own(&mut target, false);
        assert_eq!(sent(&from), [None, LIST, NO_LIST]);
        assert!(is_free(&target));

        // Windows holds it for the person, and it is pressed again.
        own(&mut target, true);
        long(&mut target);
        target.own.last -= 2 * REPEATS_WITHIN;
        own(&mut target, true);
        own(&mut target, false);
        assert_eq!(sent(&from), [None, LIST, NO_LIST]);
        assert!(is_free(&target));
    }

    #[test]
    fn over_an_open_panel_it_works_and_nothing_goes_there() {
        let (mut target, from) = listening();
        target.switch(false);
        sent(&from);
        own(&mut target, true);
        tap(&mut target, D);
        assert!(!key(&mut target, A, false, true) && !key(&mut target, A, false, false));
        target.go_through(false);
        own(&mut target, false);
        own(&mut target, true);
        own(&mut target, false);
        assert_eq!(sent(&from), [ours(b'D')]);
        own(&mut target, true);
        long(&mut target);
        own(&mut target, false);
        assert!(is_free(&target));

        // Not while the app asks something.
        target.take_own_key(false);
        assert!(!key(&mut target, ALT, true, true) && !key(&mut target, D, false, true));
        assert!(!key(&mut target, D, false, false) && !key(&mut target, ALT, true, false));
        assert!(is_free(&target));
    }

    #[test]
    fn whatever_comes_in_between_it_has_to_be_pressed_anew() {
        for (what, how) in [
            ("a question", 0),
            ("the window lost the front", 1),
            ("another choice", 2),
        ] {
            for phase in 0..3 {
                let (mut target, from) = listening();
                own(&mut target, true);
                match phase {
                    1 => long(&mut target),
                    2 => tap(&mut target, A),
                    _ => {}
                }
                match how {
                    0 => {
                        target.take_own_key(false);
                        target.take_own_key(true);
                    }
                    1 => {
                        target.forget_own_key();
                        target.held.clear();
                    }
                    _ => target.choose_own_key(Some(OwnKey::Off)),
                }
                let told = sent(&from);
                assert_eq!(told.contains(&NO_LIST), phase == 1, "{what}");
                assert_eq!(target.own.phase, Phase::Up, "{what}");
                assert_eq!(target.modifiers(false), 0, "{what}");
                own(&mut target, true);
                tap(&mut target, D);
                own(&mut target, false);
                let all = [Some((7, true)), Some((7, false))];
                assert_eq!(sent(&from), all, "{what}: it is a usual D");
                assert!(is_free(&target), "{what}");
            }
        }
    }

    #[test]
    fn it_can_be_another_key_or_none() {
        let (mut target, from) = listening();
        target.own.writes = true;
        own(&mut target, true);
        own(&mut target, false);
        assert_eq!(sent(&from), [DOWN, UP], "it types");
        assert!(key(&mut target, CONTROL, true, true));
        tap(&mut target, D);
        assert!(key(&mut target, CONTROL, true, false));
        assert_eq!(sent(&from), [ours(b'D')]);
        // Chosen is chosen, whatever the keyboard writes. The Control of AltGr reaches nobody.
        target.choose_own_key(Some(OwnKey::RightAlt));
        assert!(key(&mut target, 0x21D, false, true));
        own(&mut target, true);
        tap(&mut target, D);
        assert!(key(&mut target, 0x21D, false, false));
        own(&mut target, false);
        assert_eq!(sent(&from), [ours(b'D')]);
        target.choose_own_key(Some(OwnKey::Off));
        own(&mut target, true);
        tap(&mut target, D);
        own(&mut target, false);
        assert_eq!(sent(&from), [DOWN, Some((7, true)), Some((7, false)), UP]);
        assert!(is_free(&target));
    }

    #[test]
    fn digits_count_by_place_and_letters_by_name() {
        assert_eq!(letter(0x1E, 0), Some(b'1'));
        assert_eq!(letter(0x26, 0), Some(b'9'));
        assert_eq!(letter(0x61, 0), Some(b'9'));
        assert_eq!((letter(0x27, 0x30), letter(0x62, 0x60)), (None, None));
        // M on a French keyboard is beside L.
        assert_eq!(letter(0x33, u32::from(b'M')), Some(b'M'));
        assert_eq!(letter(0x10, 0xBC), None);
        assert_eq!(letter(0x04, u32::from(b'A')), None);
    }

    /// Only on GitHub's machines: loading a keyboard adds it to the person's list.
    #[test]
    fn windows_knows_which_keyboards_write_with_the_right_alt() {
        if std::env::var_os("GITHUB_ACTIONS").is_none() {
            return;
        }
        for (name, writes) in [
            ("00000409", false),
            ("00000804", false),
            ("00000401", false),
            ("00000419", false),
            ("00000809", true),
            ("00000407", true),
            ("0000040C", true),
            ("00000415", true),
            ("00020409", true),
        ] {
            let layout =
                unsafe { LoadKeyboardLayoutW(&HSTRING::from(name), KLF_NOTELLSHELL) }.unwrap();
            let written = written_with_right_alt(layout).collect::<String>();
            println!("{name}: {written}");
            assert_eq!(writes_with_right_alt(layout), writes, "{name}");
            if name == "00000401" {
                // Arabic: the key keeps the name that is printed on it.
                let named = unsafe {
                    MapVirtualKeyExW(
                        D,
                        windows::Win32::UI::Input::KeyboardAndMouse::MAPVK_VSC_TO_VK,
                        Some(layout),
                    )
                };
                assert_eq!(letter(7, named), Some(b'D'));
            }
        }
    }
}
