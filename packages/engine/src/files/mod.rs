//! Files both ways over an open session. See "Files" in `PROTOCOL.md`. The Swift version is `FileTransfers.swift`.
//!
//! All work happens on a thread of its own, so a slow disk never holds up the picture or the keyboard.

mod disk;
mod pace;
#[cfg(test)]
mod tests;

use std::{
    collections::{HashSet, VecDeque},
    io,
    path::{Path, PathBuf},
    sync::{
        Arc, Mutex, PoisonError,
        atomic::{AtomicUsize, Ordering},
        mpsc,
    },
    time::{Duration, Instant},
};

use bytes::{Buf, BytesMut};

pub use disk::remove_leftovers;

use crate::{
    channel::{Sender, decode, start_frame},
    error::{Error, PlatformError},
    message::{FileAck, FileItem, FileOffer, FileRequest, FileStop, FilesCopied, MessageType},
};
use disk::{Folder, Source, Writing, place, safe};
use pace::Pace;

const PIECE: usize = 64 * 1024;
/// Received but not yet dealt with.
const MOST_WAITING: usize = 8 << 20;
const MOST_ITEMS: usize = 10_000;
/// All names of an offer together, in bytes.
const MOST_NAMES: usize = 8 << 20;
/// An offer is cut into parts of about this size.
const PART: usize = 64 * 1024;
const LARGEST_PART: usize = 128 * 1024;
const LARGEST_NOTE: usize = 4096;

/// Why files didn't arrive. Nothing of them was saved.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum FileProblem {
    Cancelled,
    NoSpace,
    /// A file changed while it was on its way.
    Changed,
    /// More than 10,000.
    TooMany,
    /// A Mac app. It would arrive broken.
    IsApp,
    /// The other device doesn't know about files yet.
    NeedsUpdate,
    /// The other device stopped answering.
    Stalled,
    /// The session ended first.
    Disconnected,
    Failed,
}

impl FileProblem {
    /// What the other side is told.
    fn reason(self) -> &'static str {
        match self {
            Self::Cancelled => "cancelled",
            Self::NoSpace => "noSpace",
            Self::Changed => "changed",
            Self::TooMany => "tooMany",
            Self::IsApp => "isApp",
            _ => "failed",
        }
    }

    fn from_reason(reason: &str) -> Self {
        match reason {
            "cancelled" => Self::Cancelled,
            "noSpace" => Self::NoSpace,
            "changed" => Self::Changed,
            "tooMany" => Self::TooMany,
            "isApp" => Self::IsApp,
            _ => Self::Failed,
        }
    }
}

impl From<io::Error> for FileProblem {
    fn from(error: io::Error) -> Self {
        match error.kind() {
            io::ErrorKind::StorageFull | io::ErrorKind::QuotaExceeded => Self::NoSpace,
            _ => Self::Failed,
        }
    }
}

/// Only an encoding error, which can't happen. A dead connection shows up elsewhere.
impl From<Error> for FileProblem {
    fn from(_: Error) -> Self {
        Self::Failed
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum FileState {
    Moving,
    /// Where the files are now. Empty when they were sent.
    Done {
        places: Vec<String>,
    },
    Stopped {
        why: FileProblem,
    },
}

/// What the person sees about one transfer.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct FileProgress {
    pub id: u32,
    pub is_sending: bool,
    /// The first file or folder, and how many were picked.
    pub name: String,
    pub count: u32,
    pub bytes: u64,
    pub total: u64,
    /// Links inside that weren't sent.
    pub left_out: u32,
    pub state: FileState,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FileNews {
    /// Files were copied on the host and can be fetched. `count` 0: no longer.
    Copied {
        /// For [`FileTransfers::fetch`].
        id: u32,
        count: u32,
        name: String,
    },
    Moved(FileProgress),
}

/// A file the app can only read through the system, such as one the person picked on Android.
#[cfg_attr(all(feature = "uniffi", not(windows)), uniffi::export(foreign))]
pub trait FileContent: Send + Sync {
    /// The next bytes, at most this many. Empty at the end.
    fn read(&self, most: u32) -> Result<Vec<u8>, PlatformError>;
    /// Not needed any more, however it went.
    fn finished(&self) -> Result<(), PlatformError>;
}

/// Tells the app that it isn't needed any more, however it went.
pub struct Lent(Arc<dyn FileContent>);

impl Lent {
    pub fn new(content: Arc<dyn FileContent>) -> Self {
        Self(content)
    }
}

impl Drop for Lent {
    fn drop(&mut self) {
        let _ = self.0.finished();
    }
}

/// Something to send.
pub enum Outgoing {
    /// A file or folder.
    Path(PathBuf),
    /// `size` must be exactly what `content` gives.
    Lent {
        name: String,
        size: u64,
        content: Lent,
    },
}

/// Settings that only tests change.
#[derive(Clone, Copy)]
pub struct Limits {
    /// How long the other side has to answer an offer.
    pub answer: Duration,
    /// How long nothing may be confirmed.
    pub stall: Duration,
    pub free_space: fn(&Path) -> u64,
}

impl Default for Limits {
    fn default() -> Self {
        Self {
            answer: Duration::from_secs(10),
            stall: Duration::from_secs(60),
            free_space: disk::free_space,
        }
    }
}

/// Dropping it, or [`close`](Self::close), ends everything. What was only half received is deleted.
pub struct FileTransfers {
    jobs: mpsc::Sender<Post>,
    waiting: Arc<AtomicUsize>,
    /// An offer whose other parts are still to come.
    listing: Mutex<Option<Listing>>,
}

struct Post {
    job: Job,
    weight: usize,
}

enum Job {
    Send(Vec<Outgoing>),
    Copy(Vec<PathBuf>),
    Fetch(u32),
    Cancel(u32),
    Close,
    // From the other side:
    Copied(FilesCopied),
    Request(u32),
    /// More of this offer follows.
    Part(u32),
    Offer(Listing),
    Ack(FileAck),
    Data(BytesMut),
    Stop(FileStop),
}

impl FileTransfers {
    /// `inbox`: where received files go. `news` runs on the thread of the files.
    pub fn start(
        sender: Sender,
        is_host: bool,
        inbox: PathBuf,
        news: impl Fn(FileNews) + Send + 'static,
    ) -> io::Result<Self> {
        Self::start_with(sender, is_host, inbox, Limits::default(), news)
    }

    pub fn start_with(
        sender: Sender,
        is_host: bool,
        inbox: PathBuf,
        limits: Limits,
        news: impl Fn(FileNews) + Send + 'static,
    ) -> io::Result<Self> {
        let (jobs, posts) = mpsc::channel();
        let waiting = Arc::<AtomicUsize>::default();
        let worker = Worker {
            sender,
            inbox,
            limits,
            news: Box::new(news),
            next_id: if is_host { 2 } else { 1 },
            queue: VecDeque::new(),
            sending: None,
            receiving: None,
            copied: None,
            offered: None,
            asked: None,
            reported: Instant::now(),
        };
        let weight = waiting.clone();
        std::thread::Builder::new()
            .name("tiptop files".into())
            .spawn(move || worker.run(&posts, &weight))?;
        Ok(Self {
            jobs,
            waiting,
            listing: Mutex::default(),
        })
    }

    // MARK: What the person does

    /// Sends files and folders to the other device. More than one call at a time wait for each other.
    pub fn send(&self, things: Vec<Outgoing>) {
        self.post(Job::Send(things));
    }

    /// Host: these files were just copied here. An empty list takes that back. Nothing is sent before the viewer asks.
    pub fn copied(&self, paths: Vec<PathBuf>) {
        self.post(Job::Copy(paths));
    }

    /// Viewer: gets what [`FileNews::Copied`] told about. Nothing if something else was copied meanwhile: the person agreed to
    /// what they saw.
    pub fn fetch(&self, id: u32) {
        self.post(Job::Fetch(id));
    }

    pub fn cancel(&self, id: u32) {
        self.post(Job::Cancel(id));
    }

    pub fn close(&self) {
        self.post(Job::Close);
    }

    fn post(&self, job: Job) {
        let _ = self.jobs.send(Post { job, weight: 0 });
    }

    // MARK: Messages

    /// `false` if the message isn't about files. One message at a time. An error means the connection must be closed.
    pub(crate) fn receive(&self, kind: MessageType, payload: BytesMut) -> Result<bool, Error> {
        let most = match kind {
            MessageType::FilesCopied
            | MessageType::FileRequest
            | MessageType::FileAck
            | MessageType::FileStop => LARGEST_NOTE,
            MessageType::FileOffer => LARGEST_PART,
            MessageType::FileData => 4 + PIECE,
            _ => return Ok(false),
        };
        if payload.len() > most {
            return Err(Error::broken("too long for a message about files"));
        }
        let weight = payload.len() + 256;
        let job = match kind {
            MessageType::FilesCopied => {
                let mut copied: FilesCopied = decode(&payload)?;
                if copied.name.len() > 1024 {
                    return Err(Error::broken("name too long"));
                }
                copied.name = safe(&copied.name);
                Job::Copied(copied)
            }
            MessageType::FileRequest => Job::Request(decode::<FileRequest>(&payload)?.id),
            MessageType::FileOffer => self.listed(decode(&payload)?)?,
            MessageType::FileAck => Job::Ack(decode(&payload)?),
            // A copy: a small piece may sit in the buffer of a large message and keep all of it alive.
            MessageType::FileData if payload.len() > 4 => Job::Data(payload[..].into()),
            MessageType::FileData => return Err(Error::broken("no data")),
            _ => {
                let stop: FileStop = decode(&payload)?;
                let mut listing = self.listing();
                if listing.as_ref().is_some_and(|list| list.id == stop.id) {
                    *listing = None;
                }
                Job::Stop(stop)
            }
        };
        // While the disk is slow, only so much may wait.
        if self.waiting.fetch_add(weight, Ordering::SeqCst) + weight > MOST_WAITING {
            return Err(Error::broken("files come faster than was agreed"));
        }
        let _ = self.jobs.send(Post { job, weight });
        Ok(true)
    }

    fn listing(&self) -> std::sync::MutexGuard<'_, Option<Listing>> {
        self.listing.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn listed(&self, offer: FileOffer) -> Result<Job, Error> {
        let mut listing = self.listing();
        let mut list = listing.take().unwrap_or_else(|| Listing::new(offer.id));
        let (id, more) = (offer.id, offer.more == Some(true));
        list.add(offer)?;
        if more {
            *listing = Some(list);
            return Ok(Job::Part(id));
        }
        Ok(Job::Offer(list))
    }
}

/// An offer as it comes in, part by part, with everything about it that can be judged without touching the disk.
struct Listing {
    id: u32,
    items: Vec<FileItem>,
    total: u64,
    left_out: u32,
    folders: HashSet<Vec<String>>,
    seen: HashSet<Vec<String>>,
    /// Bytes in all names.
    names: usize,
}

impl Listing {
    fn new(id: u32) -> Self {
        Self {
            id,
            items: Vec::new(),
            total: 0,
            left_out: 0,
            folders: HashSet::from([Vec::new()]),
            seen: HashSet::new(),
            names: 0,
        }
    }

    fn add(&mut self, offer: FileOffer) -> Result<(), Error> {
        let bad = || Error::broken("not a usable list of files");
        let left_out = offer.left_out.unwrap_or(0);
        if offer.id != self.id
            || offer.items.is_empty()
            || self.items.len() + offer.items.len() > MOST_ITEMS
            || left_out > 1_000_000
        {
            return Err(bad());
        }
        for item in &offer.items {
            let Some((_, parent)) = item.path.split_last() else {
                return Err(bad());
            };
            self.names += item.path.iter().map(String::len).sum::<usize>();
            if item.path.len() > 32
                || self.names > MOST_NAMES
                || !item.path.iter().all(|name| is_name(name))
                || !self.folders.contains(parent)
                || !self.seen.insert(item.path.clone())
            {
                return Err(bad());
            }
            match item.size {
                Some(size) => self.total = self.total.checked_add(size).ok_or_else(bad)?,
                None => _ = self.folders.insert(item.path.clone()),
            }
        }
        self.items.extend(offer.items);
        self.left_out = left_out;
        Ok(())
    }
}

fn is_name(name: &str) -> bool {
    !matches!(name, "" | "." | "..")
        && name.encode_utf16().count() <= 255
        && !name.contains(['\0', '/'])
}

/// Lives on its own thread.
struct Worker {
    sender: Sender,
    inbox: PathBuf,
    limits: Limits,
    news: Box<dyn Fn(FileNews) + Send>,
    next_id: u32,
    queue: VecDeque<Vec<Outgoing>>,
    sending: Option<Sending>,
    receiving: Option<Receiving>,
    /// On the host, and what the viewer was told about it.
    copied: Option<(u32, Vec<PathBuf>)>,
    offered: Option<FilesCopied>,
    asked: Option<FilesCopied>,
    reported: Instant,
}

struct Sending {
    progress: FileProgress,
    /// The rest of the offer.
    parts: VecDeque<FileOffer>,
    /// Still to be read.
    files: VecDeque<Source>,
    now: Option<(disk::Reading, u64)>,
    sent: u64,
    pace: Pace,
    started: Instant,
    is_answered: bool,
    /// When something last came back, or was read from a slow disk.
    moved: Instant,
}

struct Receiving {
    progress: FileProgress,
    /// What goes to the inbox in the end.
    top: Vec<PathBuf>,
    /// Still to come.
    files: VecDeque<(PathBuf, u64)>,
    now: Option<(Writing, u64)>,
    // Last: everything in it must be closed before it is deleted.
    _folder: Folder,
}

impl Worker {
    fn run(mut self, posts: &mpsc::Receiver<Post>, waiting: &AtomicUsize) {
        loop {
            let post = match self.deadline() {
                None => posts.recv().ok(),
                Some(at) => {
                    match posts.recv_timeout(at.saturating_duration_since(Instant::now())) {
                        Ok(post) => Some(post),
                        Err(mpsc::RecvTimeoutError::Disconnected) => None,
                        Err(mpsc::RecvTimeoutError::Timeout) => {
                            self.give_up();
                            continue;
                        }
                    }
                }
            };
            let Some(Post { job, weight }) = post else {
                break;
            };
            waiting.fetch_sub(weight, Ordering::SeqCst);
            if matches!(job, Job::Close) {
                break;
            }
            self.work(job);
        }
        self.queue.clear();
        self.stop_sending(FileProblem::Disconnected, false);
        self.stop_receiving(FileProblem::Disconnected, false);
    }

    /// Someone who stops answering must not keep it going forever.
    fn deadline(&self) -> Option<Instant> {
        let sending = self.sending.as_ref()?;
        let stalled = sending.moved + self.limits.stall;
        Some(if sending.is_answered {
            stalled
        } else {
            stalled.min(sending.started + self.limits.answer)
        })
    }

    fn give_up(&mut self) {
        let answered = self.sending.as_ref().is_some_and(|now| now.is_answered);
        let why = if answered {
            FileProblem::Stalled
        } else {
            FileProblem::NeedsUpdate
        };
        if self.deadline().is_some_and(|at| at <= Instant::now()) {
            self.stop_sending(why, true);
        }
    }

    fn work(&mut self, job: Job) {
        match job {
            Job::Send(things) if things.is_empty() => {}
            Job::Send(things) => {
                self.queue.push_back(things);
                self.send_next();
            }
            Job::Copy(paths) => self.copy(paths),
            Job::Fetch(id) => {
                if let (Some(offered), None, None) = (&self.offered, &self.asked, &self.receiving)
                    && offered.id == id
                {
                    self.asked = Some(offered.clone());
                    self.tell(MessageType::FileRequest, &FileRequest { id: offered.id });
                }
            }
            Job::Cancel(id) => self.stop(id, FileProblem::Cancelled, true),
            Job::Copied(copied) => {
                let (id, count, name) = (copied.id, copied.count, copied.name.clone());
                self.offered = (count > 0).then_some(copied);
                (self.news)(FileNews::Copied { id, count, name });
            }
            Job::Request(id) => self.requested(id),
            Job::Part(id) => {
                if self.may_offer(id) {
                    self.tell(MessageType::FileAck, &FileAck { id, bytes: 0 });
                }
            }
            Job::Offer(list) => {
                if self.may_offer(list.id) {
                    self.accept(list);
                }
            }
            Job::Ack(ack) => self.confirmed(ack),
            Job::Data(data) => self.store(data),
            Job::Stop(stop) => {
                let why = FileProblem::from_reason(&stop.reason);
                self.stop(stop.id, why, false);
                if let Some(asked) = self.asked.take_if(|asked| asked.id == stop.id) {
                    let progress = FileProgress {
                        state: FileState::Stopped { why },
                        ..FileProgress::new(asked.id, false, asked.name, asked.count, 0)
                    };
                    (self.news)(FileNews::Moved(progress));
                }
            }
            Job::Close => {}
        }
    }

    fn stop(&mut self, id: u32, why: FileProblem, tell: bool) {
        if self
            .sending
            .as_ref()
            .is_some_and(|now| now.progress.id == id)
        {
            self.stop_sending(why, tell);
        }
        if (self.receiving.as_ref()).is_some_and(|now| now.progress.id == id) {
            self.stop_receiving(why, tell);
        }
    }

    fn tell(&self, kind: MessageType, message: &impl serde::Serialize) {
        let _ = self.sender.send_json(kind, message);
    }

    fn refuse(&self, id: u32, why: FileProblem) {
        let reason = why.reason().into();
        self.tell(MessageType::FileStop, &FileStop { id, reason });
    }

    fn new_id(&mut self) -> u32 {
        let id = self.next_id;
        self.next_id = self.next_id.wrapping_add(2);
        id
    }

    /// Dozens of updates a second are plenty.
    fn moved(&mut self, progress: &FileProgress) {
        if self.reported.elapsed() > Duration::from_millis(50) {
            self.reported = Instant::now();
            (self.news)(FileNews::Moved(progress.clone()));
        }
    }

    // MARK: Sending

    fn copy(&mut self, paths: Vec<PathBuf>) {
        // What the other side is told must match what it gets.
        let paths: Vec<PathBuf> = (paths.into_iter())
            .filter(|path| disk::can_be_sent(path))
            .collect();
        if paths.is_empty() && self.copied.is_none() {
            return;
        }
        let id = self.new_id();
        let copied = FilesCopied {
            id,
            count: paths.len() as u32,
            name: paths
                .first()
                .and_then(|path| disk::name(path))
                .unwrap_or_default(),
        };
        self.copied = (!paths.is_empty()).then_some((id, paths));
        self.tell(MessageType::FilesCopied, &copied);
    }

    fn requested(&mut self, id: u32) {
        if self.sending.is_none()
            && let Some((_, paths)) = self.copied.take_if(|copied| copied.0 == id)
        {
            self.start(paths.iter().cloned().map(Outgoing::Path).collect(), id);
            // A second request gets a new id, because an id is never used twice.
            let next = self.new_id();
            let name = disk::name(&paths[0]).unwrap_or_default();
            let count = paths.len() as u32;
            self.copied = Some((next, paths));
            let copied = FilesCopied {
                id: next,
                count,
                name,
            };
            self.tell(MessageType::FilesCopied, &copied);
        } else {
            self.refuse(id, FileProblem::Failed);
        }
    }

    fn send_next(&mut self) {
        while self.sending.is_none()
            && let Some(things) = self.queue.pop_front()
        {
            let id = self.new_id();
            self.start(things, id);
        }
    }

    fn start(&mut self, things: Vec<Outgoing>, id: u32) {
        let count = things.len() as u32;
        let name = match &things[0] {
            Outgoing::Path(path) => disk::name(path).unwrap_or_default(),
            Outgoing::Lent { name, .. } => name.clone(),
        };
        let mut progress = FileProgress::new(id, true, safe(&name), count, 0);
        match disk::list(things) {
            Ok(list) => {
                progress.total = list.files.iter().map(|file| file.size).sum();
                progress.left_out = list.left_out;
                (self.news)(FileNews::Moved(progress.clone()));
                let mut parts = parts(id, list.items, list.left_out);
                if let Some(first) = parts.pop_front() {
                    self.tell(MessageType::FileOffer, &first);
                }
                self.sending = Some(Sending {
                    progress,
                    parts,
                    files: list.files.into(),
                    now: None,
                    sent: 0,
                    pace: Pace::default(),
                    started: Instant::now(),
                    is_answered: false,
                    moved: Instant::now(),
                });
            }
            Err(why) => {
                progress.state = FileState::Stopped { why };
                (self.news)(FileNews::Moved(progress));
                // The viewer may be waiting for this offer.
                self.refuse(id, why);
            }
        }
    }

    fn confirmed(&mut self, ack: FileAck) {
        let Some(mut now) = self.sending.take_if(|now| now.progress.id == ack.id) else {
            return;
        };
        if ack.bytes > now.sent || ack.bytes < now.progress.bytes {
            self.sending = Some(now);
            return self.sender.close();
        }
        now.is_answered = true;
        if let Some(part) = now.parts.pop_front() {
            now.moved = Instant::now();
            self.tell(MessageType::FileOffer, &part);
            self.sending = Some(now);
            return;
        }
        if ack.bytes > now.progress.bytes || now.sent == 0 {
            now.moved = Instant::now();
        }
        now.pace.confirmed(ack.bytes, Instant::now());
        now.progress.bytes = ack.bytes;
        if ack.bytes == now.progress.total {
            now.progress.state = FileState::Done { places: Vec::new() };
            (self.news)(FileNews::Moved(now.progress));
            return self.send_next();
        }
        self.moved(&now.progress);
        let result = self.pump(&mut now);
        self.sending = Some(now);
        if let Err(why) = result {
            self.stop_sending(why, true);
        }
    }

    fn pump(&self, now: &mut Sending) -> Result<(), FileProblem> {
        while now.sent < now.progress.total
            && now.sent - now.progress.bytes < now.pace.window() as u64
        {
            let (file, left) = loop {
                match &mut now.now {
                    Some((file, left)) if *left > 0 => break (file, left),
                    _ => {
                        let next = now.files.pop_front().ok_or(FileProblem::Failed)?;
                        let size = next.size;
                        now.now = Some((next.open()?, size));
                    }
                }
            };
            let most = (*left).min(PIECE as u64) as usize;
            let mut frame = start_frame(MessageType::FileData, 4 + most);
            frame.extend_from_slice(&now.progress.id.to_be_bytes());
            let count = file.read(&mut frame, most)?;
            *left -= count as u64;
            now.sent += count as u64;
            now.moved = Instant::now();
            // Somebody wrote to it meanwhile: better nothing than half old and half new. Known before the last byte leaves.
            if *left == 0 {
                file.check()?;
            }
            if now.sent == now.progress.total {
                for empty in now.files.drain(..) {
                    empty.open()?;
                }
            }
            now.pace.left(now.sent, Instant::now());
            self.sender.send_frame(frame)?;
        }
        Ok(())
    }

    fn stop_sending(&mut self, why: FileProblem, tell: bool) {
        if let Some(mut now) = self.sending.take() {
            if tell {
                self.refuse(now.progress.id, why);
            }
            now.progress.state = FileState::Stopped { why };
            (self.news)(FileNews::Moved(now.progress));
            self.send_next();
        }
    }

    // MARK: Receiving

    /// The viewer's own files are odd, the host's even. The host may only offer what was asked for.
    fn may_offer(&self, id: u32) -> bool {
        let is_host = self.next_id.is_multiple_of(2);
        let asked = self.asked.as_ref().is_some_and(|asked| asked.id == id);
        let may = id % 2 != self.next_id % 2 && self.receiving.is_none() && (is_host || asked);
        if !may {
            self.sender.close();
        }
        may
    }

    fn accept(&mut self, list: Listing) {
        let asked = self.asked.take();
        let mut top = list.items.iter().filter(|item| item.path.len() == 1);
        let name = top.next().map(|item| safe(&item.path[0]));
        let count = 1 + top.count() as u32;
        let name = name.unwrap_or_default();
        let id = list.id;
        // Only what the button said.
        let is_other = asked.is_some_and(|asked| asked.count != count || asked.name != name);
        let mut progress = FileProgress::new(id, false, name, count, list.total);
        progress.left_out = list.left_out;
        let folder = if is_other {
            Err(FileProblem::Changed)
        } else if list.total >= (self.limits.free_space)(&self.inbox) {
            Err(FileProblem::NoSpace)
        } else {
            Folder::new(&self.inbox).map_err(FileProblem::from)
        };
        let folder = match folder {
            Ok(folder) => folder,
            Err(why) => {
                progress.state = FileState::Stopped { why };
                (self.news)(FileNews::Moved(progress));
                return self.refuse(id, why);
            }
        };
        (self.news)(FileNews::Moved(progress.clone()));
        // Making thousands of files takes a while, and the other side waits for an answer.
        if list.total > 0 {
            self.tell(MessageType::FileAck, &FileAck { id, bytes: 0 });
        }
        let made = disk::prepare(folder.path(), &list.items);
        self.receiving = Some(Receiving {
            progress,
            top: Vec::new(),
            files: VecDeque::new(),
            now: None,
            _folder: folder,
        });
        let result = made.map_err(FileProblem::from).and_then(|made| {
            if let Some(now) = &mut self.receiving {
                (now.top, now.files) = made;
            }
            if list.total == 0 {
                self.finish()?;
                self.tell(MessageType::FileAck, &FileAck { id, bytes: 0 });
            }
            Ok(())
        });
        if let Err(why) = result {
            self.stop_receiving(why, true);
        }
    }

    fn store(&mut self, mut data: BytesMut) {
        let id = data.get_u32();
        let Some(now) = self.receiving.as_mut().filter(|now| now.progress.id == id) else {
            return;
        };
        if data.len() as u64 > now.progress.total - now.progress.bytes {
            return self.sender.close();
        }
        let written = now.write(&data);
        let progress = now.progress.clone();
        let result = match written {
            Ok(()) if progress.bytes == progress.total => self.finish(),
            Ok(()) => {
                self.moved(&progress);
                Ok(())
            }
            Err(why) => Err(why),
        };
        let bytes = progress.bytes;
        match result {
            Ok(()) => self.tell(MessageType::FileAck, &FileAck { id, bytes }),
            Err(why) => self.stop_receiving(why, true),
        }
    }

    /// Everything is here: out of the hidden folder, into the inbox. All of it or nothing.
    fn finish(&mut self) -> Result<(), FileProblem> {
        let Some(now) = &mut self.receiving else {
            return Ok(());
        };
        if let Some((file, _)) = now.now.take() {
            file.finish()?;
        }
        let mut places = Vec::new();
        for item in &now.top {
            match place(item, &self.inbox) {
                Ok(to) => places.push(to),
                Err(error) => {
                    for (from, to) in now.top.iter().zip(&places) {
                        let _ = disk::move_new(to, from);
                    }
                    return Err(error.into());
                }
            }
        }
        if let Some(mut now) = self.receiving.take() {
            let places = places
                .iter()
                .map(|path| path.to_string_lossy().into_owned())
                .collect();
            now.progress.state = FileState::Done { places };
            (self.news)(FileNews::Moved(now.progress));
        }
        Ok(())
    }

    fn stop_receiving(&mut self, why: FileProblem, tell: bool) {
        if let Some(now) = self.receiving.take() {
            let mut progress = now.progress.clone();
            // Deletes what is there.
            drop(now);
            if tell {
                self.refuse(progress.id, why);
            }
            progress.state = FileState::Stopped { why };
            (self.news)(FileNews::Moved(progress));
        }
    }
}

impl Receiving {
    fn write(&mut self, mut data: &[u8]) -> Result<(), FileProblem> {
        while !data.is_empty() {
            let (file, left) = match &mut self.now {
                Some((file, left)) if *left > 0 => (file, left),
                _ => {
                    if let Some((file, _)) = self.now.take() {
                        file.finish()?;
                    }
                    let (path, size) = self.files.pop_front().ok_or(FileProblem::Failed)?;
                    let (file, left) = self.now.insert((Writing::create(&path)?, size));
                    (file, left)
                }
            };
            let (part, rest) = data.split_at((*left).min(data.len() as u64) as usize);
            file.write(part)?;
            *left -= part.len() as u64;
            self.progress.bytes += part.len() as u64;
            data = rest;
        }
        Ok(())
    }
}

impl FileProgress {
    fn new(id: u32, is_sending: bool, name: String, count: u32, total: u64) -> Self {
        Self {
            id,
            is_sending,
            name,
            count,
            bytes: 0,
            total,
            left_out: 0,
            state: FileState::Moving,
        }
    }
}

/// A long list in one message would hold up the keyboard.
fn parts(id: u32, items: Vec<FileItem>, left_out: u32) -> VecDeque<FileOffer> {
    let empty = || FileOffer {
        id,
        items: Vec::new(),
        more: None,
        left_out: None,
    };
    let (mut parts, mut last, mut size) = (VecDeque::new(), empty(), 0);
    for item in items {
        size += serde_json::to_vec(&item).map_or(0, |json| json.len() + 1);
        if size > PART && !last.items.is_empty() {
            last.more = Some(true);
            parts.push_back(std::mem::replace(&mut last, empty()));
            size = 0;
        }
        last.items.push(item);
    }
    last.left_out = (left_out > 0).then_some(left_out);
    parts.push_back(last);
    parts
}
