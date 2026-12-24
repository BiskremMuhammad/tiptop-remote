//! While another computer is in front, every key goes there: also Alt+Tab and the Windows key, which Windows would keep for
//! itself. Only a low-level hook sees those first. Windows allows no program to take Ctrl+Alt+Del.

use std::{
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
        Input::KeyboardAndMouse::{GetKeyState, VK_CAPITAL},
        WindowsAndMessaging::*,
    },
};

use super::scancodes::{swap, usage};
use crate::message::{Key, modifier};

/// What the hook tells its owner.
pub enum Pressed {
    Key(Key),
    /// Windows showed something of its own, such as the lock screen, and may have kept the release of a key.
    LostTrack,
}

const CAPS_LOCK: u16 = 0x39;

struct Target {
    window: isize,
    held: BTreeSet<u16>,
    last: Instant,
    alt_is_command: bool,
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
            held: BTreeSet::new(),
            last: Instant::now(),
            alt_is_command,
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

    /// Since the last key that went to the other computer. Windows may not count those as use of this PC.
    pub fn quiet() -> Duration {
        target()
            .as_ref()
            .map_or(Duration::MAX, |target| target.last.elapsed())
    }

    /// The window lost the keyboard: nothing is held any more.
    pub fn forget_held() {
        if let Some(target) = &mut *target() {
            target.held.clear();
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

unsafe extern "system" fn on_key(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 {
        let event = unsafe { *(lparam.0 as *const KBDLLHOOKSTRUCT) };
        let front = unsafe { GetForegroundWindow() };
        if let Some(target) = &mut *target()
            && front == HWND(target.window as *mut _)
            && target.take(
                event.scanCode,
                event.flags.contains(LLKHF_EXTENDED),
                !event.flags.contains(LLKHF_UP),
                is_caps_lock_on(),
            )
        {
            return LRESULT(1);
        }
    }
    unsafe { CallNextHookEx(None, code, wparam, lparam) }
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
        target.held.clear();
        (target.send)(Pressed::LostTrack);
    }
}

impl Target {
    /// `false`: the key is Windows' own.
    fn take(&mut self, code: u32, extended: bool, down: bool, caps_lock: bool) -> bool {
        let Some(usage) = usage(code, extended) else {
            // The Control that AltGr presses along must not reach anyone.
            return code == 0x21D;
        };
        // Pressed before this window was in front, such as the Enter that opened it: its release belongs there too.
        if !down && !self.held.contains(&usage) {
            return false;
        }
        let is_repeat = down && !self.held.insert(usage);
        if !down {
            self.held.remove(&usage);
        }
        self.last = Instant::now();
        (self.send)(Pressed::Key(Key {
            usage: self.change(usage),
            down,
            is_repeat,
            modifiers: self.modifiers(caps_lock),
        }));
        // Windows sees this one too, so its light is right and `caps_lock` stays true to it.
        usage != CAPS_LOCK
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

    #[test]
    fn alt_tab_reaches_the_other_computer_and_the_first_release_does_not() {
        let (send, sent) = mpsc::channel();
        let mut target = Target {
            window: 0,
            held: BTreeSet::new(),
            last: Instant::now(),
            alt_is_command: true,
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
