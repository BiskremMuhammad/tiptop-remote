//! What files touches of the disk, and how names are made safe.

use std::{
    collections::{HashMap, HashSet, VecDeque},
    fs::{self, File, Metadata, OpenOptions},
    io::{self, Read, Write},
    path::{Path, PathBuf},
};

use super::{FileProblem, Lent, MOST_ITEMS, MOST_NAMES, Outgoing, is_name};
use crate::message::FileItem;

// MARK: Names

/// What a disk can store.
#[derive(Clone, Copy)]
struct Rules {
    /// Windows and Android can't store every name a Mac can.
    strict: bool,
    /// Only Windows: names that mean something to it, wherever they are.
    has_reserved: bool,
    /// 255 is the limit everywhere, but of bytes or of UTF-16 units.
    counts_bytes: bool,
}

const HERE: Rules = Rules {
    strict: cfg!(any(windows, target_os = "android")),
    has_reserved: cfg!(windows),
    counts_bytes: cfg!(not(windows)),
};

impl Rules {
    fn length(self, character: char) -> usize {
        if self.counts_bytes {
            character.len_utf8()
        } else {
            character.len_utf16()
        }
    }

    /// `base` and `end`, with as much of `base` as fits.
    fn fit(self, base: &str, end: &str) -> String {
        let mut left = 255usize.saturating_sub(end.chars().map(|one| self.length(one)).sum());
        let mut name = String::with_capacity(base.len() + end.len());
        for character in base.chars() {
            let length = self.length(character);
            if length > left {
                break;
            }
            left -= length;
            name.push(character);
        }
        name + end
    }
}

/// "Photo" and ".jpg".
fn split(name: &str) -> (&str, &str) {
    match name.rfind('.') {
        Some(dot) if dot > 0 && (2..=100).contains(&(name.len() - dot)) => name.split_at(dot),
        _ => (name, ""),
    }
}

pub fn name(path: &Path) -> Option<String> {
    path.file_name()?.to_str().map(Into::into)
}

/// Characters that turn text around, or can't be seen, can make a name look like something it isn't.
pub fn safe(name: &str) -> String {
    safe_for(name, HERE)
}

fn safe_for(name: &str, rules: Rules) -> String {
    let replaced = |character: char| match character {
        '\u{200B}'
        | '\u{200E}'
        | '\u{200F}'
        | '\u{2028}'..='\u{202E}'
        | '\u{2060}'..='\u{206F}'
        | '\u{FEFF}' => '_',
        // On Windows these make another folder, another drive or a hidden part of a file.
        '\\' | '/' | ':' | '*' | '?' | '"' | '<' | '>' | '|' if rules.strict => '_',
        character if character.is_control() => '_',
        character => character,
    };
    let mut safe: String = name.chars().map(replaced).collect();
    if rules.strict {
        // The names of devices, whatever comes after the dot.
        let base = safe.split('.').next().unwrap_or("").trim_end();
        let base = base.to_uppercase();
        let is_device = matches!(
            &*base,
            "CON" | "PRN" | "AUX" | "NUL" | "CONIN$" | "CONOUT$" | "CLOCK$"
        ) || (base.strip_prefix("COM"))
            .or_else(|| base.strip_prefix("LPT"))
            .is_some_and(|number| {
                matches!(
                    number,
                    "0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" | "¹" | "²" | "³"
                )
            });
        // This one changes how Windows shows the folder it is in, and may point to another computer.
        let is_settings = rules.has_reserved
            && safe
                .trim_end_matches(['.', ' '])
                .eq_ignore_ascii_case("desktop.ini");
        if is_device || is_settings {
            safe.insert(0, '_');
        }
    }
    let (base, end) = split(&safe);
    let mut safe = rules.fit(base, end);
    if rules.strict {
        // Windows drops these without a word, and a different file would be there. Last: what was cut off may have hidden one.
        let end = safe.trim_end_matches(['.', ' ']).len();
        let dropped = safe.len() - end;
        safe.replace_range(end.., &"_".repeat(dropped));
    }
    safe
}

/// "Photo 2.jpg", shortened when it wouldn't fit any more.
pub fn numbered(name: &str, number: u32) -> String {
    numbered_for(name, number, HERE)
}

fn numbered_for(name: &str, number: u32, rules: Rules) -> String {
    let (base, end) = split(name);
    rules.fit(base, &format!(" {number}{end}"))
}

/// The names in one folder.
#[derive(Default)]
struct Names {
    taken: HashSet<String>,
    /// The number to try next. Starting at 2 every time would take minutes for thousands of files with the same name.
    next: HashMap<String, u32>,
}

impl Names {
    /// Two names that differ only in capitals are the same file on most computers.
    fn unused(&mut self, name: &str) -> String {
        if self.taken.insert(name.to_lowercase()) {
            return name.to_owned();
        }
        // What stays of a long name when it gets the longest number: all names that could meet share this.
        let family = numbered(name, 99_999).to_lowercase();
        let next = self.next.entry(family).or_insert(2);
        loop {
            let free = numbered(name, *next);
            *next += 1;
            if self.taken.insert(free.to_lowercase()) {
                return free;
            }
        }
    }
}

// MARK: Sending

/// Which file this is and when it was last written. A copy is only good if that stays the same from the first byte to the last.
#[derive(Clone, Copy, PartialEq, Eq)]
pub struct Stamp([u64; 5]);

impl Stamp {
    #[cfg(unix)]
    fn of(about: &Metadata) -> Self {
        use std::os::unix::fs::MetadataExt;
        let written = [about.mtime() as u64, about.mtime_nsec() as u64];
        Self([
            about.dev(),
            about.ino(),
            about.len(),
            written[0],
            written[1],
        ])
    }
    #[cfg(windows)]
    fn of(about: &Metadata) -> Self {
        use std::os::windows::fs::MetadataExt;
        let made = [about.creation_time(), about.last_write_time()];
        Self([made[0], made[1], about.file_size(), 0, 0])
    }
}

/// Never through a link.
fn open(path: &Path) -> io::Result<File> {
    let mut options = OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    {
        use rustix::fs::OFlags;
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags((OFlags::NOFOLLOW | OFlags::NONBLOCK).bits() as i32);
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        use windows::Win32::Storage::FileSystem::FILE_FLAG_OPEN_REPARSE_POINT;
        options.custom_flags(FILE_FLAG_OPEN_REPARSE_POINT.0);
    }
    options.open(path)
}

pub struct Source {
    pub size: u64,
    from: Origin,
}

enum Origin {
    Disk(PathBuf, Stamp),
    Lent(Lent),
}

/// A file that is being read.
pub enum Reading {
    Disk(File, Stamp),
    Lent(Lent),
}

impl Source {
    /// Only if it is still the file that was offered.
    pub fn open(self) -> Result<Reading, FileProblem> {
        let reading = match self.from {
            Origin::Lent(content) => Reading::Lent(content),
            Origin::Disk(path, stamp) => match open(&path) {
                Ok(file) => Reading::Disk(file, stamp),
                Err(error) if error.kind() == io::ErrorKind::NotFound => {
                    return Err(FileProblem::Changed);
                }
                Err(error) => return Err(error.into()),
            },
        };
        if self.size == 0 || matches!(reading, Reading::Disk(..)) {
            reading.check()?;
        }
        Ok(reading)
    }
}

impl Reading {
    /// Adds up to `most` bytes to `buffer`. None at all: it became shorter.
    pub fn read(&mut self, buffer: &mut Vec<u8>, most: usize) -> Result<usize, FileProblem> {
        let count = match self {
            Self::Disk(file, _) => {
                let start = buffer.len();
                buffer.resize(start + most, 0);
                let count = loop {
                    match file.read(&mut buffer[start..]) {
                        Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
                        result => break result?,
                    }
                };
                buffer.truncate(start + count);
                count
            }
            Self::Lent(content) => {
                let bytes = (content.0.read(most as u32)).map_err(|_| FileProblem::Failed)?;
                if bytes.len() > most {
                    return Err(FileProblem::Failed);
                }
                buffer.extend_from_slice(&bytes);
                bytes.len()
            }
        };
        if count == 0 {
            return Err(FileProblem::Changed);
        }
        Ok(count)
    }

    /// Still the same, or for a lent one: nothing left in it.
    pub fn check(&self) -> Result<(), FileProblem> {
        let is_same = match self {
            Self::Disk(file, stamp) => Stamp::of(&file.metadata()?) == *stamp,
            Self::Lent(content) => {
                let more = content.0.read(1).map_err(|_| FileProblem::Failed)?;
                more.is_empty()
            }
        };
        is_same.then_some(()).ok_or(FileProblem::Changed)
    }
}

pub fn can_be_sent(path: &Path) -> bool {
    name(path).is_some()
        && fs::symlink_metadata(path).is_ok_and(|about| about.is_file() || about.is_dir())
}

#[derive(Default)]
pub struct List {
    pub items: Vec<FileItem>,
    pub files: Vec<Source>,
    /// Links and special files.
    pub left_out: u32,
    /// Bytes in all names.
    names: usize,
}

/// Everything to send, folders before what is in them.
pub fn list(things: Vec<Outgoing>) -> Result<List, FileProblem> {
    let mut list = List::default();
    let mut names = Names::default();
    for thing in things {
        match thing {
            Outgoing::Path(path) => {
                // Two files with the same name from different folders.
                let name = names.unused(&name(&path).ok_or(FileProblem::Failed)?);
                list.add(&path, vec![name])?;
            }
            Outgoing::Lent {
                name,
                size,
                content,
            } => {
                // Some apps put a whole path there.
                let name = name.rsplit('/').next().unwrap_or_default();
                let name = if is_name(name) { name } else { "File" };
                let path = vec![names.unused(name)];
                list.push(path, Some(size))?;
                let from = Origin::Lent(content);
                list.files.push(Source { size, from });
            }
        }
    }
    if list.items.is_empty() {
        return Err(FileProblem::Failed);
    }
    list.left_out = list.left_out.min(1_000_000);
    Ok(list)
}

impl List {
    fn push(&mut self, path: Vec<String>, size: Option<u64>) -> Result<(), FileProblem> {
        self.names += path.iter().map(String::len).sum::<usize>();
        if self.items.len() >= MOST_ITEMS
            || self.names > MOST_NAMES
            || (size.is_none() && path.len() >= 32)
        {
            return Err(FileProblem::TooMany);
        }
        if !path.last().is_some_and(|name| is_name(name)) {
            return Err(FileProblem::Failed);
        }
        self.items.push(FileItem { path, size });
        Ok(())
    }

    fn add(&mut self, from: &Path, path: Vec<String>) -> Result<(), FileProblem> {
        let about = fs::symlink_metadata(from)?;
        if about.is_file() {
            self.push(path, Some(about.len()))?;
            self.files.push(Source {
                size: about.len(),
                from: Origin::Disk(from.into(), Stamp::of(&about)),
            });
        } else if about.is_dir() {
            self.push(path.clone(), None)?;
            for child in fs::read_dir(from)? {
                let child = child?.path();
                let name = name(&child).ok_or(FileProblem::Failed)?;
                // What Macs and Windows keep for themselves.
                if !matches!(&*name, ".DS_Store" | "desktop.ini" | "Thumbs.db") {
                    self.add(&child, [&path[..], &[name]].concat())?;
                }
            }
            // Another folder, or a link to one, may have taken its place meanwhile.
            let now = fs::symlink_metadata(from)?;
            if !now.is_dir() || Stamp::of(&now).0[..2] != Stamp::of(&about).0[..2] {
                return Err(FileProblem::Changed);
            }
        } else {
            self.left_out += 1;
        }
        Ok(())
    }
}

// MARK: Receiving

const HIDDEN: &str = ".tiptop-";

/// Where files wait until all of them are here. Inside the inbox, so that moving them out can't fail for lack of space.
/// Dropping it deletes it.
pub struct Folder(PathBuf);

impl Folder {
    pub fn new(inbox: &Path) -> io::Result<Self> {
        let mut id = [0; 16];
        getrandom::fill(&mut id).map_err(io::Error::other)?;
        let id: String = id.iter().map(|byte| format!("{byte:02x}")).collect();
        let folder = Self(inbox.join(format!("{HIDDEN}{id}")));
        fs::create_dir(&folder.0)?;
        #[cfg(windows)]
        crate::windows::files::hide(&folder.0);
        Ok(folder)
    }

    pub fn path(&self) -> &Path {
        &self.0
    }
}

impl Drop for Folder {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

/// Call once when the app starts: it may have been closed in the middle.
pub fn remove_leftovers(inbox: &Path) {
    let is_own = |path: &Path| {
        let name = name(path).unwrap_or_default();
        let id = name.strip_prefix(HIDDEN).unwrap_or_default();
        id.len() == 32
            && id.bytes().all(|byte| byte.is_ascii_hexdigit())
            && fs::symlink_metadata(path).is_ok_and(|about| about.is_dir())
    };
    for entry in fs::read_dir(inbox).into_iter().flatten().flatten() {
        if is_own(&entry.path()) {
            let _ = fs::remove_dir_all(entry.path());
        }
    }
}

pub type Prepared = (Vec<PathBuf>, VecDeque<(PathBuf, u64)>);

/// Makes folders and empty files right away. Returns what goes to the inbox in the end, and the files that are made when their
/// first byte arrives.
pub fn prepare(folder: &Path, items: &[FileItem]) -> io::Result<Prepared> {
    // Names may change on the way to this disk, and so may become the same.
    let mut places: HashMap<&[String], (PathBuf, Names)> =
        HashMap::from([(&[][..], (folder.into(), Names::default()))]);
    let (mut top, mut files) = (Vec::new(), VecDeque::new());
    for item in items {
        let split = item.path.split_last();
        let place = split.and_then(|(name, parent)| {
            let (place, names) = places.get_mut(parent)?;
            Some(place.join(names.unused(&safe(name))))
        });
        let place = place.ok_or(io::ErrorKind::InvalidInput)?;
        if item.path.len() == 1 {
            top.push(place.clone());
        }
        match item.size {
            None => {
                fs::create_dir(&place)?;
                places.insert(&item.path, (place, Names::default()));
            }
            Some(0) => Writing::create(&place)?.finish()?,
            Some(size) => files.push_back((place, size)),
        }
    }
    Ok((top, files))
}

/// A file that is being received.
pub struct Writing(File);

impl Writing {
    pub fn create(path: &Path) -> io::Result<Self> {
        let file = File::create_new(path)?;
        // Windows then asks before it runs a program from another computer.
        #[cfg(windows)]
        crate::windows::files::mark_as_downloaded(path);
        Ok(Self(file))
    }

    pub fn write(&mut self, bytes: &[u8]) -> io::Result<()> {
        self.0.write_all(bytes)
    }

    pub fn finish(mut self) -> io::Result<()> {
        self.0.flush()
    }
}

/// Moves it into the inbox and returns where it is now. Never overwrites, not even when something else saves a file with that name
/// at the same moment.
pub fn place(item: &Path, inbox: &Path) -> io::Result<PathBuf> {
    let name = name(item).ok_or(io::ErrorKind::InvalidInput)?;
    for number in 1..=1000 {
        let to = inbox.join(match number {
            1 => name.clone(),
            _ => numbered(&name, number),
        });
        match move_new(item, &to) {
            Ok(()) => return Ok(to),
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
            Err(error) => return Err(error),
        }
    }
    Err(io::ErrorKind::AlreadyExists.into())
}

/// Takes the name first, with something empty. Renaming then replaces only that. Not every disk of an Android phone can do both
/// in one step.
#[cfg(unix)]
pub fn move_new(from: &Path, to: &Path) -> io::Result<()> {
    if from.is_dir() {
        fs::create_dir(to)?;
        fs::rename(from, to).inspect_err(|_| _ = fs::remove_dir(to))
    } else {
        File::create_new(to)?;
        fs::rename(from, to).inspect_err(|_| _ = fs::remove_file(to))
    }
}

#[cfg(windows)]
pub use crate::windows::files::move_new;

/// Leaves the device some room to work.
pub fn free_space(folder: &Path) -> u64 {
    #[cfg(unix)]
    let free = rustix::fs::statvfs(folder).map_or(0, |disk| disk.f_bavail * disk.f_frsize);
    #[cfg(windows)]
    let free = crate::windows::files::free_space(folder);
    free.saturating_sub(500_000_000)
}

#[cfg(test)]
mod tests {
    use super::*;

    const MAC: Rules = Rules {
        strict: false,
        has_reserved: false,
        counts_bytes: true,
    };
    const ANDROID: Rules = Rules {
        strict: true,
        ..MAC
    };
    const WINDOWS: Rules = Rules {
        strict: true,
        has_reserved: true,
        counts_bytes: false,
    };

    #[test]
    fn names_cant_pretend() {
        let mac = |name| safe_for(name, MAC);
        assert_eq!(mac("Photo\u{202E}gpj.exe"), "Photo_gpj.exe");
        assert_eq!(mac("a\nb\u{7F}"), "a_b_");
        assert_eq!(mac("\u{FEFF}.."), "_..");
        assert_eq!(mac("Été 👨‍👩‍👧 .txt"), "Été 👨‍👩‍👧 .txt");
        assert_eq!(mac("a:b\\c"), "a:b\\c");
    }

    #[test]
    fn names_from_a_mac_stay_in_their_folder_on_windows() {
        let pc = |name| safe_for(name, WINDOWS);
        assert_eq!(pc("..\\..\\evil.exe"), ".._.._evil.exe");
        assert_eq!(pc("C:evil"), "C_evil");
        assert_eq!(pc("note.txt:Zone.Identifier"), "note.txt_Zone.Identifier");
        assert_eq!(pc("what?*<>|\"/"), "what_______");
        assert_eq!(pc("a. . "), "a____");
        assert_eq!(pc("..."), "___");
        for device in [
            "con",
            "NUL.txt",
            "Com1",
            "lpt9.tar.gz",
            "aux .c",
            "COM¹",
            "CONOUT$",
        ] {
            assert_eq!(pc(device), format!("_{device}"));
        }
        assert_eq!(pc("console.txt"), "console.txt");
        assert_eq!(pc("COM10"), "COM10");
        let long = "nul.".to_owned() + &"x".repeat(251);
        assert_eq!(pc(&long).encode_utf16().count(), 255);
        // The dot was in the middle before the name was cut.
        let long = "nul.".to_owned() + &"x".repeat(249) + ".y";
        let cut = pc(&long);
        assert!(!cut.ends_with('.') && cut.len() == 255);
        assert_eq!(pc("Desktop.ini"), "_Desktop.ini");
        assert_eq!(pc("desktop.ini."), "_desktop.ini_");
    }

    #[test]
    fn long_names_fit_on_android_and_keep_their_kind() {
        let name = "صورة".repeat(50) + ".jpg";
        let fits = safe_for(&name, ANDROID);
        assert!(fits.len() <= 255 && fits.len() > 250 && fits.ends_with(".jpg"));
        let next = numbered_for(&fits, 2, ANDROID);
        assert!(next.len() <= 255 && next.ends_with(" 2.jpg"));
        // Windows has room for it.
        assert_eq!(safe_for(&name, WINDOWS), name);
        for name in [
            "🏝️".repeat(60),
            "a".repeat(255),
            ".".repeat(255),
            "ش".repeat(128) + ".",
        ] {
            let fits = safe_for(&name, ANDROID);
            assert!(!fits.is_empty() && fits.len() <= 255 && !fits.ends_with('.'));
        }
    }

    #[test]
    fn numbered_names_fit() {
        assert_eq!(numbered("a.tar.gz", 2), "a.tar 2.gz");
        assert_eq!(numbered("folder", 3), "folder 3");
        assert_eq!(numbered(".profile", 2), ".profile 2");
        for name in [
            "n".repeat(251) + ".txt",
            "🏝️".repeat(63) + ".é",
            "a.".to_owned() + &"x".repeat(253),
            "x".repeat(255),
        ] {
            for rules in [WINDOWS, ANDROID] {
                let next = numbered_for(&name, 12, rules);
                let length: usize = next.chars().map(|one| rules.length(one)).sum();
                assert!(length <= 255 && next.contains(" 12") && next != name);
            }
        }
    }

    #[test]
    fn names_that_become_the_same_are_kept_apart() {
        let mut names = Names::default();
        let all = ["a_b 2.txt", "a_b.txt", "A_B.txt", "a_b.txt"].map(|name| names.unused(name));
        assert_eq!(all, ["a_b 2.txt", "a_b.txt", "A_B 3.txt", "a_b 4.txt"]);
    }

    /// Someone else chooses the names. This took minutes.
    #[test]
    fn thousands_of_names_that_become_the_same_are_quick() {
        let start = std::time::Instant::now();
        let mut names = Names::default();
        let long = "ش".repeat(120);
        for number in 0..5_000 {
            // Twice each, and all the same once a number has to fit.
            let name = format!("{long}{number:05}.txt");
            let twice = [names.unused(&name), names.unused(&name)];
            assert_ne!(twice[0], twice[1]);
        }
        assert_eq!(names.taken.len(), 10_000);
        assert!(start.elapsed().as_secs() < 10, "{:?}", start.elapsed());
    }
}
