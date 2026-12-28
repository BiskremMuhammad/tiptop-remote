//! For finding out why the first picture of a PC's screen comes late. Double-click it, let go of the mouse, and wait for "Done". The
//! screen goes off twice by itself. The times are then in `screen_timing.txt` beside this program.
#![cfg_attr(windows, windows_subsystem = "windows")]

#[cfg(windows)]
fn main() -> std::io::Result<()> {
    // Without a window: a blinking cursor would be a change on the screen, and nothing may change by itself.
    let file = std::env::current_exe()?.with_extension("txt");
    tiptop_engine::windows::screen_timing(&file)?;
    if std::env::args().len() == 1 {
        tiptop_engine::windows::say_done();
    }
    Ok(())
}

#[cfg(not(windows))]
fn main() {
    println!("Only for Windows");
}
