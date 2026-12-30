//! Pictures: how they look on the wire, and how neither side ever builds up a backlog.

use std::{
    collections::VecDeque,
    sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError},
    time::Duration,
};

use bytes::{Buf, BytesMut};
use tokio::{sync::Notify, time::Instant};

use crate::{
    PATIENCE,
    channel::{Sender, start_frame},
    error::Error,
    line::NarrowLine,
    message::{MessageType, VideoAck, VideoConfig},
};

/// Unconfirmed pictures a host may have on the way.
pub const WINDOW: usize = 3;
/// The usual one: it looks better at the same size.
pub const HEVC: &str = "hevc";
/// Every device can make and show it, up to 4096 x 2304.
pub const H264: &str = "h264";
/// How long pictures in the wrong codec may still come after asking for another one.
const SWITCH: Duration = Duration::from_secs(5);
/// A picture the encoder dropped is tried again, because on a still screen no other one comes.
const PAUSE: Duration = Duration::from_millis(100);
/// So often after `PAUSE`, and then after `LONG_PAUSE`, until it gets through or a newer one comes.
const QUICK_TRIES: u32 = 20;
const LONG_PAUSE: Duration = Duration::from_secs(1);
/// For all quick ones together, because a broken encoder may take a second to fail.
const TRYING: Duration = Duration::from_secs(5);
/// A whole picture that was asked for may never come, because the host's encoder drops it. On a still screen no other one comes by
/// itself. It may be large, so this counts from the last piece of something large.
const ASK_AGAIN: Duration = Duration::from_secs(2);
/// Also while something large arrives, because it may be a file. Nobody can tell before all of it is there.
const ASK_BUSY: Duration = Duration::from_secs(10);
/// This long without a failure, and a whole picture is really on the screen.
const SETTLED: Duration = Duration::from_secs(2);
/// Something has to arrive this long after a request before the next one. On a silent line they would only pile up.
const ANSWERED: Duration = Duration::from_secs(1);
/// Nobody knows more codecs than this.
const CODECS: usize = 8;

/// The most that pictures take, in bits a second.
pub const MOST_BITS: u32 = 40_000_000;
/// The server passes on 20 Mbit/s each way and slows down what is above. This leaves room for everything that isn't a picture.
pub const RELAY_BITS: u32 = 16_000_000;
/// While things move a picture leaves something out. Windows' own encoder does that even at the highest limit, until small text can't be
/// read. Once the screen stands still for this long, the same one is sent again and again, each a little sharper, until something new
/// comes.
const STILL: Duration = Duration::from_millis(100);
const REPEAT_EVERY: Duration = Duration::from_micros(16_667);
/// Every new picture earns some, and a long movement earns many. It doesn't go by size: small pictures leave something out too, and a
/// cursor on a sharp page can take as much as a whole line of text. Ten make a page sharp that jumped once.
const REPEATS_FOR_EACH: u32 = 10;
const MOST_REPEATS: u32 = 90;
/// They come out of a store that fills up slowly, because a cursor may blink for hours. What is owed waits for it.
const REPEATS_EACH_SECOND: f64 = 5.0;

const KEYFRAME: u8 = 1;
const START_CODE: [u8; 4] = [0, 0, 0, 1];

// MARK: Viewer

/// One encoded picture, ready for a decoder: HEVC or H.264 with start codes (Annex B).
pub struct Picture {
    pub sequence: u32,
    pub is_keyframe: bool,
    /// Set on a picture that needs the decoder to be set up again: the first one, and when the size changes.
    pub config: Option<VideoConfig>,
    /// The host's display that it shows. `None`: it knows only its main one.
    pub display: Option<u32>,
    /// The first whole one after a list with only one display.
    pub(crate) is_alone: bool,
    pub data: BytesMut,
}

impl Picture {
    /// `sequence u32 | flags u8 | NAL units, each with a u32 length`. Swaps the lengths for start codes in place.
    pub(crate) fn parse(mut payload: BytesMut) -> Result<Self, Error> {
        if payload.len() <= 5 {
            return Err(Error::broken("empty picture"));
        }
        let (sequence, flags) = (payload.get_u32(), payload.get_u8());
        let mut rest = &mut payload[..];
        while !rest.is_empty() {
            let (length, after) = rest
                .split_first_chunk_mut::<4>()
                .ok_or(Error::broken("malformed picture"))?;
            let count = u32::from_be_bytes(*length) as usize;
            if count == 0 || count > after.len() {
                return Err(Error::broken("malformed picture"));
            }
            *length = START_CODE;
            rest = &mut after[count..];
        }
        Ok(Self {
            sequence,
            is_keyframe: flags & KEYFRAME != 0,
            config: None,
            display: None,
            is_alone: false,
            data: payload,
        })
    }
}

impl VideoConfig {
    pub(crate) fn check(self) -> Result<Self, Error> {
        let fits = |side: u32| (1..=16_384).contains(&side);
        if matches!(self.codec.as_str(), HEVC | H264)
            && fits(self.width)
            && fits(self.height)
            && !self.parameter_sets.is_empty()
            && self.parameter_sets.iter().all(|set| !set.is_empty())
        {
            Ok(self)
        } else {
            Err(Error::broken("unusable video"))
        }
    }

    /// The parameter sets with start codes. For HEVC this is Android's `csd-0`.
    pub fn annex_b(&self) -> Vec<u8> {
        self.parameter_sets
            .iter()
            .flat_map(|set| START_CODE.iter().chain(set))
            .copied()
            .collect()
    }
}

/// Pictures the decoder hasn't taken yet.
///
/// A picture is confirmed when it is taken, so a slow decoder makes the host send fewer instead of adding delay.
pub(crate) struct Pictures {
    sender: Sender,
    /// What the app can show.
    codecs: Vec<String>,
    state: Mutex<Waiting>,
    arrived: Notify,
    taken: Notify,
}

struct Waiting {
    pictures: VecDeque<Picture>,
    /// Sent just before each keyframe. `None` also while it is one the app can't show.
    config: Option<VideoConfig>,
    /// What it said. A decoder doesn't care, so it isn't in `config` any more.
    display: Option<u32>,
    /// A list with only one display came, and since then a videoConfig.
    alone: Alone,
    /// Since when there has been nothing but pictures the app can't show.
    useless_since: Option<Instant>,
    /// What the decoder was last set up with.
    current: Option<VideoConfig>,
    /// Nothing can be decoded until one arrives.
    needs_keyframe: bool,
    /// When the host was asked for one.
    asked: Option<Instant>,
    /// When a whole one came, until it is certain that it stays on the screen.
    came: Option<Instant>,
    /// When somebody looked last, and how long it has been missing, without the time in which the host was silent: since the last
    /// piece of something large, and in all.
    looked: Instant,
    missed: Duration,
    lacked: Duration,
    /// When the first picture came that the app can show.
    begun: Option<Instant>,
    /// One is on the screen.
    is_shown: bool,
    /// When the app gave up on HEVC before anything was on the screen. Only pictures in H.264 count from then on.
    again: Option<Instant>,
    over: bool,
}

#[derive(Clone, Copy, PartialEq)]
enum Alone {
    No,
    Listed,
    Configured,
}

impl Waiting {
    /// The host is asked for a whole picture now. If one was missing already, or the last one failed as well, that time goes on.
    fn misses_whole(&mut self) {
        let now = Instant::now();
        self.settle();
        if self.came.is_none() && (!self.needs_keyframe || self.asked.is_none()) {
            self.start_anew();
            self.looked = now;
        }
        (self.needs_keyframe, self.asked, self.came) = (true, Some(now), None);
    }

    fn settle(&mut self) {
        if self.came.is_some_and(|came| came.elapsed() >= SETTLED) {
            self.start_anew();
        }
    }

    fn start_anew(&mut self) {
        (self.came, self.missed, self.lacked) = (None, Duration::ZERO, Duration::ZERO);
    }
}

impl Pictures {
    pub fn new(sender: Sender, codecs: Vec<String>) -> Self {
        let state = Waiting {
            pictures: VecDeque::new(),
            config: None,
            display: None,
            alone: Alone::No,
            useless_since: None,
            current: None,
            needs_keyframe: true,
            asked: None,
            came: None,
            looked: Instant::now(),
            missed: Duration::ZERO,
            lacked: Duration::ZERO,
            begun: None,
            is_shown: false,
            again: None,
            over: false,
        };
        Self {
            sender,
            codecs,
            state: Mutex::new(state),
            arrived: Notify::new(),
            taken: Notify::new(),
        }
    }

    /// A list came. `is_alone`: the host has only one display left.
    pub fn listed(&self, is_alone: bool) {
        let mut state = self.lock();
        if is_alone {
            state.alone = Alone::Listed;
        } else {
            // Another one is back, so typing waits for a click after all.
            state.alone = Alone::No;
            for picture in &mut state.pictures {
                picture.is_alone = false;
            }
        }
    }

    pub fn configure(&self, mut config: VideoConfig) {
        let mut state = self.lock();
        state.display = config.display.take();
        if state.alone == Alone::Listed {
            state.alone = Alone::Configured;
        }
        if self.codecs.contains(&config.codec) {
            state.config = Some(config);
            state.useless_since = None;
        } else {
            state.config = None;
            state.needs_keyframe = true;
            state.useless_since.get_or_insert_with(Instant::now);
        }
    }

    /// The host was asked for another codec and doesn't care, because it is too old to know the question.
    pub fn is_useless(&self) -> bool {
        self.lock()
            .useless_since
            .is_some_and(|since| since.elapsed() > SWITCH)
    }

    /// There was a picture the app can show.
    pub fn has_begun(&self) -> bool {
        self.lock().begun.is_some()
    }

    /// This device asks for H.264 after all, so the wait starts once more. Only once, or it could go on for ever.
    pub fn begin_again(&self) {
        let mut state = self.lock();
        // It starts with a whole picture, which can get lost like any other.
        state.misses_whole();
        if state.again.is_none() && !state.is_shown {
            state.again = Some(Instant::now());
            state.begun = None;
        }
    }

    pub fn began_again(&self) -> Option<Instant> {
        self.lock().again
    }

    /// The app has put one on the screen.
    pub fn shown(&self) {
        self.lock().is_shown = true;
    }

    /// They come, but this device doesn't get any of them on its screen. One that is still arriving may be the one that works.
    pub fn stays_dark(&self, arriving: Instant) -> bool {
        let state = self.lock();
        let is_late = |begun: Instant| begun.max(arriving).elapsed() > PATIENCE;
        !state.is_shown && state.begun.is_some_and(is_late)
    }

    pub fn is_shown(&self) -> bool {
        self.lock().is_shown
    }

    /// Waits while [`WINDOW`] pictures haven't been taken, which only happens if the host ignores the window. Nothing is read
    /// meanwhile, no matter what it is, and that pushes back on the host through the network.
    pub async fn put(&self, mut picture: Picture) {
        loop {
            {
                let mut state = self.lock();
                if state.over {
                    return;
                }
                picture.display = state.display;
                if picture.is_keyframe && state.config.is_some() {
                    // It replaces everything before it.
                    for old in std::mem::take(&mut state.pictures) {
                        self.confirm(old.sequence);
                        picture.is_alone |= old.is_alone;
                    }
                    // Others may follow every second. The first one counts, until something fails.
                    if std::mem::take(&mut state.needs_keyframe) {
                        state.came = Some(Instant::now());
                    }
                    picture.config = state.config.clone();
                    if state.alone == Alone::Configured {
                        (state.alone, picture.is_alone) = (Alone::No, true);
                    }
                } else if state.needs_keyframe {
                    self.confirm(picture.sequence);
                    if state.asked.is_none() && state.useless_since.is_none() {
                        state.misses_whole();
                        self.ask();
                    }
                    return;
                }
                if state.pictures.len() < WINDOW {
                    state.pictures.push_back(picture);
                    let codec = state.config.as_ref().map(|config| config.codec.as_str());
                    if state.again.is_none() || codec == Some(H264) {
                        state.begun.get_or_insert_with(Instant::now);
                    }
                    self.arrived.notify_one();
                    return;
                }
            }
            self.taken.notified().await;
        }
    }

    /// The next picture in order, or `None` when the session is over. One caller at a time.
    pub async fn next(&self) -> Option<Picture> {
        loop {
            {
                let mut state = self.lock();
                if state.over {
                    self.arrived.notify_one();
                    return None;
                }
                if let Some(mut picture) = state.pictures.pop_front() {
                    if picture.config.is_some() {
                        if picture.config == state.current {
                            picture.config = None;
                        } else {
                            state.current.clone_from(&picture.config);
                        }
                    }
                    self.confirm(picture.sequence);
                    self.taken.notify_one();
                    return Some(picture);
                }
            }
            self.arrived.notified().await;
        }
    }

    /// The decoder can't go on. Drops everything until a fresh start arrives.
    pub fn restart(&self) {
        let mut state = self.lock();
        for old in std::mem::take(&mut state.pictures) {
            self.confirm(old.sequence);
            if old.is_alone && state.alone == Alone::No {
                state.alone = Alone::Configured;
            }
        }
        state.misses_whole();
        state.current = None;
        self.taken.notify_one();
        self.ask();
    }

    /// Call it every second. Asks again for a whole picture that doesn't come, and returns whether it has been missing for too long:
    /// the old one looks live, and somebody goes on typing into it. `heard`: when anything arrived last.
    pub fn stays_old(&self, arriving: Instant, heard: Instant) -> bool {
        let mut state = self.lock();
        let before = std::mem::replace(&mut state.looked, Instant::now());
        state.settle();
        let is_missing = state.needs_keyframe && state.useless_since.is_none();
        let missing = state.asked.filter(|_| is_missing);
        if missing.is_none() && state.came.is_none() {
            state.start_anew();
            return false;
        }
        // An answer can come at the very moment of a look.
        if heard >= before {
            // Not the time this device slept either.
            let time = before.elapsed().min(ASK_AGAIN);
            state.missed += time;
            state.lacked += time;
        }
        if arriving >= before {
            state.missed = Duration::ZERO;
        }
        if state.missed >= PATIENCE || state.lacked >= crate::OPEN_TIMEOUT {
            return true;
        }
        let Some(asked) = missing else {
            return false;
        };
        let is_late = asked.max(arriving).elapsed() >= ASK_AGAIN || asked.elapsed() >= ASK_BUSY;
        if is_late && heard.duration_since(asked) >= ANSWERED {
            state.asked = Some(Instant::now());
            self.ask();
        }
        false
    }

    /// `false` if it was over already.
    pub fn end(&self) -> bool {
        let mut state = self.lock();
        state.pictures.clear();
        self.arrived.notify_one();
        self.taken.notify_one();
        !std::mem::replace(&mut state.over, true)
    }

    fn confirm(&self, sequence: u32) {
        let _ = self
            .sender
            .send_json(MessageType::VideoAck, &VideoAck { sequence });
    }

    fn ask(&self) {
        let _ = self.sender.send(MessageType::KeyframeRequest, &[]);
    }

    fn lock(&self) -> MutexGuard<'_, Waiting> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

// MARK: Host

/// Asks for the newest picture once more, as a whole one.
pub type Again = Arc<dyn Fn() + Send + Sync>;

/// The platform's encoder, set up for delay: real time, no reordering, nothing held back.
pub trait Encoder: Send + 'static {
    /// A captured screen, such as a texture handle. Dropping it gives it back.
    type Picture: Send + Sync + 'static;

    /// Whether this computer can make `codec`, [`HEVC`] or [`H264`]. If so, it uses it from the next picture on, which will be a
    /// keyframe. Pictures bigger than 4096 x 2304 are scaled down for H.264. Called on the same thread as `encode`.
    fn use_codec(&mut self, codec: &str) -> bool;

    /// Called once, before anything else. For one that can do better after a while, although the screen is still.
    fn when_better(&mut self, _again: Again) {}

    /// The most that pictures may take from the next one on, in bits a second. Called on the same thread as `encode`, before each
    /// picture.
    fn aim(&mut self, _bits_per_second: u32) {}

    /// Whether the last picture followed [`aim`](Self::aim) and is small when little changed. If not, a still one isn't repeated
    /// either: each would be as big as the first.
    fn adapts(&self) -> bool {
        false
    }

    /// Always called on the same thread. `None`: the encoder dropped it.
    fn encode(&mut self, picture: &Self::Picture, keyframe: bool) -> Option<EncodedPicture>;
}

pub struct EncodedPicture {
    pub is_keyframe: bool,
    pub config: VideoConfig,
    /// NAL units, each with a big endian u32 length in front instead of a start code.
    pub data: Vec<u8>,
}

/// How far the pictures have come.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Stage {
    /// There is no screen to encode yet.
    NoScreen,
    /// The encoder has one, and none was ever sent.
    Encoding,
    /// The encoder failed too often with the newest one, which is now tried only once a second.
    GaveUp,
    Sent,
}

/// Encodes and sends the newest picture, never a backlog.
///
/// At most [`WINDOW`] pictures may be unconfirmed by the viewer. While the window is full only the latest is kept, so a slow
/// network costs frame rate instead of building up delay.
pub struct VideoSender<P>(Arc<Desk<P>>);

struct Desk<P> {
    state: Mutex<Slot<P>>,
    changed: Condvar,
}

struct Slot<P> {
    /// Which display the latest one shows. `None`: the platform doesn't say.
    display: Option<u32>,
    /// A picture of another display, until the session changes to it.
    other: Option<(u32, Arc<P>)>,
    marks: Marks,
    /// The first picture after something else took the line. Until it is confirmed, how long pictures take says nothing.
    aside: Option<u32>,
    /// What the viewer asked for, until the encoder's thread sees it.
    codecs: Option<Vec<String>>,
    latest: Option<Arc<P>>,
    latest_is_sent: bool,
    /// How often the encoder dropped the latest one, since when, and when it is tried again.
    drops: u32,
    dropped_since: Option<Instant>,
    pause: Option<Instant>,
    needs_keyframe: bool,
    /// And when each left. `None`: it is still being made, or it is a repeat. Those may be bigger than the line can take.
    unconfirmed: Vec<(u32, Option<Instant>)>,
    line: NarrowLine,
    repeats: Repeats,
    sequence: u32,
    has_sent: bool,
    gave_up: bool,
    over: bool,
}

/// Lets the session find out when the viewer has a whole picture that was made after a certain moment.
#[derive(Default)]
struct Marks {
    last: u32,
    /// For the next whole picture.
    due: Option<u32>,
    /// The number of the picture that carried it.
    sent: Option<(u32, u32)>,
    confirmed: u32,
}

/// How often a still picture comes again. The same as in `VideoSender.swift`.
struct Repeats {
    owed: u32,
    next: Option<Instant>,
    /// At `filled`.
    store: f64,
    filled: Instant,
}

impl Repeats {
    fn new() -> Self {
        Self {
            owed: 0,
            next: None,
            store: f64::from(MOST_REPEATS),
            filled: Instant::now(),
        }
    }

    /// When the next one is due, if any.
    fn due(&self) -> Option<Instant> {
        let missing = (1.0 - self.store).max(0.0) / REPEATS_EACH_SECOND;
        let next = self.next.filter(|_| self.owed > 0)?;
        Some(next.max(self.filled + Duration::from_secs_f64(missing)))
    }

    /// A new picture was made.
    fn earn(&mut self) {
        self.owed = MOST_REPEATS.min(self.owed + REPEATS_FOR_EACH);
        self.next = Some(Instant::now() + STILL);
    }

    fn take(&mut self) {
        let now = Instant::now();
        let more = now.duration_since(self.filled).as_secs_f64() * REPEATS_EACH_SECOND;
        self.store = (self.store + more).min(f64::from(MOST_REPEATS)) - 1.0;
        (self.filled, self.next) = (now, Some(now + REPEAT_EVERY));
        self.owed -= 1;
    }
}

impl<P: Send + Sync + 'static> VideoSender<P> {
    pub fn start(mut encoder: impl Encoder<Picture = P>, sender: Sender) -> std::io::Result<Self> {
        let slot = Slot {
            display: None,
            other: None,
            marks: Marks::default(),
            aside: None,
            codecs: None,
            latest: None,
            latest_is_sent: true,
            drops: 0,
            dropped_since: None,
            pause: None,
            needs_keyframe: true,
            unconfirmed: Vec::new(),
            line: NarrowLine::new(sender.is_relayed()),
            repeats: Repeats::new(),
            sequence: 0,
            has_sent: false,
            gave_up: false,
            over: false,
        };
        let desk = Arc::new(Desk {
            state: Mutex::new(slot),
            changed: Condvar::new(),
        });
        let weak = Arc::downgrade(&desk);
        encoder.when_better(Arc::new(move || {
            if let Some(desk) = weak.upgrade() {
                desk.change(Slot::start_over);
            }
        }));
        let own = desk.clone();
        std::thread::Builder::new()
            .name("tiptop-video".into())
            .spawn(move || own.work(encoder, &sender))?;
        Ok(Self(desk))
    }

    /// Never blocks: it only replaces the picture that is waiting.
    pub fn submit(&self, picture: P) {
        self.0.change(|slot| {
            slot.latest = Some(Arc::new(picture));
            slot.send_latest();
        });
    }

    /// Say it before the session goes on. Pictures of any other display then wait for [`switch_to`](Self::switch_to).
    pub(crate) fn begin_with(&self, display: u32) {
        self.0.change(|slot| slot.display = Some(display));
    }

    /// Like [`submit`](Self::submit), for a computer with several displays. Without [`begin_with`](Self::begin_with) the first one that
    /// comes is shown. A picture of another one waits,
    /// and that is what `true` means.
    pub(crate) fn submit_from(&self, display: u32, picture: P) -> bool {
        let mut waits = false;
        self.0.change(|slot| {
            waits = *slot.display.get_or_insert(display) != display;
            let picture = Arc::new(picture);
            if waits {
                slot.other = Some((display, picture));
            } else {
                slot.latest = Some(picture);
                slot.send_latest();
            }
        });
        waits
    }

    /// Whether a picture of this one waits.
    pub(crate) fn has_from(&self, display: u32) -> bool {
        let slot = self.0.lock();
        slot.other.as_ref().is_some_and(|other| other.0 == display)
    }

    pub(crate) fn forget_other(&self) {
        self.0.change(|slot| slot.other = None);
    }

    /// Goes on with the picture that waits, as a whole one. None of the old display follows it. Returns its mark, or `None` if there is none.
    pub(crate) fn switch_to(&self, display: u32) -> Option<u32> {
        let mut mark = None;
        self.0.change(|slot| {
            if let Some((_, picture)) = slot.other.take().filter(|other| other.0 == display) {
                (slot.display, slot.latest) = (Some(display), Some(picture));
                mark = Some(slot.start_marked());
            }
        });
        mark
    }

    /// The same picture as a whole one. Returns its mark.
    pub(crate) fn fresh(&self) -> u32 {
        let mut mark = 0;
        self.0.change(|slot| mark = slot.start_marked());
        mark
    }

    /// The viewer has a picture with this mark or a later one.
    pub(crate) fn is_confirmed(&self, mark: u32) -> bool {
        self.0.lock().marks.confirmed >= mark
    }

    /// Sends something else that is big. The pictures that it holds up don't count when the line is judged.
    pub(crate) fn beside(&self, send: impl FnOnce()) {
        let mut slot = self.0.lock();
        for (_, left) in &mut slot.unconfirmed {
            *left = None;
        }
        slot.aside = Some(slot.sequence.wrapping_add(1));
        send();
    }

    /// In bits a second, as it is judged now.
    pub(crate) fn line(&self) -> u32 {
        self.0.lock().line.bits_per_second()
    }

    /// An encoder can also fail because its graphics card is gone. Then whoever takes the pictures makes everything anew.
    pub fn stage(&self) -> Stage {
        let slot = self.0.lock();
        match (slot.gave_up, slot.has_sent, &slot.latest) {
            (true, ..) => Stage::GaveUp,
            (_, true, _) => Stage::Sent,
            (.., None) => Stage::NoScreen,
            _ => Stage::Encoding,
        }
    }

    pub(crate) fn has_sent(&self) -> bool {
        self.0.lock().has_sent
    }

    pub(crate) fn confirm(&self, sequence: u32) {
        self.0.change(|slot| {
            if let Some((mark, at)) = slot.marks.sent
                && sequence >= at
                && sequence <= slot.sequence
            {
                (slot.marks.confirmed, slot.marks.sent) = (mark, None);
            }
            if (slot.aside).is_some_and(|first| sequence >= first && sequence <= slot.sequence) {
                slot.aside = None;
            }
            let Some(at) = slot.unconfirmed.iter().position(|one| one.0 == sequence) else {
                return;
            };
            if let (_, Some(left)) = slot.unconfirmed.remove(at) {
                slot.line.confirmed(left.elapsed(), Instant::now());
            }
        });
    }

    /// The screen may be still, so this sends the last picture again.
    pub(crate) fn request_keyframe(&self) {
        self.0.change(Slot::start_over);
    }

    /// Uses the first of these that this computer can make. If there is none, the session ends.
    pub(crate) fn request(&self, codecs: Vec<String>) {
        self.0.change(|slot| slot.codecs = Some(codecs));
    }
}

impl<P> Drop for VideoSender<P> {
    fn drop(&mut self) {
        self.0.change(|slot| {
            slot.over = true;
            slot.latest = None;
        });
    }
}

impl<P> Slot<P> {
    /// For one more on the way.
    fn take_number(&mut self) -> u32 {
        self.sequence = self.sequence.wrapping_add(1);
        self.unconfirmed.push((self.sequence, None));
        self.sequence
    }

    fn start_over(&mut self) {
        self.needs_keyframe = true;
        self.send_latest();
    }

    fn start_marked(&mut self) -> u32 {
        self.marks.last += 1;
        self.marks.due = Some(self.marks.last);
        self.start_over();
        self.marks.last
    }

    fn send_latest(&mut self) {
        self.latest_is_sent = self.latest.is_none();
        (self.drops, self.dropped_since, self.pause) = (0, None, None);
        self.gave_up = false;
    }

    /// Tries it again a little later, unless there is something newer to send anyway.
    fn dropped(&mut self) {
        if !self.latest_is_sent {
            return;
        }
        let since = *self.dropped_since.get_or_insert_with(Instant::now);
        self.gave_up = self.drops >= QUICK_TRIES || since.elapsed() >= TRYING;
        self.latest_is_sent = self.latest.is_none();
        self.drops = self.drops.saturating_add(1);
        let pause = if self.gave_up { LONG_PAUSE } else { PAUSE };
        self.pause = Some(Instant::now() + pause);
    }
}

/// A new picture for the encoder.
struct Whole<P> {
    picture: Arc<P>,
    sequence: u32,
    display: Option<u32>,
    keyframe: bool,
    mark: Option<u32>,
}

enum Work<P> {
    Use(Vec<String>),
    Encode(Whole<P>),
    Repeat(Arc<P>, u32),
}

impl<P> Desk<P> {
    fn change(&self, change: impl FnOnce(&mut Slot<P>)) {
        change(&mut self.lock());
        self.changed.notify_one();
    }

    fn lock(&self) -> MutexGuard<'_, Slot<P>> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn work(&self, mut encoder: impl Encoder<Picture = P>, sender: &Sender) {
        while let Some(work) = self.next() {
            let (whole, is_new) = match work {
                Work::Encode(whole) => (whole, true),
                Work::Repeat(picture, sequence) => {
                    let whole = Whole {
                        picture,
                        sequence,
                        display: None,
                        keyframe: false,
                        mark: None,
                    };
                    (whole, false)
                }
                Work::Use(codecs) => {
                    let mut wanted = codecs.iter().take(CODECS);
                    if !wanted.any(|codec| encoder.use_codec(codec)) {
                        return sender.close();
                    }
                    self.lock().start_over();
                    continue;
                }
            };
            let Whole {
                picture,
                sequence,
                display,
                keyframe,
                mark,
            } = whole;
            // Nothing else needs the line while the screen stands still.
            let bits = if is_new {
                self.lock().line.bits_per_second()
            } else {
                MOST_BITS
            };
            encoder.aim(bits);
            let mut encoded = encoder.encode(&picture, keyframe);
            if let Some(encoded) = &mut encoded {
                encoded.config.display = display;
            }
            if is_new {
                let mut slot = self.lock();
                let counts = slot.aside.is_none();
                let one = slot.unconfirmed.iter_mut().find(|one| one.0 == sequence);
                if let Some((_, left)) = one {
                    *left = counts.then(Instant::now);
                }
                // Before it leaves, because the answer may be quick.
                if let Some(mark) = mark {
                    slot.marks.sent = Some((mark, sequence));
                }
            }
            // One that is too large to send never gets confirmed either.
            let is_sent = encoded.is_some_and(|encoded| send(sender, sequence, &encoded).is_ok());
            let mut slot = self.lock();
            if is_sent {
                (slot.has_sent, slot.gave_up) = (true, false);
                if is_new && encoder.adapts() {
                    slot.repeats.earn();
                }
            } else {
                slot.unconfirmed.retain(|sent| sent.0 != sequence);
                // The next one is due soon anyway.
                if !is_new {
                    continue;
                }
                slot.needs_keyframe |= keyframe;
                if mark.is_some() {
                    slot.marks.sent = None;
                    slot.marks.due = slot.marks.due.or(mark);
                }
                slot.dropped();
            }
        }
    }

    /// Waits until there is a new picture and room for it.
    fn next(&self) -> Option<Work<P>> {
        let mut slot = self.lock();
        loop {
            if slot.over {
                return None;
            }
            if let Some(codecs) = slot.codecs.take() {
                return Some(Work::Use(codecs));
            }
            if slot.latest_is_sent || slot.unconfirmed.len() >= WINDOW {
                // One place always stays free for something new.
                let has_room = slot.unconfirmed.len() + 1 < WINDOW;
                let due = (slot.repeats.due()).filter(|_| slot.latest_is_sent && has_room);
                let Some(due) = due else {
                    let changed = self.changed.wait(slot);
                    slot = changed.unwrap_or_else(PoisonError::into_inner);
                    continue;
                };
                let left = due.saturating_duration_since(Instant::now());
                if !left.is_zero() {
                    let changed = self.changed.wait_timeout(slot, left);
                    slot = changed.unwrap_or_else(PoisonError::into_inner).0;
                    continue;
                }
                let picture = slot.latest.clone()?;
                slot.repeats.take();
                return Some(Work::Repeat(picture, slot.take_number()));
            }
            let pause = slot.pause.map_or(Duration::ZERO, |end| {
                end.saturating_duration_since(Instant::now())
            });
            if pause.is_zero() {
                break;
            }
            let changed = self.changed.wait_timeout(slot, pause);
            slot = changed.unwrap_or_else(PoisonError::into_inner).0;
        }
        let picture = slot.latest.clone()?;
        let sequence = slot.take_number();
        slot.latest_is_sent = true;
        slot.repeats.next = None;
        let keyframe = std::mem::take(&mut slot.needs_keyframe);
        Some(Work::Encode(Whole {
            picture,
            sequence,
            display: slot.display,
            keyframe,
            mark: slot.marks.due.take_if(|_| keyframe),
        }))
    }
}

fn send(sender: &Sender, sequence: u32, encoded: &EncodedPicture) -> Result<(), Error> {
    if encoded.is_keyframe {
        sender.send_json(MessageType::VideoConfig, &encoded.config)?;
    }
    let mut frame = start_frame(MessageType::VideoFrame, 5 + encoded.data.len());
    frame.extend_from_slice(&sequence.to_be_bytes());
    frame.push(if encoded.is_keyframe { KEYFRAME } else { 0 });
    frame.extend_from_slice(&encoded.data);
    sender.send_frame(frame)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// In pretend time. The same as in `StillPictureTests.swift`.
    #[tokio::test(start_paused = true)]
    async fn a_blinking_cursor_costs_little() {
        async fn run(repeats: &mut Repeats, seconds: f64) -> usize {
            let (end, mut count) = (Instant::now() + Duration::from_secs_f64(seconds), 0);
            while let Some(due) = repeats.due().filter(|due| *due < end) {
                tokio::time::sleep_until(due).await;
                repeats.take();
                count += 1;
            }
            tokio::time::sleep_until(end).await;
            count
        }
        let mut repeats = Repeats::new();
        repeats.earn();
        assert_eq!(run(&mut repeats, 0.3).await, 10);
        let mut count = 0;
        for _ in 0..7200 {
            repeats.earn();
            count += run(&mut repeats, 0.5).await;
        }
        assert!((17_500..=18_200).contains(&count), "{count}");
        repeats.earn();
        assert!((9..=11).contains(&run(&mut repeats, 2.1).await));
        // It ends, and the store is full again after a while.
        run(&mut repeats, 60.0).await;
        assert_eq!(repeats.owed, 0);
        for _ in 0..20 {
            repeats.earn();
        }
        assert_eq!(run(&mut repeats, 1.8).await, 90);
    }

    /// Otherwise a small picture could make the live one worse for a while.
    #[test]
    fn what_a_small_picture_holds_up_says_nothing_about_the_line() {
        let slot = Slot {
            display: None,
            other: None,
            marks: Marks::default(),
            aside: None,
            codecs: None,
            latest: None::<Arc<u32>>,
            latest_is_sent: true,
            drops: 0,
            dropped_since: None,
            pause: None,
            needs_keyframe: false,
            unconfirmed: vec![(6, Some(Instant::now())), (7, None)],
            line: NarrowLine::new(true),
            repeats: Repeats::new(),
            sequence: 7,
            has_sent: true,
            gave_up: false,
            over: false,
        };
        let desk = Desk {
            state: Mutex::new(slot),
            changed: Condvar::new(),
        };
        let video = VideoSender(Arc::new(desk));
        let mut is_sent = false;
        video.beside(|| is_sent = true);
        assert!(is_sent);
        assert_eq!(video.0.lock().unconfirmed, [(6, None), (7, None)]);
        // Those from before don't end it, and neither does a number that was never used.
        for (sequence, counts) in [(6, false), (7, false), (8, false), (8, true)] {
            if counts {
                video.0.lock().take_number();
            }
            video.confirm(sequence);
            assert_eq!(video.0.lock().aside.is_none(), counts, "{sequence}");
        }
    }

    /// The number of tries has a test in `tests/session.rs`.
    #[test]
    fn a_dropped_picture_is_tried_less_often_after_some_seconds() {
        let ago = |seconds| Instant::now().checked_sub(Duration::from_secs(seconds));
        for (dropped_since, is_quick) in [(None, true), (ago(4), true), (ago(6), false)] {
            let mut slot = Slot {
                display: None,
                other: None,
                marks: Marks::default(),
                aside: None,
                codecs: None,
                latest: Some(Arc::new(1)),
                latest_is_sent: true,
                drops: 2,
                dropped_since,
                pause: None,
                needs_keyframe: false,
                unconfirmed: vec![],
                line: NarrowLine::new(false),
                repeats: Repeats::new(),
                sequence: 0,
                has_sent: false,
                gave_up: false,
                over: false,
            };
            slot.dropped();
            assert!(!slot.latest_is_sent);
            assert_eq!(slot.gave_up, !is_quick);
            let pause = slot.pause.unwrap().duration_since(Instant::now());
            assert_eq!(pause <= PAUSE, is_quick, "{pause:?}");
            assert!(pause <= LONG_PAUSE);
            // A newer one always gets its chance.
            slot.send_latest();
            assert!(!slot.latest_is_sent && slot.dropped_since.is_none() && !slot.gave_up);
        }
    }
}
