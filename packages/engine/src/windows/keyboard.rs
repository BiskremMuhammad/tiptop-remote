//! While another computer is in front, every key goes there: also Alt+Tab and the Windows key, which Windows would keep for
//! itself. Only a low-level hook sees those first. Windows allows no program to take Ctrl+Alt+Del.

mod own_key;

use std::{
    cell::Cell,
    collections::BTreeSet,
    sync::{Mutex, PoisonError, mpsc},
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

use windows::Win32::{
    Foundation::{HWND, LPARAM, LRESULT, WPARAM},
    System::Threading::GetCurrentThreadId,
    UI::{
        Accessibility::{HWINEVENTHOOK, SetWinEventHook, UnhookWinEvent},
        Input::KeyboardAndMouse::{
            GetAsyncKeyState, GetKeyState, INPUT, INPUT_0, INPUT_KEYBOARD, KEYBD_EVENT_FLAGS,
            KEYBDINPUT, KEYEVENTF_KEYUP, SendInput, VIRTUAL_KEY, VK_CAPITAL, VK_LBUTTON,
            VK_RBUTTON,
        },
        WindowsAndMessaging::*,
    },
};

use super::scancodes::{swap, usage};
use crate::message::{Key, modifier};
pub use own_key::OwnKey;
use own_key::{Own, Phase};

/// What the hook tells its owner.
pub enum Pressed {
    Key(Key),
    /// Windows showed something of its own, such as the lock screen, and may have kept the release of a key.
    LostTrack,
    /// Ctrl+Alt+Shift+T, which works on every keyboard, also for whoever has no mouse. `LostTrack` came right before.
    Controls,
    /// Our own key with one of our letters, or with 1 to 9.
    Shortcut(u8),
    /// The list of them shows, or goes. `LostTrack` came right before it shows.
    List(bool),
}

const CAPS_LOCK: u16 = 0x39;
const T: u16 = 0x17;
const WINDOWS_KEYS: [u16; 2] = [0xE3, 0xE7];
/// The Control that Windows presses along with AltGr. It has no usage, so this stands for it.
const ALT_GR_CONTROL: (u32, u16) = (0x21D, u16::MAX);

/// A key that no keyboard has and that does nothing.
const NOTHING: VIRTUAL_KEY = VIRTUAL_KEY(0xFF);
/// Marks it as pressed by us.
const BY_US: usize = 0x5469_7074;

struct Target {
    window: isize,
    /// Off while the app itself asks something: then every key is Windows' own.
    is_on: bool,
    /// Whoever got a key's press also gets its repeats and its release, whatever is switched meanwhile. These are down for the other
    /// computer,
    held: BTreeSet<u16>,
    /// these for Windows, pressed while it was off,
    windows: BTreeSet<u16>,
    /// and these for nobody any more: they were held when it was turned off. An Enter meant for the other computer must not answer
    /// the app's question by repeating.
    dropped: BTreeSet<u16>,
    last: Instant,
    alt_is_command: bool,
    /// A key went over as another one. Only that, never which.
    has_swapped: bool,
    own: Own,
    /// The Windows key that is down and was pressed alone. As long as `held` hasn't got it, the other computer doesn't know: it may be for
    /// our zoom.
    windows_key: Option<u16>,
    /// It was. Let go now, it says nothing there, or the Start menu would open.
    is_spent: bool,
    send: Box<dyn Fn(Pressed) + Send>,
}

/// Windows calls the hook without saying for whom, and there is only one keyboard.
static TARGET: Mutex<Option<Target>> = Mutex::new(None);

pub struct KeyboardHook {
    thread: Option<JoinHandle<()>>,
    id: u32,
}

impl KeyboardHook {
    /// `send` gets every key pressed while `window` is in front, and nobody else does. It must be quick: all typing on this PC
    /// waits for it.
    pub fn start(
        window: isize,
        alt_is_command: bool,
        send: impl Fn(Pressed) + Send + 'static,
    ) -> Option<Self> {
        *target() = Some(Target {
            window,
            is_on: true,
            held: BTreeSet::new(),
            windows: BTreeSet::new(),
            dropped: BTreeSet::new(),
            last: Instant::now(),
            alt_is_command,
            has_swapped: false,
            own: Own::new(),
            windows_key: None,
            is_spent: false,
            send: Box::new(send),
        });
        let (tell, started) = mpsc::channel();
        // Windows calls it on the thread that asked, which must be free to answer.
        let thread = thread::Builder::new()
            .name("tiptop-keyboard".into())
            .spawn(move || unsafe {
                let hook = SetWindowsHookExW(WH_KEYBOARD_LL, Some(on_key), None, 0);
                let _ = tell.send(hook.is_ok().then(|| GetCurrentThreadId()));
                let Ok(hook) = hook else { return };
                let switched = SetWinEventHook(
                    EVENT_SYSTEM_DESKTOPSWITCH,
                    EVENT_SYSTEM_DESKTOPSWITCH,
                    None,
                    Some(on_switch),
                    0,
                    0,
                    WINEVENT_OUTOFCONTEXT,
                );
                let mut message = MSG::default();
                while GetMessageW(&mut message, None, 0, 0).as_bool() {
                    DispatchMessageW(&message);
                }
                let _ = UnhookWinEvent(switched);
                let _ = UnhookWindowsHookEx(hook);
            })
            .ok()?;
        match started.recv() {
            Ok(Some(id)) => Some(Self {
                thread: Some(thread),
                id,
            }),
            _ => {
                *target() = None;
                None
            }
        }
    }

    /// What is held for the other computer, for its clicks. Windows doesn't know: the hook keeps those keys from it.
    pub fn modifiers() -> u8 {
        target()
            .as_ref()
            .map_or(0, |target| target.modifiers(is_caps_lock_on()))
    }

    /// Whether the Windows key is held and nothing else with it: what the mouse does now is ours then, and that press of the key too.
    pub fn take_zoom_key() -> bool {
        target().as_mut().is_some_and(Target::take_zoom_key)
    }

    /// The wheel turned over the tips. Whether a Windows key is held. If so, letting it go opens no Start menu here.
    pub fn turned() -> bool {
        // Not while the target is taken: the hook hears of the key below too.
        let (is_held, opens_start) = target().as_ref().map_or((false, false), Target::turned);
        if opens_start {
            unsafe { SendInput(&nothing(), size_of::<INPUT>() as i32) };
        }
        is_held
    }

    /// Whether a Windows key is still down that isn't for the other computer.
    pub fn has_idle_windows_key() -> bool {
        target().as_ref().is_some_and(Target::has_idle_windows_key)
    }

    /// Whether a key went over as another one since this began, because Alt works as Command.
    pub fn has_swapped() -> bool {
        target().as_ref().is_some_and(|target| target.has_swapped)
    }

    /// Since the last key that went to the other computer. Windows may not count those as use of this PC.
    pub fn quiet() -> Duration {
        target()
            .as_ref()
            .map_or(Duration::MAX, |target| target.last.elapsed())
    }

    /// Whether keys go to the other computer. Turning it off also releases everything there, and no key gets in between.
    pub fn take_keys(on: bool) {
        if let Some(target) = &mut *target() {
            target.switch(on);
        }
    }

    /// Works at once. Nothing stays pressed there under its old name.
    pub fn set_alt_is_command(on: bool) {
        if let Some(target) = &mut *target() {
            target.set_alt_is_command(on);
        }
    }

    /// Everything there is let go, and what is still down here does nothing more until it is pressed anew. Only the key for shortcuts stays
    /// ours, so that the next letter with it doesn't go there.
    pub fn let_go() {
        if let Some(target) = &mut *target() {
            target.release();
        }
    }

    /// The window lost the keyboard: nothing is held any more.
    pub fn forget_held() {
        if let Some(target) = &mut *target() {
            target.forget_own_key();
            target.windows_key = None;
            target.held.clear();
        }
    }

    /// The key for our shortcuts. Nothing: as the keyboard in use needs it.
    pub fn choose_own_key(chosen: Option<OwnKey>) {
        if let Some(target) = &mut *target() {
            target.choose_own_key(chosen);
        }
    }

    /// Whether our own key works. It also does while keys are Windows' own, but not while the app asks something.
    pub fn take_own_key(on: bool) {
        if let Some(target) = &mut *target() {
            target.take_own_key(on);
        }
    }

    /// What it is as long as nobody chose.
    pub fn own_key_without_choice(window: isize) -> OwnKey {
        own_key::without_choice(HWND(window as *mut _))
    }

    /// The list was closed here.
    pub fn close_list() {
        if let Some(target) = &mut *target() {
            target.close_list();
        }
    }

    /// Before a click or the wheel goes to the other computer: with our own key or the Windows key held it is one with that key.
    pub fn go_through() {
        if let Some(target) = &mut *target() {
            target.go_through(is_caps_lock_on());
            target.tell_windows_key(is_caps_lock_on());
        }
    }
}

impl Drop for KeyboardHook {
    fn drop(&mut self) {
        *target() = None;
        let _ = unsafe { PostThreadMessageW(self.id, WM_QUIT, WPARAM(0), LPARAM(0)) };
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

fn target() -> std::sync::MutexGuard<'static, Option<Target>> {
    TARGET.lock().unwrap_or_else(PoisonError::into_inner)
}

fn is_caps_lock_on() -> bool {
    let state = unsafe { GetKeyState(VK_CAPITAL.0.into()) };
    state & 1 != 0
}

/// Windows opens Start only if no other key came while the Windows key was down.
fn nothing() -> [INPUT; 2] {
    [KEYBD_EVENT_FLAGS(0), KEYEVENTF_KEYUP].map(|flags| INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 {
            ki: KEYBDINPUT {
                wVk: NOTHING,
                dwFlags: flags,
                dwExtraInfo: BY_US,
                ..Default::default()
            },
        },
    })
}

/// A drag there needs to know at once what is held with it. Without the wheel, whose drag may be ours.
fn is_dragging() -> bool {
    [VK_LBUTTON, VK_RBUTTON]
        .iter()
        .any(|button| unsafe { GetAsyncKeyState(button.0.into()) } < 0)
}

unsafe extern "system" fn on_key(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 {
        let event = unsafe { *(lparam.0 as *const KBDLLHOOKSTRUCT) };
        if (event.vkCode, event.dwExtraInfo) == (NOTHING.0.into(), BY_US) {
            return unsafe { CallNextHookEx(None, code, wparam, lparam) };
        }
        let front = unsafe { GetForegroundWindow() };
        let (code, extended) = (event.scanCode, event.flags.contains(LLKHF_EXTENDED));
        let down = !event.flags.contains(LLKHF_UP);
        if let Some(target) = &mut *target() {
            if front != HWND(target.window as *mut _) {
                target.pass_by(code, extended, down);
            } else {
                if down && target.own.phase == Phase::Up {
                    target.own.look_at_keyboard(front);
                }
                let caps_lock = is_caps_lock_on();
                let is_ours = target
                    .own_key(code, extended, down, event.vkCode, caps_lock)
                    .unwrap_or_else(|| target.take(code, extended, down, caps_lock));
                if let Phase::Waiting(_) = target.own.phase {
                    start_waiting();
                }
                if is_ours {
                    return LRESULT(1);
                }
            }
        }
    }
    unsafe { CallNextHookEx(None, code, wparam, lparam) }
}

thread_local! {
    /// While our own key is held alone. Windows runs it on the thread that asked, which is the hook's.
    static CLOCK: Cell<usize> = const { Cell::new(0) };
}

fn start_waiting() {
    if CLOCK.get() == 0 {
        CLOCK.set(unsafe { SetTimer(None, 0, 25, Some(on_time)) });
    }
}

unsafe extern "system" fn on_time(_: HWND, _: u32, id: usize, _: u32) {
    let mut target = target();
    if let Some(target) = &mut *target {
        target.wait();
        if let Phase::Waiting(_) = target.own.phase {
            return;
        }
    }
    let _ = unsafe { KillTimer(None, id) };
    CLOCK.set(0);
}

unsafe extern "system" fn on_switch(
    _: HWINEVENTHOOK,
    _: u32,
    _: HWND,
    _: i32,
    _: i32,
    _: u32,
    _: u32,
) {
    if let Some(target) = &mut *target() {
        target.forget_own_key();
        target.windows_key = None;
        target.held.clear();
        target.windows.clear();
        target.dropped.clear();
        (target.send)(Pressed::LostTrack);
    }
}

impl Target {
    /// `false`: the key is Windows' own.
    fn take(&mut self, code: u32, extended: bool, down: bool, caps_lock: bool) -> bool {
        let Some(usage) = usage(code, extended) else {
            // It must not reach the other computer, and Windows only together with its AltGr.
            return code == ALT_GR_CONTROL.0 && !self.is_windows_own(ALT_GR_CONTROL.1, down);
        };
        if self.dropped.contains(&usage) {
            if !down {
                self.dropped.remove(&usage);
            }
            return usage != CAPS_LOCK;
        }
        if self.is_windows_own(usage, down) {
            return false;
        }
        if WINDOWS_KEYS.contains(&usage)
            && let Some(is_ours) = self.hold_back(usage, down, caps_lock)
        {
            return is_ours;
        }
        if down {
            self.tell_windows_key(caps_lock);
        }
        // Pressed before this window was in front, such as the Enter that opened it: its release belongs there too.
        if !down && !self.held.contains(&usage) {
            return false;
        }
        if down && usage == T && self.is_shortcut_held() {
            // Also this T: nobody gets its repeats and its release.
            self.held.insert(usage);
            self.release();
            self.last = Instant::now();
            (self.send)(Pressed::Controls);
            return true;
        }
        let is_repeat = down && !self.held.insert(usage);
        if !down {
            self.held.remove(&usage);
        }
        self.last = Instant::now();
        let other = self.goes_as(usage);
        (self.send)(Pressed::Key(Key {
            usage: other,
            down,
            is_repeat,
            modifiers: self.modifiers(caps_lock),
        }));
        // Windows sees this one too, so its light is right and `caps_lock` stays true to it.
        usage != CAPS_LOCK
    }

    /// Everything pressed while it is off, until it is released.
    fn is_windows_own(&mut self, usage: u16, down: bool) -> bool {
        if !down {
            return self.windows.remove(&usage) || !self.is_on;
        }
        if !self.is_on {
            self.windows.insert(usage);
        }
        self.windows.contains(&usage)
    }

    /// Another window is in front. A key that is released there is no longer down here either.
    fn pass_by(&mut self, code: u32, extended: bool, down: bool) {
        let altgr = (code == ALT_GR_CONTROL.0).then_some(ALT_GR_CONTROL.1);
        if !down && let Some(usage) = usage(code, extended).or(altgr) {
            self.own_key_passed_by(usage);
            if self.windows_key == Some(usage) {
                self.windows_key = None;
            }
            self.windows.remove(&usage);
            self.dropped.remove(&usage);
        }
    }

    fn switch(&mut self, on: bool) {
        if self.is_on == on {
            return;
        }
        self.is_on = on;
        if !on {
            self.release();
        }
    }

    /// Lets go of everything there. What is still down here does nothing more until it is pressed anew.
    fn release(&mut self) {
        self.dropped.append(&mut self.held);
        self.dropped.extend(self.windows_key.take());
        self.own_key_released();
        (self.send)(Pressed::LostTrack);
    }

    fn set_alt_is_command(&mut self, on: bool) {
        if self.alt_is_command == on {
            return;
        }
        if !self.held.is_empty() || self.windows_key.is_some() {
            self.release();
        }
        self.alt_is_command = on;
    }

    /// Ctrl, Alt and Shift as they are printed, whatever Alt works as. Only the left Ctrl and Alt: the right Alt writes letters on many
    /// keyboards. A T that is already down doesn't count, and neither does this with a Windows key.
    fn is_shortcut_held(&self) -> bool {
        let has = |usage| self.held.contains(&usage);
        has(0xE0)
            && has(0xE2)
            && (has(0xE1) || has(0xE5))
            && ![0xE3, 0xE4, 0xE6, 0xE7, T].into_iter().any(has)
    }

    /// The Windows key alone, as it is printed. It waits for what follows. Nothing: it is a key like any other now.
    fn hold_back(&mut self, usage: u16, down: bool, caps_lock: bool) -> Option<bool> {
        if down && self.windows_key.is_none() && self.held.is_empty() && !is_dragging() {
            (self.windows_key, self.is_spent) = (Some(usage), false);
            self.last = Instant::now();
            return Some(true);
        }
        if self.windows_key != Some(usage) {
            return None;
        }
        if down {
            return (!self.held.contains(&usage)).then_some(true);
        }
        // Alone and nothing came: a usual tap, only later.
        if !self.is_spent {
            self.tell_windows_key(caps_lock);
        }
        self.windows_key = None;
        (!self.held.contains(&usage)).then_some(true)
    }

    /// Something for the other computer follows, so the Windows key goes ahead of it.
    fn tell_windows_key(&mut self, caps_lock: bool) {
        if let Some(usage) = self.windows_key
            && !self.held.contains(&usage)
        {
            self.tell(usage, true, caps_lock);
        }
    }

    fn take_zoom_key(&mut self) -> bool {
        let is_alone = self
            .windows_key
            .is_some_and(|key| self.held.iter().all(|held| *held == key));
        self.is_spent |= is_alone;
        is_alone
    }

    fn has_idle_windows_key(&self) -> bool {
        WINDOWS_KEYS
            .iter()
            .any(|key| self.windows.contains(key) || self.dropped.contains(key))
    }

    /// Whether a Windows key is held, and whether Windows knows of it.
    fn turned(&self) -> (bool, bool) {
        let is_known = WINDOWS_KEYS.iter().any(|key| self.windows.contains(key));
        (self.has_idle_windows_key(), is_known)
    }

    /// A key that was held back is pressed there, or let go.
    fn tell(&mut self, usage: u16, down: bool, caps_lock: bool) {
        if down {
            self.held.insert(usage);
        } else {
            self.held.remove(&usage);
        }
        let other = self.goes_as(usage);
        (self.send)(Pressed::Key(Key {
            usage: other,
            down,
            is_repeat: false,
            modifiers: self.modifiers(caps_lock),
        }));
    }

    fn goes_as(&mut self, usage: u16) -> u16 {
        let other = self.change(usage);
        self.has_swapped |= other != usage;
        other
    }

    fn change(&self, usage: u16) -> u16 {
        if self.alt_is_command {
            swap(usage)
        } else {
            usage
        }
    }

    fn modifiers(&self, caps_lock: bool) -> u8 {
        self.held.iter().fold(
            if caps_lock { modifier::CAPS_LOCK } else { 0 },
            |sum, held| {
                sum | match self.change(*held) {
                    0xE1 | 0xE5 => modifier::SHIFT,
                    0xE0 | 0xE4 => modifier::CONTROL,
                    0xE2 | 0xE6 => modifier::OPTION,
                    0xE3 | 0xE7 => modifier::COMMAND,
                    _ => 0,
                }
            },
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const ENTER: u32 = 0x1C;
    pub const A: u32 = 0x1E;

    /// Not for the other computer: one of our letters, or alone the list.
    pub const OURS: u16 = 0x1000;

    /// What the other computer gets: usage, and whether it is down. `None`: everything is released.
    pub fn listening() -> (Target, mpsc::Receiver<Option<(u16, bool)>>) {
        let (send, sent) = mpsc::channel();
        let target = Target {
            window: 0,
            is_on: true,
            held: BTreeSet::new(),
            windows: BTreeSet::new(),
            dropped: BTreeSet::new(),
            last: Instant::now(),
            alt_is_command: false,
            has_swapped: false,
            own: Own::new(),
            windows_key: None,
            is_spent: false,
            send: Box::new(move |pressed| {
                let _ = send.send(match pressed {
                    Pressed::Key(key) => Some((key.usage, key.down)),
                    Pressed::LostTrack => None,
                    Pressed::Controls => Some((0, true)),
                    Pressed::Shortcut(letter) => Some((OURS + u16::from(letter), true)),
                    Pressed::List(shows) => Some((OURS, shows)),
                });
            }),
        };
        (target, sent)
    }

    #[test]
    fn while_the_app_asks_every_new_key_is_windows_own() {
        let (mut target, sent) = listening();
        let key = |target: &mut Target, code, down| target.take(code, false, down, false);
        target.switch(true);
        assert!(sent.try_iter().next().is_none(), "it was on already");
        assert!(key(&mut target, ENTER, true));
        target.switch(false);
        target.switch(false);
        assert_eq!(target.modifiers(false), 0);
        assert_eq!(
            sent.try_iter().collect::<Vec<_>>(),
            [Some((0x28, true)), None]
        );

        // The Enter that is still down answers nothing here. Pressed anew, it does.
        assert!(key(&mut target, ENTER, true));
        assert!(key(&mut target, ENTER, false));
        for down in [true, true, false, true] {
            assert!(!key(&mut target, ENTER, down));
        }
        assert!(!key(&mut target, 0x21D, true), "AltGr works in the app");

        // What is still down from there stays Windows', and everything else goes to the other computer again.
        target.switch(true);
        assert!(!key(&mut target, ENTER, true));
        assert!(!key(&mut target, ENTER, false));
        assert!(!key(&mut target, 0x21D, false), "or Control stays pressed");
        assert!(sent.try_iter().next().is_none());
        assert!(key(&mut target, 0x21D, true));
        for (code, down) in [(ENTER, true), (ENTER, false), (A, true)] {
            assert!(key(&mut target, code, down));
        }
        let all = [Some((0x28, true)), Some((0x28, false)), Some((0x04, true))];
        assert_eq!(sent.try_iter().collect::<Vec<_>>(), all);
    }

    pub const CONTROL: u32 = 0x1D;
    const ALT: u32 = 0x38;
    pub const SHIFT: u32 = 0x2A;
    const LETTER_T: u32 = 0x14;

    #[test]
    fn the_shortcut_releases_everything_there_and_its_t_never_arrives() {
        let (mut target, sent) = listening();
        for code in [A, CONTROL, ALT, SHIFT] {
            assert!(target.take(code, false, true, false));
        }
        assert_eq!(sent.try_iter().count(), 4);
        assert!(target.take(LETTER_T, false, true, false));
        let asked = [None, Some((0, true))];
        assert_eq!(sent.try_iter().collect::<Vec<_>>(), asked);
        // Repeats and releases reach nobody, before the app takes the keys and after.
        assert!(target.take(LETTER_T, false, true, false));
        target.switch(false);
        for code in [LETTER_T, A, SHIFT, ALT, CONTROL] {
            assert!(target.take(code, false, false, false));
        }
        target.switch(true);
        assert_eq!(sent.try_iter().collect::<Vec<_>>(), [None]);
        assert!(target.held.is_empty() && target.dropped.is_empty());
        assert!(target.take(LETTER_T, false, true, false));
        assert_eq!(sent.try_iter().collect::<Vec<_>>(), [Some((T, true))]);
    }

    #[test]
    fn everything_like_the_shortcut_goes_to_the_other_computer() {
        for (keys, why) in [
            (&[(CONTROL, false), (ALT, false)][..], "no Shift"),
            (&[(CONTROL, false), (SHIFT, false)], "no Alt"),
            (&[(SHIFT, false), (0x21D, false), (ALT, true)], "AltGr"),
            (
                &[(CONTROL, false), (SHIFT, false), (ALT, true)],
                "right Alt",
            ),
            (
                &[(CONTROL, true), (SHIFT, false), (ALT, false)],
                "right Ctrl",
            ),
            (
                &[(CONTROL, false), (ALT, false), (SHIFT, false), (0x5B, true)],
                "with Windows",
            ),
            (
                &[
                    (LETTER_T, false),
                    (CONTROL, false),
                    (ALT, false),
                    (SHIFT, false),
                ],
                "T was first",
            ),
        ] {
            let (mut target, sent) = listening();
            for (code, extended) in keys {
                target.take(*code, *extended, true, false);
            }
            assert!(target.take(LETTER_T, false, true, false), "{why}");
            let sent: Vec<_> = sent.try_iter().collect();
            assert!(!sent.contains(&None), "{why}");
            assert_eq!(sent.last(), Some(&Some((T, true))), "{why}");
        }
    }

    const LEFT_WINDOWS: u32 = 0x5B;

    #[test]
    fn only_a_windows_key_alone_zooms() {
        for (keys, zooms) in [
            (&[(LEFT_WINDOWS, true)][..], true),
            (&[(0x5C, true)], true),
            (&[], false),
            (&[(CONTROL, false)], false),
            (&[(ALT, false)], false),
            (&[(CONTROL, false), (ALT, false)], false),
            (&[(LEFT_WINDOWS, true), (0x5C, true)], false),
            (&[(LEFT_WINDOWS, true), (SHIFT, false)], false),
            (&[(CONTROL, false), (LEFT_WINDOWS, true)], false),
        ] {
            let (mut target, _sent) = listening();
            // As it is printed, whatever Alt works as.
            target.set_alt_is_command(true);
            for (code, extended) in keys {
                assert!(target.take(*code, *extended, true, false));
            }
            assert_eq!(target.take_zoom_key(), zooms, "{keys:?}");
            target.switch(false);
            assert!(!target.take_zoom_key());
        }
    }

    #[test]
    fn a_windows_key_that_zoomed_never_arrives_and_any_other_does() {
        const DOWN: Option<(u16, bool)> = Some((0xE3, true));
        const UP: Option<(u16, bool)> = Some((0xE3, false));
        let (mut target, sent) = listening();
        let windows = |target: &mut Target, down| {
            assert!(target.take(LEFT_WINDOWS, true, down, false), "not here");
        };
        let is_free = |target: &Target| {
            target.windows_key.is_none() && target.held.is_empty() && target.dropped.is_empty()
        };
        // Held and turned: nobody hears of it.
        windows(&mut target, true);
        windows(&mut target, true);
        assert!(target.take_zoom_key() && target.take_zoom_key());
        assert_eq!(target.modifiers(false), 0);
        windows(&mut target, false);
        assert_eq!(sent.try_iter().count(), 0);
        assert!(is_free(&target));

        // The next one is a tap again.
        windows(&mut target, true);
        windows(&mut target, false);
        assert_eq!(sent.try_iter().collect::<Vec<_>>(), [DOWN, UP]);
        assert!(is_free(&target));

        // With a letter it goes there first, also after a zoom. Once the letter is up, it zooms again.
        for zooms in [false, true] {
            windows(&mut target, true);
            assert!(!zooms || target.take_zoom_key());
            assert!(target.take(A, false, true, false));
            assert!(!target.take_zoom_key());
            assert!(target.take(A, false, false, false));
            assert!(target.take_zoom_key());
            windows(&mut target, false);
            let all = [DOWN, Some((0x04, true)), Some((0x04, false)), UP];
            assert_eq!(sent.try_iter().collect::<Vec<_>>(), all);
            assert!(is_free(&target));
        }

        // A click with it.
        windows(&mut target, true);
        target.tell_windows_key(false);
        target.tell_windows_key(false);
        assert_eq!(target.modifiers(false), modifier::COMMAND);
        windows(&mut target, false);
        assert_eq!(sent.try_iter().collect::<Vec<_>>(), [DOWN, UP]);

        // With another key before it, it is a usual one at once.
        assert!(target.take(SHIFT, false, true, false));
        windows(&mut target, true);
        assert_eq!(sent.try_iter().last(), Some(DOWN));
        windows(&mut target, false);
        assert!(target.take(SHIFT, false, false, false));
        assert!(is_free(&target));
    }

    #[test]
    fn over_the_tips_the_windows_key_is_windows_own_until_the_wheel_turns() {
        const LEFT: (u32, bool) = (LEFT_WINDOWS, true);
        const L: (u32, bool) = (0x26, false);
        let (mut target, sent) = listening();
        let passes = |target: &mut Target, (code, extended): (u32, bool), down| {
            !target.take(code, extended, down, false)
        };
        target.switch(false);
        assert_eq!(sent.try_iter().count(), 1);
        assert_eq!(target.turned(), (false, false), "without the key");
        // Windows gets all of Win+L, and all of the key alone, which opens Start.
        for keys in [&[LEFT, L][..], &[LEFT]] {
            for key in keys {
                assert!(passes(&mut target, *key, true));
            }
            for key in keys.iter().rev() {
                assert!(passes(&mut target, *key, false));
            }
        }
        assert_eq!(target.turned(), (false, false), "the key is up again");

        // With the wheel, another key has to come before it goes up. It closes the tips.
        assert!(passes(&mut target, LEFT, true));
        assert_eq!(target.turned(), (true, true));
        target.switch(true);
        assert!(passes(&mut target, LEFT, true));
        assert!(target.has_idle_windows_key() && !target.take_zoom_key());
        assert!(passes(&mut target, LEFT, false));
        assert!(!target.has_idle_windows_key());
        assert_eq!(sent.try_iter().count(), 0);
        assert!(!passes(&mut target, LEFT, true));
        assert!(target.take_zoom_key());

        // Down since before the tips: Windows never heard of it, so nothing opens.
        target.switch(false);
        assert_eq!(target.turned(), (true, false));
        assert!(!passes(&mut target, LEFT, false));
        assert_eq!(target.turned(), (false, false));
    }

    #[test]
    fn the_key_that_keeps_start_closed_is_one_that_our_own_hook_leaves_alone() {
        let keys = nothing().map(|event| unsafe { event.Anonymous.ki });
        for key in keys {
            assert_eq!((key.wVk, key.dwExtraInfo), (NOTHING, BY_US));
        }
        assert_eq!(
            keys.map(|key| key.dwFlags),
            [KEYBD_EVENT_FLAGS(0), KEYEVENTF_KEYUP]
        );
    }

    #[test]
    fn whatever_comes_in_between_a_windows_key_has_to_be_pressed_anew() {
        let changes: [fn(&mut Target); 3] = [
            Target::release,
            |target| {
                target.switch(false);
                target.switch(true);
            },
            |target| target.set_alt_is_command(!target.alt_is_command),
        ];
        for change in changes {
            let (mut target, sent) = listening();
            assert!(target.take(LEFT_WINDOWS, true, true, false));
            change(&mut target);
            assert!(!target.take_zoom_key());
            for down in [true, false] {
                assert!(target.take(LEFT_WINDOWS, true, down, false));
            }
            assert_eq!(sent.try_iter().collect::<Vec<_>>(), [None]);
            assert!(target.held.is_empty() && target.dropped.is_empty());
        }
        // Let go over another window.
        let (mut target, sent) = listening();
        assert!(target.take(LEFT_WINDOWS, true, true, false));
        target.pass_by(LEFT_WINDOWS, true, false);
        assert!(!target.take_zoom_key());
        assert_eq!(sent.try_iter().count(), 0);
    }

    #[test]
    fn alt_becomes_command_at_once_and_stays_pressed_under_no_name() {
        let (mut target, sent) = listening();
        target.set_alt_is_command(false);
        target.set_alt_is_command(true);
        assert!(sent.try_iter().next().is_none(), "nothing was held");
        assert!(target.take(ALT, false, true, false));
        target.set_alt_is_command(false);
        assert!(target.take(ALT, false, true, false), "it is still down");
        assert!(target.take(ALT, false, false, false));
        assert!(target.take(ALT, false, true, false));
        let all = [Some((0xE3, true)), None, Some((0xE2, true))];
        assert_eq!(sent.try_iter().collect::<Vec<_>>(), all);
    }

    #[test]
    fn it_knows_whether_a_key_went_over_as_another_one() {
        for (is_command, code, extended, swaps) in [
            (true, ALT, false, true),
            (true, LEFT_WINDOWS, true, true),
            (true, A, false, false),
            (false, ALT, false, false),
            (false, LEFT_WINDOWS, true, false),
        ] {
            let (mut target, _sent) = listening();
            target.set_alt_is_command(is_command);
            target.switch(false);
            for down in [true, false] {
                target.take(code, extended, down, false);
            }
            assert!(!target.has_swapped, "it stayed here");
            target.switch(true);
            for down in [true, false] {
                target.take(code, extended, down, false);
            }
            assert_eq!(target.has_swapped, swaps, "{is_command} {code:#x}");
        }
    }

    #[test]
    fn a_key_released_over_another_window_is_not_down_any_more() {
        let (mut target, sent) = listening();
        assert!(target.take(ENTER, false, true, false));
        target.switch(false);
        assert!(!target.take(A, false, true, false));
        target.pass_by(ENTER, false, false);
        target.pass_by(A, false, false);
        assert!(!target.take(ENTER, false, true, false), "a new press");
        target.pass_by(ENTER, false, false);
        target.switch(true);
        sent.try_iter().for_each(drop);
        assert!(target.take(A, false, true, false));
        assert_eq!(sent.try_iter().collect::<Vec<_>>(), [Some((0x04, true))]);
    }

    #[test]
    fn alt_tab_reaches_the_other_computer_and_the_first_release_does_not() {
        let (send, sent) = mpsc::channel();
        let mut target = Target {
            window: 0,
            is_on: true,
            held: BTreeSet::new(),
            windows: BTreeSet::new(),
            dropped: BTreeSet::new(),
            last: Instant::now(),
            alt_is_command: true,
            has_swapped: false,
            own: Own::new(),
            windows_key: None,
            is_spent: false,
            send: Box::new(move |pressed| {
                if let Pressed::Key(key) = pressed {
                    let _ = send.send((key.usage, key.down, key.is_repeat, key.modifiers));
                }
            }),
        };
        // Enter was pressed before.
        assert!(!target.take(0x1C, false, false, false));
        assert!(target.take(0x38, false, true, false));
        assert_eq!(target.modifiers(false), 8, "a click now is a Command-click");
        assert!(target.take(0x0F, false, true, false));
        assert!(target.take(0x0F, false, true, true));
        assert!(target.take(0x0F, false, false, false));
        assert!(target.take(0x38, false, false, false));
        assert!(target.take(0x21D, false, true, false));
        assert!(!target.take(0x3A, false, true, false));
        assert_eq!(
            sent.try_iter().collect::<Vec<_>>(),
            [
                (0xE3, true, false, 8),
                (0x2B, true, false, 8),
                (0x2B, true, true, 8 | 16),
                (0x2B, false, false, 8),
                (0xE3, false, false, 0),
                (0x39, true, false, 0),
            ]
        );
    }
}
