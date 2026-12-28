//! Measures how well a scrolling page gets through a slow and a fast line. See `line.rs`. Double-click it: it asks before it begins and
//! says when it is done. It uses no network, takes no picture of the screen, and writes only beside itself: `line_speed.txt` and the
//! videos of a made-up page. With the argument `quietly` it asks and says nothing,
//! and with `letters` it only tries the typing.
#![cfg_attr(windows, windows_subsystem = "windows")]

#[cfg(windows)]
fn main() -> std::io::Result<()> {
    let file = std::env::current_exe()?.with_extension("txt");
    let has = |it: &str| std::env::args().any(|word| word == it);
    tiptop_engine::windows::line::run(&file, has("quietly"), has("letters"))
}

#[cfg(not(windows))]
fn main() {
    println!("Only for Windows");
}
