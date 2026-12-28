//! For finding out what happens when a PC is opened several times. Double-click it and let go of the mouse. After one to five minutes
//! `screen_timing.txt` beside this program ends with "finished". Near the end a small square may flicker at the top left.
#![cfg_attr(windows, windows_subsystem = "windows")]

#[cfg(windows)]
fn main() -> std::io::Result<()> {
    // Without a window: a blinking cursor would be a change on the screen, and nothing may change by itself.
    let file = std::env::current_exe()?.with_extension("txt");
    let arguments: Vec<_> = std::env::args().skip(1).collect();
    let failures = tiptop_engine::windows::screen_timing(&file, &arguments)?;
    std::process::exit(failures)
}

#[cfg(not(windows))]
fn main() {
    println!("Only for Windows");
}
