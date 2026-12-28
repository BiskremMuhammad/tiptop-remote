//! How far the last try to show this PC's screen came, for finding out what went wrong on a PC that nobody of us can see. One small
//! file in the app's own folder, begun anew each time a device opens this PC. It is never sent anywhere.
//!
//! Only steps, times, error numbers, sizes, and the names of the graphics card and the encoder. Never who opened it, from where, or
//! what was on the screen. So a step is only fixed text, numbers, and what `answer` here or `number` and `kind` in `host.rs` make of an
//! error, never the error's own words.

use std::{
    fs::{self, File},
    io::Write,
    path::{Path, PathBuf},
    sync::{
        Mutex, MutexGuard, PoisonError,
        mpsc::{Receiver, Sender, channel},
    },
    thread,
    time::Instant,
};

use windows::Win32::System::SystemInformation::GetLocalTime;

const FILE: &str = "last-screen.txt";
/// Whatever goes wrong again and again, the file stays small.
const MOST: usize = 200;
const LONGEST: usize = 200;

static BOOK: Mutex<Book> = Mutex::new(Book {
    folder: None,
    writer: None,
    start: None,
    count: 0,
});

/// A line, and before the first one the file that begins with it.
type Line = (Option<PathBuf>, String);

struct Book {
    /// `None` until the app has one, and for pretend computers.
    folder: Option<PathBuf>,
    /// To the one thread that writes, so that a slow disk never holds up a picture.
    writer: Option<Sender<Line>>,
    start: Option<Instant>,
    count: usize,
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
    let mut book = book();
    if book.folder.is_some() && book.writer.is_none() {
        let (sender, lines) = channel();
        let thread = thread::Builder::new().name("tiptop-steps".into());
        book.writer = thread.spawn(|| write(lines)).is_ok().then_some(sender);
    }
    book.begin(&format!(
        "{}-{:02}-{:02} {:02}:{:02}:{:02}",
        now.wYear, now.wMonth, now.wDay, now.wHour, now.wMinute, now.wSecond
    ));
}

/// Written at once, so that one that hangs shows where. It may fail: nothing depends on it.
pub fn step(what: &str) {
    note!("step: {what}");
    book().step(what);
}

/// "ok", or the number of the error. Not its words: they could name a file, and with it a person.
pub fn answer<T>(result: &windows::core::Result<T>) -> String {
    match result {
        Ok(_) => "ok".into(),
        Err(error) => format!("{:08X}", error.code().0),
    }
}

fn write(lines: Receiver<Line>) {
    let mut file = None;
    for (begins, line) in lines {
        if let Some(path) = begins {
            // Closed before the next one takes its place.
            drop(file.take());
            file = anew(&path);
        }
        if let Some(file) = &mut file {
            let _ = file.write_all(line.as_bytes());
        }
    }
}

/// Always a new file, never one that is there.
fn anew(path: &Path) -> Option<File> {
    let _ = fs::remove_file(path);
    let mut new = File::options();
    new.write(true).create_new(true).open(path).ok()
}

impl Book {
    fn begin(&mut self, when: &str) {
        (self.start, self.count) = (Some(Instant::now()), 0);
        self.send(self.folder.as_ref().map(|folder| folder.join(FILE)), when);
    }

    fn step(&mut self, what: &str) {
        self.send(None, what);
    }

    fn send(&mut self, begins: Option<PathBuf>, what: &str) {
        let (Some(writer), Some(start)) = (&self.writer, self.start) else {
            return;
        };
        self.count += 1;
        if self.count > MOST {
            return;
        }
        let what: String = what.chars().take(LONGEST).collect();
        let what = if self.count == MOST {
            "and so on"
        } else {
            &what
        };
        let line = format!("{:7.3} {what}\r\n", start.elapsed().as_secs_f64());
        let _ = writer.send((begins, line));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// What is in the file after `use_it`, in a folder of its own.
    fn written(name: &str, use_it: impl FnOnce(&mut Book, &Path)) -> String {
        let folder = format!("tiptop-steps-{name}-{}", std::process::id());
        let folder = std::env::temp_dir().join(folder);
        fs::create_dir_all(&folder).unwrap();
        let (sender, lines) = channel();
        let mut book = Book {
            folder: Some(folder.clone()),
            writer: Some(sender),
            start: None,
            count: 0,
        };
        use_it(&mut book, &folder);
        drop(book);
        write(lines);
        let text = fs::read_to_string(folder.join(FILE)).unwrap();
        if let Ok(other) = fs::read_to_string(folder.join("other.txt")) {
            assert_eq!(other, "mine");
        }
        let _ = fs::remove_dir_all(&folder);
        text
    }

    #[test]
    fn it_holds_only_the_last_time_and_stays_small() {
        let text = written("small", |book, _| {
            book.step("too early");
            book.begin("first");
            book.step("only then");
            book.begin("second");
            for _ in 0..1_000 {
                book.step(&"é".repeat(1_000));
            }
        });
        assert!(text.contains("second"));
        assert!(!text.contains("only then") && !text.contains("too early"));
        assert_eq!(text.lines().count(), MOST);
        assert!(text.ends_with("and so on\r\n") && text.len() < 100_000);
    }

    #[test]
    fn it_is_always_a_new_file() {
        let text = written("new", |book, folder| {
            let other = folder.join("other.txt");
            fs::write(&other, "mine").unwrap();
            fs::hard_link(&other, folder.join(FILE)).unwrap();
            book.begin("now");
        });
        assert!(text.contains("now") && !text.contains("mine"));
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
