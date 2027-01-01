//! From a plain copy of the app to the one in a package: the lists move once, into the package's own folder.
//!
//! An old list may never win over a newer one, or a device that was removed would be back. So exactly one thing decides whose lists
//! count: until the old storage key is deleted, the old folder's, and afterwards the new folder's. Then the new folder gets a mark, and
//! from there on the old key and the old folder never decide anything again, also when a plain copy makes new ones.
//!
//! This can be cut short anywhere. The next start goes on from what is there.
//!
//! Once the package's folder has the mark, a plain copy doesn't start any more: both use the same key, so they would be one device twice.

use std::{
    fs,
    io::{ErrorKind, Read},
    os::windows::fs::OpenOptionsExt,
    path::{Path, PathBuf},
};

use windows::{
    Win32::{
        Foundation::{
            APPMODEL_ERROR_NO_PACKAGE, CloseHandle, ERROR_NO_MORE_FILES, ERROR_SUCCESS, HANDLE,
            WIN32_ERROR,
        },
        Storage::{
            FileSystem::{MOVEFILE_REPLACE_EXISTING, MOVEFILE_WRITE_THROUGH, MoveFileExW},
            Packaging::Appx::{GetCurrentPackageFamilyName, GetPackageFamilyName},
        },
        System::{
            Diagnostics::ToolHelp::{
                CreateToolhelp32Snapshot, PROCESSENTRY32W, Process32FirstW, Process32NextW,
                TH32CS_SNAPPROCESS,
            },
            RemoteDesktop::ProcessIdToSessionId,
            Threading::{OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION},
        },
    },
    core::{HSTRING, PCWSTR, PWSTR},
};

use super::keys::{
    CHIP, Key, Provider, Result, SEALED_KEY, STORAGE_KEY, SealedFiles, failed_because, file_failed,
    write,
};
use crate::{Error, PlatformError};

/// The key of a plain copy's lists. The one in a package has a name that no plain copy ever used.
pub const PLAIN_FILES: &str = "Tiptop Remote files";
pub const PACKAGE_FILES: &str = "Tiptop Remote package files";

/// In the package's folder. Lists that aren't complete yet are in the other one.
const FOLDER: &str = "Tiptop";
const UNFINISHED: &str = "moving";
const MARK: &str = "moved";
const SETTINGS: &str = "settings.json";

const MOST_LISTS: usize = 2_000;
const LARGEST: u64 = 16 << 20;

/// The folder of this copy's files. For a plain one that is `plain`, and nothing else happens. In a package the lists of a plain copy
/// are moved first, if there are any. Fails in a plain one after a package has taken over. Call it before anything else that reads or makes
/// files or keys. When it fails, nothing may start.
#[uniffi::export]
pub fn own_folder(plain: String) -> std::result::Result<String, Error> {
    // The app's words look for this beginning.
    let not_ready = |error| failed_because(&format!("Tiptop's folder isn't ready: {error}"));
    let folder = find_own_folder(plain).map_err(not_ready)?;
    super::steps::keep_in(Path::new(&folder));
    Ok(folder)
}

fn find_own_folder(plain: String) -> Result<String> {
    let old = Path::new(&plain);
    let Some(family) = package()? else {
        not_taken_over(old)?;
        return Ok(plain);
    };
    let home = home(old, &family)?;
    let folder = Move {
        provider: CHIP,
        old,
        old_key: PLAIN_FILES,
        home: &home,
        new_key: PACKAGE_FILES,
        is_plain_open: &|| is_plain_open(&family),
        after: &|_| Ok(()),
    }
    .run()?;
    let folder = folder.into_os_string().into_string();
    folder.map_err(|_| failed_because("Windows named a folder that can't be read"))
}

/// The package's own folder. Windows redirects nothing there, and deletes it with the package.
fn home(old: &Path, family: &str) -> Result<PathBuf> {
    let all = (old.parent()).ok_or(failed_because("Windows doesn't say where files belong"))?;
    Ok(all.join("Packages").join(family).join("LocalState"))
}

/// The app's words look for "has taken over".
fn not_taken_over(old: &Path) -> Result<()> {
    if is_there(&sealed(&home(old, OWN_FAMILY)?.join(FOLDER), MARK))? {
        return Err(failed_because("The copy from the Store has taken over"));
    }
    Ok(())
}

struct Move<'a> {
    provider: PCWSTR,
    old: &'a Path,
    old_key: &'a str,
    home: &'a Path,
    new_key: &'a str,
    is_plain_open: &'a dyn Fn() -> Result<bool>,
    /// Called after every step. Tests stop there.
    after: &'a dyn Fn(&'static str) -> Result<()>,
}

impl Move<'_> {
    fn run(&self) -> Result<PathBuf> {
        let (new, unfinished) = (self.home.join(FOLDER), self.home.join(UNFINISHED));
        if is_there(&sealed(&new, MARK))? {
            let files = SealedFiles::open_existing(self.provider, &new, self.new_key)?;
            if files.contents(MARK, &bounded(&sealed(&new, MARK))?)? != [1] {
                return Err(failed_because("Tiptop's mark is damaged"));
            }
            // Decides nothing, so it may fail.
            let _ = self.clear_old();
            return Ok(new);
        }

        let store = Provider::open(self.provider)?;
        match store.key(&HSTRING::from(self.old_key))? {
            Some(key) => {
                // Held until the old key is gone. No plain copy can start meanwhile.
                let held = hold(&self.old.join(STORAGE_KEY))?;
                // One that was open before may still save something.
                if (self.is_plain_open)()? {
                    return Err(failed_because("Another copy of Tiptop is open"));
                }
                if let Some((_, locked)) = &held {
                    self.copy(&key, locked, &unfinished, &new)?;
                    self.delete_old_key(&store, key)?;
                } else {
                    // Somebody deleted the folder to start again.
                    if has_lists(self.old)? {
                        return Err(failed_because(
                            "The lists are there without what opens them, as if the security chip was cleared",
                        ));
                    }
                    self.throw_away(&new)?;
                    self.delete_old_key(&store, key)?;
                    self.start_empty(&unfinished, &new)?;
                }
            }
            // It got its name when it was complete, and after that the old key went.
            None if is_there(&new)? => {}
            None => self.start_empty(&unfinished, &new)?,
        }

        self.mark(&new)?;
        let _ = self.clear_old();
        Ok(new)
    }

    /// The old lists are the truth, so whatever an earlier try left goes.
    fn copy(&self, key: &Key, locked: &[u8], unfinished: &Path, new: &Path) -> Result<()> {
        let old = SealedFiles::with(self.old, &*key.unlock(locked)?);
        let names = lists(self.old)?;
        // One that can't be read turns off that this PC can be opened, as it always did.
        let settings = bounded(&self.old.join(SETTINGS)).ok();
        self.throw_away(new)?;
        self.throw_away(unfinished)?;

        let files = SealedFiles::open_in(self.provider, unfinished, self.new_key)?;
        (self.after)("the new key is there")?;
        for name in &names {
            let contents = old.contents(name, &bounded(&sealed(self.old, name))?)?;
            write(&sealed(unfinished, name), &files.sealed(name, &contents)?)?;
            (self.after)("a list is copied")?;
        }
        if let Some(settings) = &settings {
            write(&unfinished.join(SETTINGS), settings)?;
            (self.after)("the settings are copied")?;
        }
        let compare = |folder: &Path| {
            let copy = SealedFiles::open_existing(self.provider, folder, self.new_key)?;
            let mut is_same = lists(folder)? == names;
            for name in &names {
                is_same &= copy.contents(name, &bounded(&sealed(folder, name))?)?
                    == old.contents(name, &bounded(&sealed(self.old, name))?)?;
            }
            if let Some(settings) = &settings {
                is_same &= bounded(&folder.join(SETTINGS))? == *settings;
            }
            (is_same.then_some(())).ok_or(failed_because("Tiptop's lists weren't copied rightly"))
        };
        compare(unfinished)?;
        (self.after)("the copy is compared")?;
        rename(unfinished, new)?;
        (self.after)("the new folder has its name")?;
        // Once more where it stays, because next the old ones are gone for good.
        compare(new)
    }

    fn start_empty(&self, unfinished: &Path, new: &Path) -> Result<()> {
        self.throw_away(unfinished)?;
        SealedFiles::open_in(self.provider, unfinished, self.new_key)?;
        (self.after)("the new key is there")?;
        rename(unfinished, new)?;
        (self.after)("the new folder has its name")
    }

    /// From here on the new folder is the truth.
    fn delete_old_key(&self, store: &Provider, key: Key) -> Result<()> {
        key.delete()?;
        if store.key(&HSTRING::from(self.old_key))?.is_some() {
            return Err(failed_because("Windows didn't delete a key"));
        }
        (self.after)("the old key is gone")
    }

    fn mark(&self, new: &Path) -> Result<()> {
        let files = SealedFiles::open_existing(self.provider, new, self.new_key)?;
        // Under another name first, so that it is whole or not there, also after a power cut.
        let next = new.join("mark");
        write(&next, &files.sealed(MARK, &[1])?)?;
        rename(&next, &sealed(new, MARK))?;
        (self.after)("the mark is there")
    }

    fn throw_away(&self, folder: &Path) -> Result<()> {
        match fs::remove_dir_all(folder) {
            Err(error) if error.kind() != ErrorKind::NotFound => Err(unread(error)),
            Err(_) => Ok(()),
            Ok(()) => (self.after)("an unfinished folder is gone"),
        }
    }

    /// What nobody can read any more. If the old key is there, a plain copy made it again, and the files are that one's.
    fn clear_old(&self) -> Result<()> {
        let file = self.old.join(STORAGE_KEY);
        // Without it a plain copy could be about to start new lists. While it is there and its key isn't, none starts.
        let Some(held) = hold(&file)? else {
            return Ok(());
        };
        if Provider::open(self.provider)?
            .key(&HSTRING::from(self.old_key))?
            .is_some()
        {
            return Ok(());
        }
        for name in lists(self.old)? {
            fs::remove_file(sealed(self.old, &name)).map_err(unread)?;
            (self.after)("an old list is gone")?;
        }
        if is_there(&self.old.join(SETTINGS))? {
            fs::remove_file(self.old.join(SETTINGS)).map_err(unread)?;
            (self.after)("the old settings are gone")?;
        }
        drop(held);
        fs::remove_file(&file).map_err(unread)?;
        (self.after)("the old storage key is gone")?;
        // Only if it is empty.
        fs::remove_dir(self.old).map_err(unread)
    }
}

fn unread(error: std::io::Error) -> PlatformError {
    file_failed("Tiptop can't move its files", &error)
}

fn sealed(folder: &Path, name: &str) -> PathBuf {
    folder.join(format!("{name}.sealed"))
}

/// Only a clear "not found" from Windows is a no.
fn is_there(path: &Path) -> Result<bool> {
    path.try_exists().map_err(unread)
}

/// The file, which nobody else can open or delete until it is dropped, and what is in it. `None` if there is none.
fn hold(file: &Path) -> Result<Option<(fs::File, Vec<u8>)>> {
    let mut open = match fs::File::options().read(true).share_mode(0).open(file) {
        Ok(open) => open,
        Err(error) if error.kind() == ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(unread(error)),
    };
    let mut bytes = Vec::new();
    (&mut open)
        .take(SEALED_KEY as u64 + 1)
        .read_to_end(&mut bytes)
        .map_err(unread)?;
    if bytes.len() != SEALED_KEY {
        return Err(failed_because("Tiptop's storage key is damaged"));
    }
    Ok(Some((open, bytes)))
}

fn bounded(file: &Path) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    let open = fs::File::open(file).map_err(unread)?;
    open.take(LARGEST + 1)
        .read_to_end(&mut bytes)
        .map_err(unread)?;
    if bytes.len() as u64 > LARGEST {
        return Err(failed_because("One of Tiptop's files is too large"));
    }
    Ok(bytes)
}

/// Comes back only when that is on the disk.
fn rename(from: &Path, to: &Path) -> Result<()> {
    let flags = if from.is_dir() {
        MOVEFILE_WRITE_THROUGH
    } else {
        MOVEFILE_WRITE_THROUGH | MOVEFILE_REPLACE_EXISTING
    };
    let (from, to) = (HSTRING::from(from), HSTRING::from(to));
    let mut tries = 0;
    // A virus scanner may still look at what was just written, and then Windows refuses.
    while let Err(error) = unsafe { MoveFileExW(&from, &to, flags) } {
        tries += 1;
        if tries == 20 {
            let why = format!("Tiptop can't move its files: {error}");
            return Err(failed_because(&why));
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    Ok(())
}

// MARK: What is in the old folder

/// Everything that a copy of the app ever saved. See `Storage`.
fn is_known(name: &str) -> bool {
    let is_id = |id: &str| {
        id.len() == 32
            && id
                .bytes()
                .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
    };
    matches!(
        name,
        "account" | "devices" | "hosts" | "pin" | "viewer" | "wallpapers" | super::FORGETTING
    ) || name
        .strip_prefix("wallpaper-")
        .is_some_and(|rest| is_id(rest.strip_suffix("-pictures").unwrap_or(rest)))
}

/// The files that end like a list, without that end. A leftover of a save that was cut short ends differently.
fn sealed_names(folder: &Path) -> Result<Vec<String>> {
    let entries = match fs::read_dir(folder) {
        Err(error) if error.kind() == ErrorKind::NotFound => return Ok(vec![]),
        entries => entries.map_err(unread)?,
    };
    let mut names = vec![];
    for entry in entries {
        let name = entry.map_err(unread)?.file_name();
        let name = name.to_string_lossy();
        if !name.to_ascii_lowercase().ends_with(".sealed") {
            continue;
        }
        if names.len() == MOST_LISTS {
            return Err(failed_because("Tiptop has too many files"));
        }
        // Otherwise the whole name, which nothing knows.
        names.push(name.strip_suffix(".sealed").unwrap_or(&name).to_string());
    }
    names.sort();
    Ok(names)
}

fn has_lists(folder: &Path) -> Result<bool> {
    Ok(!sealed_names(folder)?.is_empty())
}

/// Nothing is ever left out silently: `pin` counts the wrong tries.
fn lists(folder: &Path) -> Result<Vec<String>> {
    let names = sealed_names(folder)?;
    match names.iter().find(|name| !is_known(name)) {
        Some(name) => Err(failed_because(&format!(
            "Tiptop doesn't know its file {name}"
        ))),
        None => Ok(names),
    }
}

// MARK: Packages

/// The app's own package, as the Store names it.
const OWN_FAMILY: &str = "biskremer.TiptopRemote_drsmqkmzvjyq0";

/// The name Windows has for the package this runs from. `None`: a plain copy. Everything that isn't a clear answer is an error.
pub fn package() -> Result<Option<String>> {
    only_own(family(|size, room| unsafe {
        GetCurrentPackageFamilyName(size, Some(room))
    })?)
}

/// Another package, such as one for a trial, would take the lists with it when it is removed.
fn only_own(family: Option<String>) -> Result<Option<String>> {
    match family {
        Some(name) if name != OWN_FAMILY => Err(failed_because(&format!(
            "Tiptop doesn't start in the package {name}"
        ))),
        family => Ok(family),
    }
}

fn family(ask: impl FnOnce(*mut u32, PWSTR) -> WIN32_ERROR) -> Result<Option<String>> {
    let (mut room, mut size) = ([0u16; 256], 256);
    match ask(&mut size, PWSTR(room.as_mut_ptr())) {
        ERROR_SUCCESS if (2..=256).contains(&size) => {
            // With a zero at the end.
            let name = String::from_utf16(&room[..size as usize - 1]);
            Ok(Some(
                name.map_err(|error| failed_because(&error.to_string()))?,
            ))
        }
        APPMODEL_ERROR_NO_PACKAGE => Ok(None),
        WIN32_ERROR(code) => Err(failed_because(&format!(
            "Windows doesn't say what kind of app this is ({code})"
        ))),
    }
}

/// Closes itself.
struct Handle(HANDLE);

impl Drop for Handle {
    fn drop(&mut self) {
        let _ = unsafe { CloseHandle(self.0) };
    }
}

/// Whether this Windows user has a copy of the app open that isn't from the package `own`.
fn is_plain_open(own: &str) -> Result<bool> {
    let unknown = |error: windows::core::Error| {
        failed_because(&format!("Windows doesn't say which apps are open: {error}"))
    };
    let session = |process| {
        let mut session = 0;
        unsafe { ProcessIdToSessionId(process, &mut session) }.map(|()| session)
    };
    let me = std::process::id();
    let mine = session(me).map_err(unknown)?;
    let all = Handle(unsafe { CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0) }.map_err(unknown)?);
    let mut entry = PROCESSENTRY32W {
        dwSize: size_of::<PROCESSENTRY32W>() as u32,
        ..Default::default()
    };
    unsafe { Process32FirstW(all.0, &mut entry) }.map_err(unknown)?;
    loop {
        let end = entry.szExeFile.iter().position(|unit| *unit == 0);
        let name = String::from_utf16_lossy(&entry.szExeFile[..end.unwrap_or(0)]);
        let process = entry.th32ProcessID;
        if process != me && name.eq_ignore_ascii_case("Tiptop Remote.exe") {
            match unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, process) } {
                Ok(open) => {
                    let open = Handle(open);
                    let theirs = family(|size, room| unsafe {
                        GetPackageFamilyName(open.0, size, Some(room))
                    })?;
                    if theirs.as_deref() != Some(own) {
                        return Ok(true);
                    }
                }
                // Another person's, who is signed in as well, or one that just ended.
                Err(_) if session(process).is_ok_and(|theirs| theirs == mine) => return Ok(true),
                Err(_) => {}
            }
        }
        match unsafe { Process32NextW(all.0, &mut entry) } {
            Ok(()) => {}
            Err(error) if error.code() == ERROR_NO_MORE_FILES.to_hresult() => return Ok(false),
            Err(error) => return Err(unknown(error)),
        }
    }
}

#[cfg(test)]
mod tests;
