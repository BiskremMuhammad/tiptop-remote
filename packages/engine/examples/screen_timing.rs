//! For finding out what happens when a PC is opened while its screen is off. Double-click it and let go of the mouse. The screen goes
//! off three times by itself. After about two minutes `screen_timing.txt` beside this program ends with "finished".
#![cfg_attr(windows, windows_subsystem = "windows")]

#[cfg(windows)]
fn main() -> std::io::Result<()> {
    // Without a window: a blinking cursor would be a change on the screen, and nothing may change by itself.
    let file = std::env::current_exe()?.with_extension("txt");
    tiptop_engine::windows::screen_timing(&file)
}

#[cfg(not(windows))]
fn main() {
    println!("Only for Windows");
}
