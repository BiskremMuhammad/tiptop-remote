use std::{
    fs,
    sync::atomic::AtomicBool,
    time::{SystemTime, UNIX_EPOCH},
};

use tokio::{io::duplex, task::JoinHandle, time::sleep};

use super::*;
use crate::channel::Channel;

/// One end of a session: its files, and what it was told about them.
struct End {
    files: Arc<FileTransfers>,
    sender: Sender,
    inbox: Temporary,
    news: Arc<Mutex<Vec<FileNews>>>,
    reader: Option<JoinHandle<()>>,
}

const PLENTY: Limits = Limits {
    answer: Duration::from_secs(10),
    stall: Duration::from_secs(60),
    free_space: |_| u64::MAX,
};

/// So long nothing may happen in a test.
const QUIET: Duration = Duration::from_secs(60);

impl End {
    fn new(channel: Channel, is_host: bool, limits: Limits) -> Self {
        let Channel {
            sender,
            mut receiver,
            ..
        } = channel;
        let (inbox, news) = (temporary(), Arc::<Mutex<Vec<FileNews>>>::default());
        let log = news.clone();
        let files = FileTransfers::start_with(
            sender.clone(),
            is_host,
            inbox.to_path_buf(),
            limits,
            move |new| {
                log.lock().unwrap().push(new);
            },
        );
        let files = Arc::new(files.unwrap());
        let (listening, closing) = (files.clone(), sender.clone());
        let reader = tokio::spawn(async move {
            while let Ok((kind, payload)) = receiver.receive().await {
                if listening.receive(kind, payload).is_err() {
                    closing.close();
                }
            }
            listening.close();
        });
        Self {
            files,
            sender,
            inbox,
            news,
            reader: Some(reader),
        }
    }

    fn last(&self) -> Option<FileProgress> {
        let news = self.news.lock().unwrap();
        news.iter().rev().find_map(|new| match new {
            FileNews::Moved(progress) => Some(progress.clone()),
            FileNews::Copied { .. } => None,
        })
    }

    fn copied(&self) -> Option<u32> {
        let news = self.news.lock().unwrap();
        news.iter().rev().find_map(|new| match new {
            FileNews::Copied { count, .. } => Some(*count),
            FileNews::Moved(_) => None,
        })
    }

    /// Presses the button for what was last copied.
    fn fetch(&self) {
        let id = self
            .news
            .lock()
            .unwrap()
            .iter()
            .rev()
            .find_map(|new| match new {
                FileNews::Copied { id, .. } => Some(*id),
                FileNews::Moved(_) => None,
            });
        self.files.fetch(id.unwrap());
    }

    fn all(&self) -> Vec<String> {
        names(&self.inbox)
    }

    fn saved(&self) -> Vec<String> {
        let all = self.all().into_iter();
        all.filter(|name| !name.starts_with(".tiptop-")).collect()
    }

    async fn finished(&self) -> FileProgress {
        until("the files are done or stopped", self, || {
            self.last()
                .is_some_and(|last| last.state != FileState::Moving)
        })
        .await;
        self.last().unwrap()
    }

    async fn stopped(&self) -> FileProblem {
        match self.finished().await.state {
            FileState::Stopped { why } => why,
            state => panic!("{state:?}"),
        }
    }
}

fn names(folder: &Path) -> Vec<String> {
    let mut names: Vec<String> = (fs::read_dir(folder).unwrap())
        .map(|entry| disk::name(&entry.unwrap().path()).unwrap())
        .collect();
    names.sort();
    names
}

/// Deleted when the test is over.
struct Temporary(PathBuf);

impl std::ops::Deref for Temporary {
    type Target = Path;
    fn deref(&self) -> &Path {
        &self.0
    }
}

impl Drop for Temporary {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn temporary() -> Temporary {
    static COUNT: AtomicUsize = AtomicUsize::new(0);
    let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap();
    let number = COUNT.fetch_add(1, Ordering::SeqCst);
    let name = format!(
        "tiptop-engine-{}-{}-{number}",
        std::process::id(),
        now.as_nanos()
    );
    let folder = std::env::temp_dir().join(name);
    fs::create_dir(&folder).unwrap();
    Temporary(folder)
}

/// A slow machine may take its time: it only gives up when `end` has heard nothing new for a minute.
async fn until(what: &str, end: &End, check: impl Fn() -> bool) {
    let heard = || end.news.lock().unwrap().len();
    let (mut last, mut moved) = (heard(), Instant::now());
    while !check() {
        let now = heard();
        if now != last {
            (last, moved) = (now, Instant::now());
        }
        let is_quiet = moved.elapsed() > QUIET;
        assert!(!is_quiet, "never happened: {what}. {:?}", end.last());
        sleep(Duration::from_millis(5)).await;
    }
}

fn noise(count: usize) -> Vec<u8> {
    let mut bytes = vec![0; count];
    getrandom::fill(&mut bytes).unwrap();
    bytes
}

async fn channels(size: usize) -> (Channel, Channel) {
    let (near, far) = duplex(size);
    let (mut viewer, mut host) =
        tokio::try_join!(Channel::connect(near), Channel::accept(far)).unwrap();
    viewer.allow_large_frames();
    host.allow_large_frames();
    (viewer, host)
}

async fn pair() -> (End, End) {
    let (viewer, host) = channels(1 << 16).await;
    (
        End::new(viewer, false, PLENTY),
        End::new(host, true, PLENTY),
    )
}

fn path(path: impl Into<PathBuf>) -> Vec<Outgoing> {
    vec![Outgoing::Path(path.into())]
}

#[tokio::test(flavor = "multi_thread")]
async fn a_folder_arrives_whole_and_nothing_is_overwritten() {
    let (viewer, host) = pair().await;
    let from = temporary();
    let (trip, big) = (from.join("Été 🏝️"), noise(3_000_001));
    fs::create_dir_all(trip.join("nothing here")).unwrap();
    fs::write(trip.join("video.mov"), &big).unwrap();
    fs::write(trip.join("empty.txt"), "").unwrap();
    #[cfg(unix)]
    std::os::unix::fs::symlink("/etc/passwd", trip.join("link")).unwrap();
    let note = from.join("note.txt");
    fs::write(&note, "hi").unwrap();

    let things = [&trip, &note].map(|path| Outgoing::Path(path.clone()));
    viewer.files.send(things.into());
    let (sent, got) = (viewer.finished().await, host.finished().await);
    assert_eq!(sent.state, FileState::Done { places: vec![] });
    assert!(sent.is_sending && sent.count == 2 && sent.bytes == 3_000_003);
    assert!(!got.is_sending && got.name == "Été 🏝️" && got.count == 2 && got.total == 3_000_003);
    let there = host.inbox.join("Été 🏝️");
    assert_eq!(fs::read(there.join("video.mov")).unwrap(), big);
    assert_eq!(names(&there), ["empty.txt", "nothing here", "video.mov"]);
    #[cfg(unix)]
    assert!(got.left_out == 1 && sent.left_out == 1);
    // Nothing hidden stays behind.
    until("the hidden folder is gone", &host, || host.all().len() == 2).await;

    fs::write(&note, "newer").unwrap();
    viewer.files.send(path(&note));
    // The name is there a moment before the file is.
    until("the second note is there", &host, || {
        fs::read(host.inbox.join("note 2.txt")).is_ok_and(|bytes| bytes == b"newer")
    })
    .await;
    assert_eq!(fs::read(host.inbox.join("note.txt")).unwrap(), b"hi");
}

#[tokio::test(flavor = "multi_thread")]
async fn what_was_copied_on_the_host_can_be_fetched_again_and_again() {
    let (viewer, host) = pair().await;
    let from = temporary();
    let file = from.join("a.bin");
    fs::write(&file, noise(200_000)).unwrap();
    host.files.copied(vec![file]);
    until("the viewer hears of one file", &viewer, || {
        viewer.copied() == Some(1)
    })
    .await;
    assert!(viewer.saved().is_empty(), "only when asked");
    viewer.fetch();
    let place = viewer.inbox.join("a.bin").to_string_lossy().into_owned();
    let done = FileState::Done {
        places: vec![place],
    };
    assert_eq!(viewer.finished().await.state, done);
    sleep(Duration::from_millis(50)).await;
    viewer.fetch();
    until("the second copy is there", &viewer, || {
        viewer.saved() == ["a 2.bin", "a.bin"]
    })
    .await;
    host.files.copied(vec![]);
    until("the viewer hears that there is none", &viewer, || {
        viewer.copied() == Some(0)
    })
    .await;
    viewer.fetch();
    sleep(Duration::from_millis(100)).await;
    assert_eq!(viewer.saved().len(), 2);
}

/// What Android gives us instead of paths.
struct Memory {
    bytes: Vec<u8>,
    at: AtomicUsize,
    is_closed: AtomicBool,
}

impl Memory {
    fn new(bytes: Vec<u8>) -> Arc<Self> {
        Arc::new(Self {
            bytes,
            at: AtomicUsize::new(0),
            is_closed: AtomicBool::new(false),
        })
    }
}

impl FileContent for Memory {
    fn read(&self, most: u32) -> Result<Vec<u8>, PlatformError> {
        // Not always as much as was asked for.
        let at = self.at.load(Ordering::SeqCst);
        let end = self.bytes.len().min(at + (most as usize).min(10_000));
        self.at.store(end, Ordering::SeqCst);
        Ok(self.bytes[at..end].into())
    }
    fn finished(&self) -> Result<(), PlatformError> {
        self.is_closed.store(true, Ordering::SeqCst);
        Ok(())
    }
}

fn lent(name: &str, size: u64, content: &Arc<Memory>) -> Outgoing {
    Outgoing::Lent {
        name: name.into(),
        size,
        content: Lent::new(content.clone()),
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn picked_files_arrive_and_are_closed() {
    let (viewer, host) = pair().await;
    let (photo, empty) = (Memory::new(noise(300_000)), Memory::new(vec![]));
    viewer.files.send(vec![
        lent("photo.jpg", 300_000, &photo),
        lent("primary:DCIM/photo.jpg", 0, &empty),
    ]);
    assert_eq!(host.finished().await.count, 2);
    assert_eq!(host.saved(), ["photo 2.jpg", "photo.jpg"]);
    assert_eq!(fs::read(host.inbox.join("photo.jpg")).unwrap(), photo.bytes);
    until("both files are closed", &viewer, || {
        [&photo, &empty].map(|file| file.is_closed.load(Ordering::SeqCst)) == [true; 2]
    })
    .await;

    // Shorter or longer than promised.
    for size in [299_999, 300_001] {
        let photo = Memory::new(photo.bytes.clone());
        viewer.news.lock().unwrap().clear();
        viewer.files.send(vec![lent("other.jpg", size, &photo)]);
        assert_eq!(viewer.stopped().await, FileProblem::Changed);
        until("the file is closed and nothing of it stays", &host, || {
            photo.is_closed.load(Ordering::SeqCst) && host.all().len() == 2
        })
        .await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn stopping_deletes_what_was_half_there() {
    for stops_here in [true, false] {
        let (viewer, host) = channels(1000).await;
        let limits = Limits {
            answer: Duration::from_secs(60),
            ..PLENTY
        };
        let (viewer, host) = (
            End::new(viewer, false, limits),
            End::new(host, true, limits),
        );
        let from = temporary();
        let file = from.join("big.bin");
        fs::write(&file, noise(60_000_000)).unwrap();
        viewer.files.send(path(file));
        until("the first bytes arrive", &host, || {
            host.last().is_some_and(|last| last.bytes > 200_000)
        })
        .await;
        if stops_here { &viewer } else { &host }.files.cancel(1);
        assert_eq!(viewer.stopped().await, FileProblem::Cancelled);
        assert_eq!(host.stopped().await, FileProblem::Cancelled);
        until("nothing of it stays", &host, || host.all().is_empty()).await;
        // And the next one works.
        viewer
            .files
            .send(vec![lent("b", 2, &Memory::new(vec![1, 2]))]);
        until("the next file arrives", &host, || host.saved() == ["b"]).await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_lost_connection_leaves_nothing_behind() {
    let (viewer, host) = channels(1000).await;
    let (viewer, mut host) = (
        End::new(viewer, false, PLENTY),
        End::new(host, true, PLENTY),
    );
    viewer
        .files
        .send(vec![lent("a", 60_000_000, &Memory::new(noise(60_000_000)))]);
    until("the first bytes arrive", &host, || {
        host.last().is_some_and(|last| last.bytes > 0)
    })
    .await;
    viewer.sender.close();
    assert_eq!(viewer.stopped().await, FileProblem::Disconnected);
    assert_eq!(host.stopped().await, FileProblem::Disconnected);
    host.reader.take().unwrap().await.unwrap();
    assert!(host.all().is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_full_disk_and_an_older_app_are_said_plainly() {
    let (viewer, host) = channels(1 << 16).await;
    let full = Limits {
        free_space: |_| 1000,
        ..PLENTY
    };
    let (viewer, host) = (End::new(viewer, false, PLENTY), End::new(host, true, full));
    viewer
        .files
        .send(vec![lent("a", 1000, &Memory::new(noise(1000)))]);
    assert_eq!(viewer.stopped().await, FileProblem::NoSpace);
    assert_eq!(host.stopped().await, FileProblem::NoSpace);
    assert!(host.all().is_empty());

    // Someone who never answers, and someone who stops answering.
    for answers in [false, true] {
        let (viewer, mut host) = channels(1 << 16).await;
        let quick = Limits {
            answer: Duration::from_millis(200),
            stall: Duration::from_millis(400),
            ..PLENTY
        };
        let viewer = End::new(viewer, false, quick);
        viewer
            .files
            .send(vec![lent("a", 9_000_000, &Memory::new(noise(9_000_000)))]);
        assert_eq!(
            host.receiver.receive().await.unwrap().0,
            MessageType::FileOffer
        );
        if answers {
            let ack = FileAck { id: 1, bytes: 0 };
            host.sender.send_json(MessageType::FileAck, &ack).unwrap();
        }
        let why = viewer.stopped().await;
        assert_eq!(
            why,
            if answers {
                FileProblem::Stalled
            } else {
                FileProblem::NeedsUpdate
            }
        );
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_file_that_changes_is_not_sent() {
    let (viewer, host) = channels(1000).await;
    let (viewer, host) = (
        End::new(viewer, false, PLENTY),
        End::new(host, true, PLENTY),
    );
    let from = temporary();
    let file = from.join("a.bin");
    fs::write(&file, noise(20_000_000)).unwrap();
    // Made before, or a fast machine is done before the file changes.
    let other = noise(20_000_000);
    viewer.files.send(path(&file));
    until("the first bytes arrive", &host, || {
        host.last().is_some_and(|last| last.bytes > 0)
    })
    .await;
    fs::write(&file, other).unwrap();
    assert_eq!(viewer.stopped().await, FileProblem::Changed);
    assert_eq!(host.stopped().await, FileProblem::Changed);
    until("nothing of it stays", &host, || host.all().is_empty()).await;

    viewer.news.lock().unwrap().clear();
    viewer.files.send(path(file.with_file_name("gone")));
    assert_eq!(viewer.stopped().await, FileProblem::Failed);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_long_list_comes_in_parts() {
    let (viewer, host) = pair().await;
    let from = temporary();
    let folder = from.join("many");
    fs::create_dir(&folder).unwrap();
    for number in 0..3000 {
        fs::write(
            folder.join(format!("a file with a long name {number}")),
            "x",
        )
        .unwrap();
    }
    viewer.files.send(path(&folder));
    let got = host.finished().await;
    assert!(matches!(got.state, FileState::Done { .. }) && got.total == 3000);
    assert_eq!(names(&host.inbox.join("many")).len(), 3000);
}

#[tokio::test(flavor = "multi_thread")]
async fn if_one_cannot_be_placed_none_are() {
    let (viewer, host) = pair().await;
    for number in 1..=1000 {
        let name = match number {
            1 => "b".into(),
            _ => numbered_b(number),
        };
        fs::write(host.inbox.join(name), "").unwrap();
    }
    let files = ["a", "b"].map(|name| lent(name, 1, &Memory::new(vec![1])));
    viewer.files.send(files.into());
    assert_eq!(viewer.stopped().await, FileProblem::Failed);
    until("only the older files stay", &host, || {
        host.all().len() == 1000
    })
    .await;
}

fn numbered_b(number: u32) -> String {
    disk::numbered("b", number)
}

#[test]
fn leftovers_go_and_nothing_else() {
    let inbox = temporary();
    let own = format!(".tiptop-{}", "0f".repeat(16));
    for folder in [&own, ".tiptop-notes", ".tiptop-", "Trip"] {
        fs::create_dir(inbox.join(folder)).unwrap();
        fs::write(inbox.join(folder).join("file"), "x").unwrap();
    }
    let file = format!(".tiptop-{}", "a0".repeat(16));
    fs::write(inbox.join(&file), "x").unwrap();
    remove_leftovers(&inbox);
    assert_eq!(names(&inbox), [".tiptop-", &file, ".tiptop-notes", "Trip"]);
}

/// Everything here ends the connection, and nothing is written.
#[tokio::test(flavor = "multi_thread")]
async fn bad_messages_close_the_connection() {
    let item = |path: &[&str], size| FileItem {
        path: path.iter().map(|name| name.to_string()).collect(),
        size,
    };
    let offer = |id, items: Vec<FileItem>| {
        let offer = FileOffer {
            id,
            items,
            more: None,
            left_out: None,
        };
        (MessageType::FileOffer, serde_json::to_vec(&offer).unwrap())
    };
    let long = "x".repeat(256);
    let mut bad = vec![
        offer(1, vec![]),
        // The host's own numbers.
        offer(2, vec![item(&["a"], Some(1))]),
        offer(1, vec![item(&[], Some(1))]),
        offer(1, vec![item(&["folder", "a"], Some(1))]),
        offer(1, vec![item(&["a"], Some(1)), item(&["a", "b"], Some(1))]),
        offer(1, vec![item(&["a"], Some(1)), item(&["a"], Some(1))]),
        offer(1, vec![item(&["a"], Some(u64::MAX)), item(&["b"], Some(1))]),
        (MessageType::FileOffer, vec![b' '; LARGEST_PART + 1]),
        (MessageType::FileAck, vec![b' '; LARGEST_NOTE + 1]),
        (MessageType::FileData, vec![0; 4 + PIECE + 1]),
        (MessageType::FileData, vec![0; 4]),
        (MessageType::FileStop, b"{}".to_vec()),
    ];
    for name in ["", ".", "..", "a/b", "a\0b", &long] {
        bad.push(offer(1, vec![item(&[name], Some(1))]));
    }
    for (kind, payload) in bad {
        let (mut viewer, host) = channels(1 << 20).await;
        let host = End::new(host, true, PLENTY);
        viewer.sender.send(kind, &payload).unwrap();
        while viewer.receiver.receive().await.is_ok() {}
        assert!(host.all().is_empty(), "{kind:?} {}", payload.len());
    }

    // More than was offered, a confirmation of what was never sent, and what the viewer never asked for.
    let (mut viewer, host) = channels(1 << 20).await;
    let host = End::new(host, true, PLENTY);
    let (kind, payload) = offer(1, vec![item(&["a"], Some(1))]);
    viewer.sender.send(kind, &payload).unwrap();
    assert_eq!(
        viewer.receiver.receive().await.unwrap().0,
        MessageType::FileAck
    );
    let data = [0, 0, 0, 1, 5, 5];
    viewer.sender.send(MessageType::FileData, &data).unwrap();
    while viewer.receiver.receive().await.is_ok() {}
    until("nothing of it stays", &host, || host.all().is_empty()).await;

    let (viewer, mut host) = channels(1 << 20).await;
    let viewer = End::new(viewer, false, PLENTY);
    viewer.files.send(vec![lent("a", 1, &Memory::new(vec![1]))]);
    assert!(host.receiver.receive().await.is_ok());
    let ack = FileAck { id: 1, bytes: 1 };
    host.sender.send_json(MessageType::FileAck, &ack).unwrap();
    while host.receiver.receive().await.is_ok() {}

    let (viewer, mut host) = channels(1 << 20).await;
    let viewer = End::new(viewer, false, PLENTY);
    let (kind, payload) = offer(2, vec![item(&["a"], Some(1))]);
    host.sender.send(kind, &payload).unwrap();
    while host.receiver.receive().await.is_ok() {}
    assert!(viewer.all().is_empty());
}

/// The button said something else.
#[tokio::test(flavor = "multi_thread")]
async fn only_what_the_person_agreed_to_is_saved() {
    let (viewer, mut host) = channels(1 << 20).await;
    let viewer = End::new(viewer, false, PLENTY);
    let copied = FilesCopied {
        id: 2,
        count: 1,
        name: "photo.jpg".into(),
    };
    (host.sender.send_json(MessageType::FilesCopied, &copied)).unwrap();
    until("the viewer hears of one file", &viewer, || {
        viewer.copied() == Some(1)
    })
    .await;
    viewer.fetch();
    assert_eq!(
        host.receiver.receive().await.unwrap().0,
        MessageType::FileRequest
    );
    let offer = FileOffer {
        id: 2,
        items: vec![FileItem {
            path: vec!["program.exe".into()],
            size: Some(1),
        }],
        more: None,
        left_out: None,
    };
    host.sender
        .send_json(MessageType::FileOffer, &offer)
        .unwrap();
    assert_eq!(viewer.stopped().await, FileProblem::Changed);
    assert!(viewer.all().is_empty());
}

/// The host announces something else just before the button is pressed.
#[tokio::test(flavor = "multi_thread")]
async fn what_was_not_shown_is_not_fetched() {
    let (viewer, mut host) = channels(1 << 20).await;
    let viewer = End::new(viewer, false, PLENTY);
    for (id, name) in [(2, "photo.jpg"), (4, "program.exe")] {
        let name = name.into();
        let copied = FilesCopied { id, count: 1, name };
        (host.sender.send_json(MessageType::FilesCopied, &copied)).unwrap();
    }
    until("the viewer hears of both", &viewer, || {
        viewer.news.lock().unwrap().len() == 2
    })
    .await;
    viewer.files.fetch(2);
    let asked = tokio::time::timeout(Duration::from_millis(200), host.receiver.receive()).await;
    assert!(asked.is_err(), "nobody agreed to that one");
    viewer.files.fetch(4);
    let (kind, payload) = host.receiver.receive().await.unwrap();
    assert_eq!(kind, MessageType::FileRequest);
    assert_eq!(decode::<FileRequest>(&payload).unwrap().id, 4);
}

/// The app deletes its copy when it hears that. Also when nothing was sent at all.
#[tokio::test(flavor = "multi_thread")]
async fn picked_files_are_always_given_back() {
    let (viewer, host) = channels(1 << 20).await;
    let viewer = End::new(viewer, false, PLENTY);
    let picked: Vec<_> = (0..4).map(|_| Memory::new(noise(1000))).collect();
    let is_back = |number: usize| picked[number].is_closed.load(Ordering::SeqCst);
    // The other side doesn't answer, so the second one waits.
    viewer.files.send(vec![lent("one", 1000, &picked[0])]);
    viewer.files.send(vec![lent("two", 1000, &picked[1])]);
    sleep(Duration::from_millis(50)).await;
    assert!(!is_back(0) && !is_back(1));
    viewer.files.close();
    until("both files are given back", &viewer, || {
        is_back(0) && is_back(1)
    })
    .await;
    viewer.files.send(vec![lent("three", 1000, &picked[2])]);
    until("the late file is given back", &viewer, || is_back(2)).await;
    drop(host);

    // An offer that can't be made.
    let gone = Outgoing::Path(temporary().join("gone"));
    let viewer = End::new(channels(1 << 20).await.0, false, PLENTY);
    (viewer.files).send(vec![gone, lent("four", 1000, &picked[3])]);
    until(
        "the file of the failed offer is given back",
        &viewer,
        || is_back(3),
    )
    .await;
}

/// Each path is short enough and there are few of them, but together they would fill the memory of a phone.
#[test]
fn an_offer_with_endless_names_is_refused() {
    let name = "n".repeat(255);
    let mut list = Listing::new(1);
    let mut add = |path: Vec<String>| {
        let items = vec![FileItem { path, size: None }];
        list.add(FileOffer {
            id: 1,
            items,
            more: Some(true),
            left_out: None,
        })
    };
    let deep = vec![name; 31];
    for depth in 1..=31 {
        add(deep[..depth].to_vec()).unwrap();
    }
    let many = (0..MOST_ITEMS - 31)
        .take_while(|number| add([&deep[..], &[number.to_string()]].concat()).is_ok())
        .count();
    assert!((900..1100).contains(&many), "{many}");
}

/// A piece may be a small part of a buffer that a large message left behind.
#[test]
fn a_small_piece_does_not_keep_a_large_buffer() {
    let (jobs, posts) = mpsc::channel();
    let files = FileTransfers {
        jobs,
        waiting: Arc::default(),
        listing: Mutex::default(),
    };
    let mut large = BytesMut::zeroed(16 << 20);
    let place = large.as_ptr() as usize;
    let piece = large.split_to(5);
    files.receive(MessageType::FileData, piece).unwrap();
    let Job::Data(kept) = posts.recv().unwrap().job else {
        panic!()
    };
    assert!(kept.as_ptr() as usize != place && kept.capacity() < 1000);
}
