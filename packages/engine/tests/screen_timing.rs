//! Starts the measuring program like a double-click, only without the box at the end.
#![cfg(all(windows, feature = "demo"))]

use std::{env::current_exe, fs::read_to_string, process::Command};

#[test]
fn the_program_goes_through_all_its_ways() {
    let own = current_exe().unwrap();
    let built = own.ancestors().find(|folder| folder.ends_with("debug"));
    let program = built.unwrap().join("examples/screen_timing.exe");
    let ended = Command::new(&program).arg("quietly").status().unwrap();
    let book = read_to_string(program.with_extension("txt")).unwrap();
    println!("{ended:?}\n{book}");
    assert!(book.contains("finished") && !book.contains("PANIC"));
}
