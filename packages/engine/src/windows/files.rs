//! What received files need from Windows.

use std::{
    ffi::OsString,
    io,
    os::windows::ffi::OsStrExt,
    path::{Path, PathBuf},
    thread::sleep,
    time::{Duration, Instant},
};

use windows::{
    Win32::Storage::FileSystem::{
        FILE_ATTRIBUTE_HIDDEN, GetDiskFreeSpaceExW, MOVE_FILE_FLAGS, MoveFileExW,
        SetFileAttributesW,
    },
    core::HSTRING,
};

/// Without `\\?\` a path may have only 260 characters.
fn long(path: &Path) -> HSTRING {
    let has_drive = path.as_os_str().encode_wide().nth(1) == Some(b':'.into());
    let mut long = OsString::from(if has_drive { r"\\?\" } else { "" });
    long.push(path);
    HSTRING::from(&*long)
}

/// Fails if there is something at `to`.
pub fn move_new(from: &Path, to: &Path) -> io::Result<()> {
    const ACCESS_DENIED: i32 = 5;
    const SHARING_VIOLATION: i32 = 32;
    let start = Instant::now();
    loop {
        match move_now(from, to) {
            // A folder can't be moved while anything in it is open, and virus scanners look into whatever is new.
            Err(error)
                if matches!(
                    error.raw_os_error(),
                    Some(ACCESS_DENIED | SHARING_VIOLATION)
                ) && start.elapsed() < Duration::from_secs(3) =>
            {
                sleep(Duration::from_millis(50));
            }
            result => return result,
        }
    }
}

fn move_now(from: &Path, to: &Path) -> io::Result<()> {
    unsafe { MoveFileExW(&long(from), &long(to), MOVE_FILE_FLAGS(0)) }
        .map_err(|error| io::Error::from_raw_os_error(error.code().0 & 0xFFFF))
}

/// Windows then warns before it runs a program that came from another computer. Not every disk can remember that.
pub fn mark_as_downloaded(file: &Path) {
    let mut mark = OsString::from(file);
    mark.push(":Zone.Identifier");
    let _ = std::fs::write(PathBuf::from(mark), "[ZoneTransfer]\r\nZoneId=3\r\n");
}

pub fn hide(folder: &Path) {
    let _ = unsafe { SetFileAttributesW(&long(folder), FILE_ATTRIBUTE_HIDDEN) };
}

/// For this person: there may be a quota.
pub fn free_space(folder: &Path) -> u64 {
    let mut free = 0;
    match unsafe { GetDiskFreeSpaceExW(&long(folder), Some(&mut free), None, None) } {
        Ok(()) => free,
        Err(_) => 0,
    }
}

#[cfg(test)]
mod tests {
    use std::fs;

    use super::*;

    #[test]
    fn moving_never_overwrites_and_marks_stay() {
        let folder = std::env::temp_dir().join(format!("tiptop-move-{}", std::process::id()));
        fs::create_dir(&folder).unwrap();
        let (a, b) = (folder.join("a.txt"), folder.join("b.txt"));
        fs::write(&a, "a").unwrap();
        fs::write(&b, "b").unwrap();
        mark_as_downloaded(&a);
        let error = move_new(&a, &b).unwrap_err();
        assert_eq!(error.kind(), io::ErrorKind::AlreadyExists);
        let c = folder.join("c.txt");
        move_new(&a, &c).unwrap();
        assert_eq!(fs::read(&b).unwrap(), b"b");
        let mark = fs::read_to_string(folder.join("c.txt:Zone.Identifier")).unwrap();
        assert!(mark.contains("ZoneId=3"));

        let (one, two) = (folder.join("one"), folder.join("two"));
        fs::create_dir(&one).unwrap();
        // A virus scanner is still looking into it.
        fs::write(one.join("new.txt"), "new").unwrap();
        let scanned = fs::File::open(one.join("new.txt")).unwrap();
        let scanner = std::thread::spawn(move || {
            sleep(Duration::from_millis(400));
            drop(scanned);
        });
        move_new(&one, &folder.join("moved")).unwrap();
        assert!(folder.join("moved").join("new.txt").is_file());
        scanner.join().unwrap();
        fs::create_dir(&one).unwrap();
        fs::create_dir(&two).unwrap();
        let error = move_new(&one, &two).unwrap_err();
        assert_eq!(error.kind(), io::ErrorKind::AlreadyExists);
        assert!(free_space(&folder) > 0);
        fs::remove_dir_all(&folder).unwrap();
    }
}
