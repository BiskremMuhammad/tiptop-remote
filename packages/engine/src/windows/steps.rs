//! How far the last try to show this PC's screen came, for finding out what went wrong on a PC that nobody of us can see. One small
//! file in the app's own folder, begun anew each time a device opens this PC. It is never sent anywhere.
//!
//! Only steps, times, error numbers, sizes, and the names of the graphics card and the encoder. Never who opened it, from where, or
//! what was on the screen.

use std::{
    fs::File,
    io::Write,
    path::{Path, PathBuf},
    sync::{Mutex, MutexGuard, PoisonError},
    time::Instant,
};

use windows::Win32::System::SystemInformation::GetLocalTime;

const FILE: &str = "last-screen.txt";
/// Whatever goes wrong again and again, the file stays small.
const MOST: usize = 200;
const LONGEST: usize = 200;

static BOOK: Mutex<Book> = Mutex::new(Book {
    folder: None,
    open: None,
});

struct Book {
    /// `None` until the app has one, and for pretend computers.
    folder: Option<PathBuf>,
    open: Option<(File, Instant, usize)>,
}

fn book() -> MutexGuard<'static, Book> {
    BOOK.lock().unwrap_or_else(PoisonError::into_inner)
}

pub fn keep_in(folder: &Path) {
    book().folder = Some(folder.into());
}

/// A device was let in. What the last one left is gone.
pub fn begin() {
    let now = unsafe { GetLocalTime() };
    book().begin(&format!(
        "{}-{:02}-{:02} {:02}:{:02}:{:02}",
        now.wYear, now.wMonth, now.wDay, now.wHour, now.wMinute, now.wSecond
    ));
}

/// On the disk at once, so that one that hangs shows where. It may fail: nothing depends on it.
pub fn step(what: &str) {
    book().step(what);
}

/// "ok", or the number of the error. Not its words: they could name a file, and with it a person.
pub fn answer<T>(result: &windows::core::Result<T>) -> String {
    match result {
        Ok(_) => "ok".into(),
        Err(error) => format!("{:08X}", error.code().0),
    }
}

impl Book {
    fn begin(&mut self, when: &str) {
        self.open = (self.folder.as_ref())
            .and_then(|folder| File::create(folder.join(FILE)).ok())
            .map(|file| (file, Instant::now(), 0));
        self.step(when);
    }

    fn step(&mut self, what: &str) {
        let Some((file, start, count)) = &mut self.open else {
            return;
        };
        *count += 1;
        if *count > MOST {
            return;
        }
        let what: String = what.chars().take(LONGEST).collect();
        let what = if *count == MOST { "and so on" } else { &what };
        let line = format!("{:7.3} {what}\r\n", start.elapsed().as_secs_f64());
        let _ = file.write_all(line.as_bytes());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn it_holds_only_the_last_time_and_stays_small() {
        let folder = std::env::temp_dir().join(format!("tiptop-steps-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let mut book = Book {
            folder: None,
            open: None,
        };
        // Without a folder there is no file.
        book.begin("never");
        book.folder = Some(folder.clone());
        book.step("too early");
        assert!(!folder.join(FILE).exists());

        book.begin("first");
        book.step("only then");
        book.begin("second");
        for _ in 0..1_000 {
            book.step(&"é".repeat(1_000));
        }
        let text = std::fs::read_to_string(folder.join(FILE)).unwrap();
        assert!(text.contains("second") && !text.contains("only then"));
        assert_eq!(text.lines().count(), MOST);
        assert!(text.ends_with("and so on\r\n") && text.len() < 100_000);
        let _ = std::fs::remove_dir_all(&folder);
    }

    #[test]
    fn an_error_is_only_its_number() {
        use windows::Win32::Graphics::Dxgi::DXGI_ERROR_ACCESS_LOST;
        assert_eq!(
            answer::<()>(&Err(DXGI_ERROR_ACCESS_LOST.into())),
            "887A0026"
        );
        assert_eq!(answer(&Ok(())), "ok");
    }
}
