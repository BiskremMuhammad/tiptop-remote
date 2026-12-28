//! Measures how well a scrolling page gets through a slow and a fast line. See `line.rs`. It shows nothing, uses no network, and
//! writes only beside itself: `line_speed.txt` and the videos of a made-up page.
#![cfg_attr(windows, windows_subsystem = "windows")]

#[cfg(windows)]
fn main() -> std::io::Result<()> {
    let file = std::env::current_exe()?.with_extension("txt");
    tiptop_engine::windows::line::run(&file)
}

#[cfg(not(windows))]
fn main() {
    println!("Only for Windows");
}
