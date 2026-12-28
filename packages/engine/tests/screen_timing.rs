//! Starts the measuring program like a double-click, and then every other way it has.
#![cfg(all(windows, feature = "demo"))]

use std::{env::current_exe, fs::read_to_string, process::Command, time::SystemTime};

#[test]
fn the_program_goes_through_all_its_ways() {
    let own = current_exe().unwrap();
    let built = own.ancestors().find(|folder| folder.ends_with("debug"));
    let program = built.unwrap().join("examples/screen_timing.exe");
    assert!(program.exists(), "{} isn't there", program.display());
    let start = Command::new(&program).status().unwrap();
    let time = SystemTime::now()
        .duration_since(SystemTime::UNIX_EPOCH)
        .unwrap();
    let time = time.as_millis().to_string();
    for way in [
        "the earlier way",
        "something moves",
        "flush",
        "copies first",
        "encoder first",
        "only copies",
    ] {
        println!(
            "{way}: {:?}",
            Command::new(&program).args([way, &time]).status()
        );
    }
    let book = read_to_string(program.with_extension("txt")).unwrap();
    println!("{start:?}\n{book}");
    assert!(book.contains("finished") && !book.contains("PANIC") && !book.contains("STOPPED"));
}
