//! New versions for the Windows app, which no store brings. A small list names the newest one, and our update key signs it. The key's other half
//! is only with whoever releases. Nothing that the list, the website or the file says counts before the signature is checked.
//!
//! ```text
//! <the Ed25519 signature of everything below, in base64>
//! tiptop windows update v1
//! version 1.27.105
//! build 1800
//! size 98765432
//! sha256 <64 small hex letters>
//! date 2027-01-05T10:00:00Z
//! ```
//!
//! The same key signs what Macs take, so the first signed line says what this is for. Later lines are for later apps.

use std::{
    ffi::OsString,
    fs,
    io::{Read, Write},
    path::{Path, PathBuf},
    time::Duration,
};

use aws_lc_rs::signature::{ED25519, UnparsedPublicKey};
use base64::{Engine, engine::general_purpose::STANDARD};
use bytes::Bytes;
use http_body_util::{BodyExt, Full, Limited};
use hyper::{Request, Response, StatusCode, body::Incoming, header};
use sha2::{Digest, Sha256};
use tokio::time::timeout;

use crate::newest::client;

/// Where the list and the files are, and who signs. A release has exactly this one: nothing on the PC can name another.
#[derive(Clone)]
pub(crate) struct Source {
    list: String,
    files: String,
    key: [u8; 32],
    only_https: bool,
}

impl Source {
    pub(crate) fn ours() -> Self {
        Self {
            list: "https://updates.tiptop.biskremer.com/windows.txt".into(),
            files: "https://github.com/BiskremMuhammad/tiptop-updates/releases/download".into(),
            // `TIPTOP_UPDATE_KEY` of the Mac app, and a test holds the two together.
            key: [
                0x58, 0xb7, 0x58, 0x12, 0x85, 0x18, 0xdd, 0xfc, 0xc0, 0x5d, 0x8f, 0xa3, 0x7c, 0x97,
                0x2c, 0x79, 0x4a, 0x86, 0xe6, 0xd5, 0x5b, 0x43, 0xce, 0xb6, 0x8b, 0x21, 0x09, 0x66,
                0x91, 0xa4, 0xec, 0x8d,
            ],
            only_https: true,
        }
    }

    /// For trying a real update on GitHub's machine. Never in a release.
    #[cfg(feature = "demo")]
    pub(crate) fn pretend(home: &str, key: &str) -> Option<Self> {
        Some(Self {
            list: format!("{home}/windows.txt"),
            files: home.into(),
            key: STANDARD.decode(key).ok()?.try_into().ok()?,
            only_https: false,
        })
    }
}

const PURPOSE: &str = "tiptop windows update v1";
const FILE: &str = "Tiptop-Setup.exe";
const LARGEST_LIST: usize = 4096;
const LARGEST_FILE: u64 = 500 << 20;
/// For the whole list.
const PATIENCE: Duration = Duration::from_secs(15);
/// The file may take long, but not say nothing for long.
const SILENCE: Duration = Duration::from_secs(30);
const LONGEST: Duration = Duration::from_secs(60 * 60);

#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
#[cfg_attr(all(windows, feature = "uniffi"), derive(uniffi::Error))]
pub enum UpdateError {
    #[error("no network")]
    Offline,
    #[error("it didn't work")]
    Failed,
    /// The signature or the file is wrong.
    #[error("not safe")]
    Unsafe,
}
use UpdateError::{Failed, Offline, Unsafe};

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Version {
    pub name: String,
    pub build: u32,
    size: u64,
    sum: [u8; 32],
}

/// The signature comes first, over the bytes as they came.
fn read(list: &[u8], key: &[u8; 32]) -> Result<Version, UpdateError> {
    if list.len() > LARGEST_LIST {
        return Err(Failed);
    }
    let end = list.iter().position(|byte| *byte == b'\n').ok_or(Unsafe)?;
    let (signature, signed) = (&list[..end], &list[end + 1..]);
    let signature = STANDARD.decode(signature).map_err(|_| Unsafe)?;
    UnparsedPublicKey::new(&ED25519, key)
        .verify(signed, &signature)
        .map_err(|_| Unsafe)?;
    parse(signed).ok_or(Unsafe)
}

fn parse(signed: &[u8]) -> Option<Version> {
    let mut lines = std::str::from_utf8(signed).ok()?.split('\n');
    if lines.next()? != PURPOSE {
        return None;
    }
    let mut next = |name: &str| lines.next()?.strip_prefix(name)?.strip_prefix(' ');
    let (name, build, size) = (next("version")?, next("build")?, next("size")?);
    let (sum, _date) = (next("sha256")?, next("date")?);
    let is_number = |text: &str| {
        (1..=10).contains(&text.len())
            && !text.starts_with('0')
            && text.bytes().all(|byte| byte.is_ascii_digit())
    };
    let is_name = name.len() <= 12
        && name.split('.').count() == 3
        && name.split('.').all(|part| part == "0" || is_number(part));
    if !is_name || !is_number(build) || !is_number(size) || sum.len() != 64 {
        return None;
    }
    let size = size.parse().ok().filter(|size| *size <= LARGEST_FILE)?;
    let digit = |byte: u8| match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'a'..=b'f' => Some(byte - b'a' + 10),
        _ => None,
    };
    let mut bytes = [0; 32];
    for (byte, pair) in bytes.iter_mut().zip(sum.as_bytes().as_chunks::<2>().0) {
        *byte = digit(pair[0])? << 4 | digit(pair[1])?;
    }
    Some(Version {
        name: name.into(),
        build: build.parse().ok()?,
        size,
        sum: bytes,
    })
}

/// The newest version, if it is newer than this one and not older than any that was ever accepted here.
pub(crate) async fn look(
    source: &Source,
    own: u32,
    highest: u32,
) -> Result<Option<Version>, UpdateError> {
    let whole = async {
        let reply = ask(source, &source.list).await?;
        match reply.status() {
            StatusCode::OK => {}
            // No version is out.
            StatusCode::NOT_FOUND => return Ok(None),
            _ => return Err(Failed),
        }
        let list = Limited::new(reply.into_body(), LARGEST_LIST)
            .collect()
            .await
            .map_err(|error| {
                if error.is::<http_body_util::LengthLimitError>() {
                    Failed
                } else {
                    Offline
                }
            })?;
        read(&list.to_bytes(), &source.key).map(Some)
    };
    let found = timeout(PATIENCE, whole).await.unwrap_or(Err(Offline))?;
    Ok(found.filter(|one| one.build > own && one.build >= highest))
}

async fn ask(source: &Source, address: &str) -> Result<Response<Incoming>, UpdateError> {
    let client = client(source.only_https).ok_or(Failed)?;
    let request = Request::get(address)
        // Whoever keeps the files learns nothing else.
        .header(header::USER_AGENT, "Tiptop")
        .body(Full::<Bytes>::default())
        .map_err(|_| Failed)?;
    client.request(request).await.map_err(|_| Offline)
}

/// What an installer that ran from here left behind.
#[cfg_attr(not(windows), expect(dead_code))]
pub(crate) fn clear(place: &Path) {
    let _ = fs::remove_dir_all(place);
}

/// Loads the file into a new folder of its own in `place`, and checks it there. `heard` gets the percent.
pub(crate) async fn load(
    source: &Source,
    version: &Version,
    place: &Path,
    heard: impl Fn(u8),
) -> Result<Loaded, UpdateError> {
    // The address is made here, from what was signed.
    let mut address = format!(
        "{}/windows%2Fv{}%2B{}/{FILE}",
        source.files, version.name, version.build
    );
    let mut random = [0; 16];
    getrandom::fill(&mut random).map_err(|_| Failed)?;
    let name: String = random.iter().map(|byte| format!("{byte:02x}")).collect();
    // Cleans up after itself, also when the app stops waiting.
    let folder = Folder(place.join(name));
    fs::create_dir_all(&folder.0).map_err(|_| Failed)?;

    let whole = async {
        let mut turns = 0;
        let mut body = loop {
            let reply = timeout(SILENCE, ask(source, &address)).await;
            let reply = reply.unwrap_or(Err(Offline))?;
            match reply.status() {
                StatusCode::OK => break reply.into_body(),
                // GitHub leads on to where it keeps the files. What comes from there has to fit what was signed, wherever it is.
                StatusCode::FOUND | StatusCode::TEMPORARY_REDIRECT if turns < 3 => {
                    turns += 1;
                    let next = reply.headers().get(header::LOCATION);
                    let next = next.and_then(|next| next.to_str().ok()).ok_or(Failed)?;
                    if source.only_https && !next.starts_with("https://") {
                        return Err(Failed);
                    }
                    address = next.into();
                }
                _ => return Err(Failed),
            }
        };
        let mut file = new_file(&folder.0.join(FILE)).map_err(|_| Failed)?;
        let (mut got, mut told) = (0u64, 0);
        heard(0);
        while let Some(frame) = timeout(SILENCE, body.frame()).await.map_err(|_| Offline)? {
            let Ok(data) = frame.map_err(|_| Offline)?.into_data() else {
                continue;
            };
            got += data.len() as u64;
            if got > version.size {
                return Err(Unsafe);
            }
            file.write_all(&data).map_err(|_| Failed)?;
            let percent = (got * 100 / version.size) as u8;
            if percent != told {
                told = percent;
                heard(percent);
            }
        }
        if got < version.size {
            return Err(Offline);
        }
        file.sync_all().map_err(|_| Failed)
    };
    timeout(LONGEST, whole).await.unwrap_or(Err(Offline))?;

    // Opened anew, because Windows starts no program that somebody may still write to. From here on nobody can change it, and only then is it read.
    let file = held(&folder.0.join(FILE)).map_err(|_| Failed)?;
    let loaded = Loaded {
        file: Some(file),
        folder,
        sum: version.sum,
    };
    loaded.check()?;
    Ok(loaded)
}

#[cfg(windows)]
fn new_file(path: &Path) -> std::io::Result<fs::File> {
    use std::os::windows::fs::OpenOptionsExt;
    let mut options = fs::File::options();
    options.write(true).create_new(true).share_mode(0);
    options.open(path)
}
#[cfg(windows)]
fn held(path: &Path) -> std::io::Result<fs::File> {
    use std::os::windows::fs::OpenOptionsExt;
    const ONLY_READING: u32 = 1;
    let mut options = fs::File::options();
    options.read(true).share_mode(ONLY_READING).open(path)
}
#[cfg(not(windows))]
fn new_file(path: &Path) -> std::io::Result<fs::File> {
    fs::File::options().write(true).create_new(true).open(path)
}
#[cfg(not(windows))]
fn held(path: &Path) -> std::io::Result<fs::File> {
    fs::File::open(path)
}

struct Folder(PathBuf);
impl Drop for Folder {
    fn drop(&mut self) {
        // A running installer stays. The next start of the app clears that.
        let _ = fs::remove_dir_all(&self.0);
    }
}

/// An installer that is the signed one. As long as this lives, nobody can change or swap the file.
pub(crate) struct Loaded {
    file: Option<fs::File>,
    folder: Folder,
    sum: [u8; 32],
}

impl Loaded {
    /// Of the open file, and that nothing lies beside it which it could load.
    fn check(&self) -> Result<(), UpdateError> {
        use std::io::Seek;
        let mut file = self.file.as_ref().ok_or(Failed)?;
        file.rewind().map_err(|_| Failed)?;
        let mut sum = Sha256::new();
        let mut part = vec![0; 1 << 16];
        loop {
            match file.read(&mut part).map_err(|_| Failed)? {
                0 => break,
                count => sum.update(&part[..count]),
            }
        }
        if sum.finalize()[..] != self.sum {
            return Err(Unsafe);
        }
        let all: Vec<OsString> = fs::read_dir(&self.folder.0)
            .and_then(|all| all.map(|one| one.map(|one| one.file_name())).collect())
            .map_err(|_| Failed)?;
        if all != [OsString::from(FILE)] {
            return Err(Unsafe);
        }
        Ok(())
    }

    /// Checks it once more and starts it. The installer closes this app if it is still open.
    #[cfg_attr(not(windows), expect(dead_code))]
    pub(crate) fn start(&self, options: &[&str]) -> Result<(), UpdateError> {
        self.check()?;
        let mut command = std::process::Command::new(self.folder.0.join(FILE));
        command.args(["/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART"]);
        command.args(options).current_dir(&self.folder.0);
        command.spawn().map(drop).map_err(|_| Failed)
    }
}

impl Drop for Loaded {
    fn drop(&mut self) {
        // Before the folder goes, or Windows keeps it.
        self.file = None;
    }
}

#[cfg(test)]
mod tests;
