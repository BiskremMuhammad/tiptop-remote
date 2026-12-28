//! Measures how well a scrolling page gets through a slow and a fast line, for the versions in the folders beside it. See `line.rs`.
//! Double-click it: it asks before it begins and says when it is done. It uses no network, takes no picture of the screen, and writes
//! only beside itself: texts, and the videos of a made-up page. With the argument `quietly` it asks and says nothing.
#![cfg_attr(windows, windows_subsystem = "windows")]

#[cfg(windows)]
fn main() -> std::io::Result<()> {
    let words: Vec<_> = std::env::args().skip(1).collect();
    let words: Vec<_> = words.iter().map(String::as_str).collect();
    let round = match words[..] {
        ["round", round] => Some(round),
        _ => None,
    };
    let own = std::env::current_exe()?;
    tiptop_engine::windows::line::run(&own, words.contains(&"quietly"), round)
}

#[cfg(not(windows))]
fn main() {
    println!("Only for Windows");
}
