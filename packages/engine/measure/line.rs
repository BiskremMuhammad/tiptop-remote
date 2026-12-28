//! A made-up page scrolls and stops: how many pictures the app's own encoder and sender get through a line of a known speed, how late,
//! and how soon small text is sharp again. For `line_speed.rs`, never in a release. Nothing of the screen is in it: the page is made
//! here, in memory, and its video is kept beside the program, to be compared with the page elsewhere.

use std::{
    collections::VecDeque,
    fs::File,
    io::Write,
    path::{Path, PathBuf},
    process::Command,
    sync::{Arc, Mutex, MutexGuard, OnceLock, PoisonError, mpsc::channel},
    thread,
    time::{Duration, Instant},
};

use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, duplex, split};
use windows::{
    Win32::{
        Foundation::COLORREF,
        Graphics::{Direct3D11::*, Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM, Gdi::*},
        Media::MediaFoundation::{MFT_CATEGORY_VIDEO_ENCODER, MFT_ENUM_FLAG_HARDWARE},
        UI::WindowsAndMessaging::{
            IDOK, MB_ICONINFORMATION, MB_OK, MB_OKCANCEL, MB_SETFOREGROUND, MB_TOPMOST,
            MESSAGEBOX_STYLE, MessageBoxW,
        },
    },
    core::{HSTRING, PCWSTR, Result, w},
};

use super::{
    decode::{find, format as kind_of},
    encode::{ScreenEncoder, Screenshot},
    gpu::Gpu,
};
use crate::{
    Again, Channel, EncodedPicture, Encoder, Error, H264, HEVC, Sender, VideoSender,
    bindings::runtime,
    channel::decode,
    message::{MessageType, VideoAck, VideoConfig},
    video::Picture,
};

const SIZE: (u32, u32) = (2560, 1440);
/// How far the page scrolls before it turns round.
const FAR: i32 = 1200;
const PICTURE: Duration = Duration::from_micros(16_667);
/// Before each movement, and after it.
const REST: Duration = Duration::from_secs(3);
const STILL: Duration = Duration::from_secs(3);
const FOR_CARD: Duration = Duration::from_secs(10);
/// Nothing new begins after the first, and the program ends after the second, in seconds. Two of each round, one after the other, stay
/// below ten minutes.
const LIMITS: [(u64, u64); 2] = [(130, 141), (142, 156)];
const ROUNDS: [&str; 2] = ["0", "1"];

/// A name, bits a second, and whether it goes through the relay.
type Line = (&'static str, u64, bool);
/// The slow one carries just what pictures may take through the relay; the other is like a good network at home.
const LINES: [Line; 2] = [("slow", 16_000_000, true), ("fast", 300_000_000, false)];
/// Narrower than the relay's limit, to see whether the app fits itself to it. Only with normal scrolling, and on a card only once.
const NARROW: Line = ("narrow", 8_000_000, true);
/// The fast line, and a viewer that shows one picture after the other and needs so long for each. Only without a card.
const SLOW_VIEWER: Line = ("slowviewer", 300_000_000, false);
const SHOWING: Duration = Duration::from_millis(30);
/// Narrow for the first ten seconds of a long scroll, and then as wide as the slow one: does the app come back up? Only without a card.
const WIDENS: Line = ("widens", 5_000_000, true);
const WIDENS_AFTER: Duration = REST.saturating_add(Duration::from_secs(10));
const LONG: (&str, i32, i32, u32) = ("long", 24, 1500, 1);
/// Narrower than the app's smallest step. In rounds of their own, with a page that has little on it: a full one can't be made small
/// enough. Only without a card.
const WEAK: [Line; 2] = [("weak3", 3_000_000, true), ("weak2", 2_000_000, true)];
const WEAK_ROUNDS: [&str; 2] = ["4", "5"];
const STEADY: (&str, i32, i32, u32) = ("steady", 24, 1200, 1);
/// A name, rows with each picture, pictures, and how often, two seconds apart.
const MOVES: [(&str, i32, i32, u32); 4] = [
    ("veryfast", 60, 120, 1),
    ("normal", 24, 300, 1),
    ("jump", 480, 1, 1),
    ("letters", 0, 0, 0),
];
/// Letters are typed, and nothing else moves. First with long pauses, when the line is free again each time, and
/// then as fast as people type, when one can come while the last one is still being made finer.
const SLOWLY: u32 = 3;
const LETTERS: u32 = SLOWLY + 20;
const LONG_PAUSE: u64 = 600;
const PAUSES: [u64; 3] = [150, 250, 200];
/// Where they are, and the size of one. They are taken from so many rows further down the page.
const LETTER: (u32, u32, u32, u32) = (400, 402, 12, 16);
const FROM_BELOW: u32 = 400;

/// The folders beside the program that was double-clicked.
const VERSIONS: [&str; 2] = ["main", "new"];

static BOOK: OnceLock<(Instant, Mutex<File>)> = OnceLock::new();

fn lock<T>(it: &Mutex<T>) -> MutexGuard<'_, T> {
    it.lock().unwrap_or_else(PoisonError::into_inner)
}

/// In the file at once, so that one that hangs shows where.
fn note(text: &str) {
    if let Some((start, file)) = BOOK.get() {
        let line = format!("{:8.3} {text}\n", start.elapsed().as_secs_f64());
        let _ = lock(file).write_all(line.as_bytes());
    }
}

fn ms(time: Duration) -> f64 {
    time.as_secs_f64() * 1000.0
}

// MARK: The line

/// Assumed for a normal way through the relay, in each direction. Not measured.
const WAY: Duration = Duration::from_millis(20);

/// One direction. With `bits` it passes on so many a second, the second number after `WIDENS_AFTER`, and keeps little itself, so that what waits does so in the app, as with a
/// real network. Everything arrives `way` later. It has threads of its own, because they wake up within a millisecond; the timers that
/// the app uses may be 16 ms late, and stay as they are.
fn pass(
    mut from: impl AsyncRead + Unpin + Send + 'static,
    mut to: impl AsyncWrite + Unpin + Send + 'static,
    bits: Option<[u64; 2]>,
    way: Duration,
) -> std::result::Result<(), Error> {
    /// A thread that woke up late may make up for that much.
    const LATE: Duration = Duration::from_millis(3);
    let runtime = runtime()?;
    let (sender, on_the_way) = channel::<(Instant, Vec<u8>)>();
    thread::spawn(move || {
        let mut piece = vec![0; 16 * 1024];
        let start = Instant::now();
        let (mut free, mut was_later) = (LATE, false);
        while let Ok(count @ 1..) = runtime.block_on(from.read(&mut piece)) {
            if let Some(bits) = bits {
                let is_later = start.elapsed() >= WIDENS_AFTER;
                if is_later && !was_later && bits[0] != bits[1] {
                    note(&format!("WIDENS: from {} to {}", bits[0], bits[1]));
                }
                was_later = is_later;
                let bits = bits[usize::from(is_later)];
                let time = Duration::from_nanos(count as u64 * 8 * 1_000_000_000 / bits);
                // `free` runs `LATE` ahead, so that nothing gets below zero.
                free = free.max(start.elapsed()) + time;
                thread::sleep(free.saturating_sub(LATE).saturating_sub(start.elapsed()));
            }
            let arrives = Instant::now() + way;
            if sender.send((arrives, piece[..count].to_vec())).is_err() {
                break;
            }
        }
    });
    thread::spawn(move || {
        for (arrives, piece) in on_the_way {
            thread::sleep(arrives.saturating_duration_since(Instant::now()));
            if runtime.block_on(to.write_all(&piece)).is_err() {
                break;
            }
        }
        let _ = runtime.block_on(to.shutdown());
    });
    Ok(())
}

/// The viewer's end and the computer's. Also the handshake goes through the line.
fn connect((name, bits, relayed): Line) -> std::result::Result<(Channel, Channel), Error> {
    const SMALL: usize = 64 * 1024;
    let runtime = runtime()?;
    let (near, one) = duplex(SMALL);
    let (other, far) = duplex(SMALL);
    let ((one_in, one_out), (other_in, other_out)) = (split(one), split(other));
    let way = if relayed { WAY } else { Duration::ZERO };
    let later = if name == WIDENS.0 { LINES[0].1 } else { bits };
    pass(other_in, one_out, Some([bits, later]), way)?;
    pass(one_in, other_out, None, way)?;
    let start = Instant::now();
    let (viewer, pc) =
        runtime.block_on(async { tokio::join!(Channel::connect(near), Channel::accept(far)) });
    let (mut viewer, mut pc) = (viewer?, pc?);
    note(&format!("handshake: {:.0} ms", ms(start.elapsed())));
    viewer.allow_large_frames();
    pc.allow_large_frames();
    Ok((viewer, pc))
}

/// What the line really carries, with the app's encryption at both ends.
fn try_line(line: Line) -> std::result::Result<(), Error> {
    let (name, bits, relayed) = line;
    let (mut viewer, pc) = connect(line)?;
    let quarter = vec![7; (bits / 8 / 4) as usize];
    for _ in 0..5 {
        pc.sender.send(MessageType::VideoFrame, &quarter)?;
    }
    let time = runtime()?.block_on(async {
        viewer.receiver.receive().await?;
        let start = Instant::now();
        for _ in 0..4 {
            viewer.receiver.receive().await?;
        }
        Ok::<_, Error>(start.elapsed())
    })?;
    let real = 4.0 * quarter.len() as f64 * 8.0 / time.as_secs_f64() / 1e6;
    note(&format!(
        "LINE: {name} should carry {} Mbit/s and carries {real:.1}, {} ms each way",
        bits / 1_000_000,
        if relayed { WAY.as_millis() } else { 0 }
    ));
    pc.sender.close();
    Ok(())
}

// MARK: The pictures

struct Shown {
    screen: Screenshot,
    number: u32,
    row: i32,
    at: Instant,
}

/// What became of one.
#[derive(Clone)]
struct Made {
    number: u32,
    row: i32,
    shown: Instant,
    done: Instant,
    took: Duration,
    bytes: usize,
}

/// The app's encoder, and a look at what goes in and comes out.
struct Watched {
    own: ScreenEncoder,
    made: Arc<Mutex<VecDeque<Made>>>,
    /// The last limit, in bits a second.
    #[cfg(has_limits)]
    aimed: u32,
}

impl Encoder for Watched {
    type Picture = Shown;

    fn use_codec(&mut self, codec: &str) -> bool {
        self.own.use_codec(codec)
    }

    fn when_better(&mut self, again: Again) {
        self.own.when_better(again);
    }

    #[cfg(has_limits)]
    fn aim(&mut self, bits_per_second: u32) {
        if self.aimed != bits_per_second {
            self.aimed = bits_per_second;
            note(&format!("AIM: {bits_per_second}"));
        }
        self.own.aim(bits_per_second);
    }

    #[cfg(has_limits)]
    fn adapts(&self) -> bool {
        self.own.adapts()
    }

    fn encode(&mut self, picture: &Shown, keyframe: bool) -> Option<EncodedPicture> {
        let start = Instant::now();
        let made = self.own.encode(&picture.screen, keyframe);
        match &made {
            Some(made) => lock(&self.made).push_back(Made {
                number: picture.number,
                row: picture.row,
                shown: picture.at,
                done: Instant::now(),
                took: start.elapsed(),
                bytes: made.data.len(),
            }),
            None => note(&format!("number {} was dropped", picture.number)),
        }
        made
    }
}

struct Came {
    at: Instant,
    file: String,
    count: usize,
    made: Made,
}

/// What the viewer got.
struct Seen {
    path: PathBuf,
    /// For the encoder that makes the pictures now: when the card takes over, another one begins.
    file: Option<File>,
    begun: u32,
    name: String,
    config: Option<VideoConfig>,
    count: usize,
    came: Vec<Came>,
}

impl Seen {
    fn take(&mut self, picture: &Picture, made: Option<Made>) {
        let mut data = Vec::new();
        if let Some(config) = self.config.take() {
            let end = if config.codec == H264 { "h264" } else { "h265" };
            self.name = format!("{}.{}.{end}", self.path.display(), self.begun);
            (self.file, self.count) = (File::create(&self.name).ok(), 0);
            self.begun += 1;
            data = config.annex_b();
        }
        data.extend_from_slice(&picture.data);
        if let Some(file) = &mut self.file {
            let _ = file.write_all(&data);
        }
        if let Some(made) = made {
            let file = Path::new(&self.name).file_name().unwrap_or_default();
            self.came.push(Came {
                at: Instant::now(),
                file: file.to_string_lossy().into(),
                count: self.count,
                made,
            });
        } else {
            note("a picture that nobody made came");
        }
        self.count += 1;
    }
}

struct Try<'a> {
    gpu: &'a Arc<Gpu>,
    page: &'a Page,
    pool: Arc<Mutex<Vec<ID3D11Texture2D>>>,
    video: Arc<VideoSender<Shown>>,
    seen: Arc<Mutex<Seen>>,
    sender: Sender,
    number: u32,
}

impl<'a> Try<'a> {
    fn open(
        gpu: &'a Arc<Gpu>,
        page: &'a Page,
        codec: &'static str,
        line: Line,
        path: PathBuf,
    ) -> std::result::Result<Self, Error> {
        let runtime = runtime()?;
        let (mut viewer, mut pc) = connect(line)?;
        let relayed = line.2;
        let sender = pc.sender.clone();
        #[cfg(has_limits)]
        if relayed {
            sender.set_relayed();
        }
        #[cfg(not(has_limits))]
        let _ = relayed;
        let made = Arc::new(Mutex::new(VecDeque::<Made>::new()));
        let encoder = Watched {
            own: ScreenEncoder::new(gpu.clone(), codec),
            made: made.clone(),
            #[cfg(has_limits)]
            aimed: 0,
        };
        let started = VideoSender::start(encoder, sender.clone());
        let video = Arc::new(started.map_err(|_| Error::Closed)?);
        let confirmed = video.clone();
        runtime.spawn(async move {
            while let Ok((kind, payload)) = pc.receiver.receive().await {
                if kind == MessageType::VideoAck
                    && let Ok(ack) = decode::<VideoAck>(&payload)
                {
                    confirmed.confirm(ack.sequence);
                }
            }
        });
        let seen = Arc::new(Mutex::new(Seen {
            path,
            file: None,
            begun: 0,
            name: String::new(),
            config: None,
            count: 0,
            came: Vec::new(),
        }));
        let own = seen.clone();
        let (answers, needs_time) = (viewer.sender.clone(), line.0 == SLOW_VIEWER.0);
        let (arrived, waiting) = channel();
        runtime.spawn(async move {
            while let Ok(message) = viewer.receiver.receive().await {
                if arrived.send(message).is_err() {
                    break;
                }
            }
        });
        // Its own thread, which wakes up in time.
        thread::spawn(move || {
            while let Ok((kind, payload)) = waiting.recv() {
                match kind {
                    MessageType::VideoConfig => {
                        lock(&own).config = decode::<VideoConfig>(&payload).ok();
                    }
                    MessageType::VideoFrame => {
                        let Ok(picture) = Picture::parse(payload) else {
                            break;
                        };
                        let sequence = picture.sequence;
                        if needs_time {
                            thread::sleep(SHOWING);
                        }
                        // They come in order. One that was made but never sent is passed over.
                        let which = {
                            let mut made = lock(&made);
                            loop {
                                match made.pop_front() {
                                    Some(it) if it.bytes != picture.data.len() => {}
                                    it => break it,
                                }
                            }
                        };
                        lock(&own).take(&picture, which);
                        let ack = VideoAck { sequence };
                        let sent = answers.send_json(MessageType::VideoAck, &ack);
                        if sent.is_err() {
                            break;
                        }
                    }
                    _ => {}
                }
            }
        });
        Ok(Self {
            gpu,
            page,
            pool: Arc::default(),
            video,
            seen,
            sender,
            number: 0,
        })
    }

    /// As if the screen had just changed to this.
    fn show(&mut self, row: i32, letters: u32) -> Result<()> {
        let at = Instant::now();
        let free = lock(&self.pool).pop();
        let texture = match free {
            Some(texture) => texture,
            None => {
                self.gpu
                    .texture(SIZE, DXGI_FORMAT_B8G8R8A8_UNORM, D3D11_BIND_SHADER_RESOURCE)?
            }
        };
        let from = self.page.row(row).cast();
        unsafe {
            (self.gpu.context).UpdateSubresource(&texture, 0, None, from, SIZE.0 * 4, 0);
            if letters > 0 {
                let (left, top, width, height) = LETTER;
                let room = D3D11_BOX {
                    left,
                    top,
                    front: 0,
                    right: left + width * letters,
                    bottom: top + height,
                    back: 1,
                };
                // Within the page: `row` is at most `FAR`, and the letters are near the top of the screen.
                let start = ((top + FROM_BELOW) * SIZE.0 + left) as usize * 4;
                let from = self.page.row(row).add(start).cast();
                (self.gpu.context).UpdateSubresource(&texture, 0, Some(&room), from, SIZE.0 * 4, 0);
            }
        }
        self.number += 1;
        self.video.submit(Shown {
            screen: Screenshot {
                texture,
                size: SIZE,
                pool: self.pool.clone(),
                #[cfg(has_numbers)]
                number: super::encode::next_number(),
            },
            number: self.number,
            row,
            at,
        });
        Ok(())
    }

    fn measure(
        &mut self,
        name: &str,
        from: i32,
        (step, pictures, times): (i32, i32, u32),
    ) -> Result<()> {
        thread::sleep(REST);
        let (start, first) = (Instant::now(), self.number + 1);
        let mut moved = Duration::ZERO;
        for time in 0..times {
            if time > 0 {
                thread::sleep(Duration::from_secs(2));
            }
            let begun = Instant::now();
            for i in 1..=pictures {
                self.show(scrolled(from + (time as i32 * pictures + i) * step), 0)?;
                let next = begun + PICTURE * i as u32;
                thread::sleep(next.saturating_duration_since(Instant::now()));
            }
            // When the last one was shown.
            moved = start.elapsed().saturating_sub(PICTURE);
        }
        for letter in 1..=if times == 0 { LETTERS } else { 0 } {
            self.show(scrolled(from), letter)?;
            let pause = if letter <= SLOWLY {
                LONG_PAUSE
            } else {
                PAUSES[letter as usize % PAUSES.len()]
            };
            thread::sleep(Duration::from_millis(pause));
        }
        thread::sleep(STILL);
        note(&format!(
            "CASE: {name} numbers {first} to {} moved {:.0} ms",
            self.number,
            ms(moved)
        ));
        for it in &lock(&self.seen).came {
            let made = &it.made;
            if it.at < start {
                continue;
            }
            // All times since the movement began, in ms.
            let since = |at: Instant| ms(at.saturating_duration_since(start));
            note(&format!(
                "CAME: {} {} number {} row {} shown {:.0} made {:.0} in {:.0} came {:.0} bytes {}",
                it.file,
                it.count,
                made.number,
                made.row,
                since(made.shown),
                since(made.done),
                ms(made.took),
                since(it.at),
                made.bytes
            ));
        }
        Ok(())
    }

    /// Windows' own encoder begins, and the card's is the second one.
    fn uses_card(&self) -> bool {
        lock(&self.seen).begun > 1
    }
}

impl Drop for Try<'_> {
    fn drop(&mut self) {
        self.sender.close();
    }
}

fn scrolled(rows: i32) -> i32 {
    let far = rows % (2 * FAR);
    far.min(2 * FAR - far)
}

/// Whether the answer was OK.
fn say(text: PCWSTR, buttons: MESSAGEBOX_STYLE) -> bool {
    let look = MB_ICONINFORMATION | MB_TOPMOST | MB_SETFOREGROUND | buttons;
    unsafe { MessageBoxW(None, text, w!("Screen test"), look) == IDOK }
}

/// Without a round it starts the programs in the folders beside it, one after the other: the same measurement of several versions.
pub fn run(own: &Path, quietly: bool, round: Option<&str>) -> std::io::Result<()> {
    let folder = own.parent().unwrap_or(Path::new("."));
    if let Some(round) = round {
        return measure(folder, round);
    }
    let text = w!(
        "This takes about 9 minutes. Until it says \"Done\", please run no video or game, and don't open this PC with Tiptop."
    );
    if !quietly && !say(text, MB_OKCANCEL) {
        return Ok(());
    }
    let mut book = File::create(folder.join("all.txt"))?;
    let start = Instant::now();
    // At GitHub nobody waits, and more rounds show what is chance.
    let rounds: &[&str] = if quietly {
        &["0", "1", "2", "3", WEAK_ROUNDS[0], WEAK_ROUNDS[1]]
    } else {
        &ROUNDS
    };
    for round in rounds {
        for version in VERSIONS {
            let program = folder
                .join(version)
                .join(own.file_name().unwrap_or_default());
            let ended = Command::new(program).args(["round", *round]).status();
            let ended = ended.map(|ended| ended.code());
            let time = start.elapsed().as_secs_f64();
            writeln!(book, "{time:8.3} {version} round {round}: {ended:?}")?;
        }
    }
    writeln!(book, "all done")?;
    if !quietly {
        say(w!("Done. You can use the PC as usual."), MB_OK);
    }
    Ok(())
}

fn measure(folder: &Path, round: &str) -> std::io::Result<()> {
    let file = File::create(folder.join(format!("line_speed-{round}.txt")))?;
    let _ = BOOK.set((Instant::now(), Mutex::new(file)));
    std::panic::set_hook(Box::new(|why| note(&format!("PANIC {why}"))));
    let (last, ends) = LIMITS[usize::from(round != ROUNDS[0])];
    thread::spawn(move || {
        thread::sleep(Duration::from_secs(ends));
        note("STOPPED: no time any more");
        std::process::exit(99);
    });
    match measure_all(folder, round, Duration::from_secs(last)) {
        Ok(()) => note("finished"),
        Err(why) => note(&format!("FAILED: {why}")),
    }
    Ok(())
}

fn has_card(codec: &str) -> bool {
    let kind = MFT_ENUM_FLAG_HARDWARE;
    find(MFT_CATEGORY_VIDEO_ENCODER, None, kind_of(codec), kind).is_ok_and(|all| !all.is_empty())
}

fn measure_all(
    folder: &Path,
    round: &str,
    last: Duration,
) -> std::result::Result<(), Box<dyn std::error::Error>> {
    super::start_media()?;
    let is_weak = WEAK_ROUNDS.contains(&round);
    let page = Page::new(is_weak)?;
    let name = if is_weak {
        "page-light.bgra"
    } else {
        "page.bgra"
    };
    page.save(&folder.join(name))?;
    super::steps::keep_in(folder);
    for line in if is_weak { WEAK } else { LINES } {
        try_line(line)?;
    }
    // Without a card this only shows that the program works.
    let mut ways: Vec<_> = [(HEVC, "hevc"), (H264, "h264")]
        .into_iter()
        .filter(|(codec, _)| has_card(codec))
        .map(|(codec, name)| (codec, name, true))
        .collect();
    if ways.is_empty() {
        ways.push((H264, "windows", false));
    }
    let gpu = Arc::new(Gpu::new(None)?);
    let from = round.parse::<i32>().unwrap_or(0) * 97;
    for (codec, maker, on_card) in ways {
        let mut cases: Vec<_> = LINES
            .into_iter()
            .flat_map(|line| MOVES.map(|how| (line, how)))
            // On a card there is time for typing on one line in each round: first the slow one, then the fast one.
            .filter(|(line, how)| how.3 > 0 || !on_card || line.2 == (round == ROUNDS[0]))
            .collect();
        if !on_card || codec == HEVC && round != ROUNDS[0] {
            cases.push((NARROW, MOVES[1]));
        }
        if !on_card {
            cases.push((SLOW_VIEWER, MOVES[1]));
            // The first round has less time.
            if round != ROUNDS[0] {
                cases.push((WIDENS, LONG));
            }
        }
        if is_weak {
            cases = WEAK.map(|line| (line, STEADY)).to_vec();
        }
        for (line, (what, step, pictures, times)) in cases {
            let name = format!("{maker}-{}-{what}-{round}", line.0);
            let start = BOOK.get().map_or(last, |(start, _)| start.elapsed());
            if start >= last {
                note(&format!("{name}: left out, no time"));
                continue;
            }
            super::steps::begin();
            let mut own = Try::open(&gpu, &page, codec, line, folder.join(&name))?;
            own.show(scrolled(from), 0)?;
            let start = Instant::now();
            while on_card && !own.uses_card() && start.elapsed() < FOR_CARD {
                thread::sleep(Duration::from_millis(20));
            }
            if on_card {
                let (took, time) = (own.uses_card(), start.elapsed().as_secs_f64());
                note(&format!(
                    "{name}: the card makes the pictures: {took}, after {time:.1} s"
                ));
            }
            own.measure(&name, from, (step, pictures, times))?;
            // What the app itself wrote down about its encoder.
            let steps = std::fs::read_to_string(folder.join("last-screen.txt"));
            for step in steps.unwrap_or_default().lines().skip(1) {
                note(&format!("STEP: {name}: {step}"));
            }
        }
    }
    Ok(())
}

// MARK: The page

/// Small text, dark on light and light on dark, longer than the screen.
struct Page {
    paper: HDC,
    picture: HBITMAP,
    dots: *mut u8,
}

impl Page {
    /// `light`: one short column of text, and nothing else.
    pub fn new(light: bool) -> Result<Self> {
        const WORDS: [&str; 24] = [
            "river",
            "table",
            "seven",
            "quiet",
            "window",
            "lamp",
            "Minimum",
            "illicit",
            "garden",
            "0.75",
            "copper",
            "(rows)",
            "8,192",
            "paper",
            "violin",
            "WAVE",
            "small",
            "harbour",
            "if (a != b)",
            "north",
            "jelly",
            "{ x: 1 }",
            "again",
            "Qy",
        ];
        const LINE: i32 = 20;
        let (width, height) = (SIZE.0 as i32, SIZE.1 as i32 + FAR);
        unsafe {
            let paper = CreateCompatibleDC(None);
            let how = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: width,
                    // From the top down.
                    biHeight: -height,
                    biPlanes: 1,
                    biBitCount: 32,
                    ..Default::default()
                },
                ..Default::default()
            };
            let mut dots = std::ptr::null_mut();
            let picture = CreateDIBSection(Some(paper), &how, DIB_RGB_COLORS, &mut dots, None, 0)?;
            SelectObject(paper, picture.into());
            // Ends with the program, like the brushes.
            let font = CreateFontW(
                -12,
                0,
                0,
                0,
                FW_NORMAL.0 as i32,
                0,
                0,
                0,
                DEFAULT_CHARSET,
                OUT_DEFAULT_PRECIS,
                CLIP_DEFAULT_PRECIS,
                CLEARTYPE_QUALITY,
                0,
                w!("Segoe UI"),
            );
            SelectObject(paper, font.into());
            SetBkMode(paper, TRANSPARENT);
            let half = width / 2;
            for (left, back) in [(0, 0xFF_FF_FF), (half, 0x20_20_20)] {
                let all = windows::Win32::Foundation::RECT {
                    left,
                    top: 0,
                    right: left + half,
                    bottom: height,
                };
                FillRect(paper, &all, CreateSolidBrush(COLORREF(back)));
            }
            // Always the same page, without two lines alike.
            let mut chance = 7u32;
            for line in 0..height / LINE {
                for (left, colours) in [
                    (8, [0x10_10_10, 0xB0_40_10]),
                    (half + 8, [0xE0_E0_E0, 0x60_C0_F0]),
                ] {
                    if light && left > half {
                        continue;
                    }
                    let mut text = format!("{line:03} ");
                    while text.len() < if light { 45 } else { 190 } {
                        chance = chance.wrapping_mul(1_103_515_245).wrapping_add(12_345);
                        text.push_str(WORDS[(chance >> 16) as usize % WORDS.len()]);
                        text.push(' ');
                    }
                    SetTextColor(paper, COLORREF(colours[usize::from(line % 5 == 0)]));
                    let _ = TextOutW(paper, left, line * LINE + 2, &HSTRING::from(text));
                }
            }
            let _ = GdiFlush();
            Ok(Self {
                paper,
                picture,
                dots: dots.cast(),
            })
        }
    }

    pub fn row(&self, y: i32) -> *const u8 {
        assert!((0..=FAR).contains(&y), "past the end of the page");
        unsafe { self.dots.add(y as usize * SIZE.0 as usize * 4) }
    }

    pub fn save(&self, file: &Path) -> std::io::Result<()> {
        let length = SIZE.0 as usize * 4 * (SIZE.1 as usize + FAR as usize);
        File::create(file)?.write_all(unsafe { std::slice::from_raw_parts(self.dots, length) })
    }
}

impl Drop for Page {
    fn drop(&mut self) {
        unsafe {
            let _ = DeleteDC(self.paper);
            let _ = DeleteObject(self.picture.into());
        }
    }
}
