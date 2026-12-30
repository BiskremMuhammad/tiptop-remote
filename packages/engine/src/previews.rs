//! Small still pictures of the displays, for the choice between them. See "Small pictures of the displays" in PROTOCOL.md. Nobody keeps
//! them, and they never go to the disk or into a log.

use std::{
    collections::HashMap,
    convert::Infallible,
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    time::Duration,
};

use tokio::{
    sync::{Notify, OwnedMutexGuard},
    task::spawn_blocking,
    time::{Instant, sleep, sleep_until, timeout},
};

use crate::{
    channel::Sender,
    line::NARROW_BITS,
    message::{Display, MessageType, PreviewRequest},
    screens::Screens,
    session::SessionEvents,
    video::VideoSender,
    wallpaper::{LARGEST_PREVIEW, Pixels, PlainJpeg, guarded},
};

/// No more than four in a second.
const EACH: Duration = Duration::from_millis(250);
/// While the line is narrow.
const EACH_NARROW: Duration = Duration::from_secs(1);
/// For the same display.
const SAME: Duration = Duration::from_secs(2);
/// A picture that takes longer is none.
const LATE: Duration = Duration::from_secs(1);
/// The one before hangs, so there is none.
const STUCK: Duration = Duration::from_secs(3);
/// The viewer asks no more after this long without an answer.
const NO_ANSWER: Duration = Duration::from_secs(5);
const LOOKS: Duration = Duration::from_millis(50);

// MARK: The opened side

type Paint = dyn Fn(&str) -> Option<Pixels> + Send + Sync;

/// Makes them. One for all sessions of this computer, because the limits count for all together.
pub struct Previews {
    paint: Box<Paint>,
    turns: Arc<tokio::sync::Mutex<Turns>>,
}

#[derive(Default)]
struct Turns {
    last: Option<Instant>,
    /// By what the platform calls them.
    each: HashMap<String, Instant>,
}

/// Which display somebody wants to see. Only the last one waits.
#[derive(Default)]
pub(crate) struct Wish {
    id: Mutex<Option<u32>>,
    news: Notify,
}

impl Wish {
    pub fn put(&self, id: u32) {
        *lock(&self.id) = Some(id);
        self.news.notify_one();
    }

    async fn look(&self) -> u32 {
        loop {
            if let Some(id) = *lock(&self.id) {
                return id;
            }
            self.news.notified().await;
        }
    }

    /// It has its answer, unless there is another one by now.
    fn done(&self, id: u32) {
        lock(&self.id).take_if(|now| *now == id);
    }
}

impl Previews {
    /// `paint` gets the [`handle`](crate::Seen::handle) of a display and gives a picture of it as it is now, upright and without the
    /// pointer. `None` when there is none, and always while the computer is locked. It may take its time.
    pub fn new(paint: impl Fn(&str) -> Option<Pixels> + Send + Sync + 'static) -> Arc<Self> {
        Arc::new(Self {
            paint: Box::new(paint),
            turns: Arc::default(),
        })
    }

    /// Answers one session until it is dropped.
    pub(crate) async fn serve<P: Send + Sync + 'static>(
        self: Arc<Self>,
        wish: &Wish,
        screens: &Screens,
        video: &VideoSender<P>,
        sender: &Sender,
    ) {
        let mut last: Option<Instant> = None;
        let mut stuck: Option<Instant> = None;
        loop {
            let id = wish.look().await;
            // That comes first.
            if screens.is_changing() {
                sleep(LOOKS).await;
                continue;
            }
            let is_narrow = video.line() <= NARROW_BITS;
            let own = last.map(|last| last + if is_narrow { EACH_NARROW } else { EACH });
            if let Some(own) = own.filter(|own| *own > Instant::now()) {
                sleep_until(own).await;
                continue;
            }
            let most = match (is_narrow, sender.is_relayed()) {
                (true, _) => 8_192,
                (_, true) => 16_384,
                _ => LARGEST_PREVIEW,
            };
            let made = match screens.handle(id) {
                None => None,
                Some(handle) => match self.turn(&handle) {
                    Ok(turn) => self.clone().make(turn, handle, most).await,
                    Err(Some(due)) => {
                        // Nothing hangs: the one before is done.
                        stuck = None;
                        sleep_until(due).await;
                        continue;
                    }
                    Err(None) if stuck.get_or_insert_with(Instant::now).elapsed() < STUCK => {
                        sleep(LOOKS).await;
                        continue;
                    }
                    Err(None) => None,
                },
            };
            stuck = None;
            last = Some(Instant::now());
            wish.done(id);
            let mut answer = id.to_be_bytes().to_vec();
            if let Some(made) = made {
                answer.extend_from_slice(made.data());
            }
            video.beside(|| {
                let _ = sender.send(MessageType::Preview, &answer);
            });
        }
    }

    /// When it can be this display's turn, or `None` while another picture is being made.
    fn turn(&self, handle: &str) -> Result<OwnedMutexGuard<Turns>, Option<Instant>> {
        let mut turns = self.turns.clone().try_lock_owned().map_err(|_| None)?;
        let now = Instant::now();
        turns.each.retain(|_, last| *last + SAME > now);
        let same = turns.each.get(handle).map(|last| *last + SAME);
        let any = turns.last.map(|last| last + EACH);
        if let Some(due) = same.max(any).filter(|due| *due > now) {
            return Err(Some(due));
        }
        turns.last = Some(now);
        turns.each.insert(handle.to_owned(), now);
        Ok(turns)
    }

    async fn make(
        self: Arc<Self>,
        turn: OwnedMutexGuard<Turns>,
        handle: String,
        most: usize,
    ) -> Option<PlainJpeg> {
        let made = spawn_blocking(move || {
            // Also when nobody waits for it any more.
            let _turn = turn;
            guarded(|| PlainJpeg::preview(&(self.paint)(&handle)?, most))
        });
        timeout(LATE, made).await.ok()?.ok()?
    }
}

// MARK: The viewer's side

/// A small still picture of a display.
#[derive(Clone, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct SmallPicture {
    pub width: u32,
    pub height: u32,
    /// Red, green, blue and 255 for each pixel, row by row from the top. sRGB.
    pub rgba: Vec<u8>,
}

/// The `id` in an answer, and what follows it. `None`: ignore it.
fn parts(payload: &[u8]) -> Option<(u32, &[u8])> {
    let (id, picture) = payload.split_first_chunk::<4>()?;
    let id = u32::from_be_bytes(*id);
    (id > 0).then_some((id, picture))
}

/// `None` when there is none, or it breaks the rules.
fn opened(jpeg: &[u8]) -> Option<SmallPicture> {
    let pixels = guarded(|| PlainJpeg::preview_pixels(jpeg))?;
    let (width, height) = pixels.sides();
    let rgba = pixels.rgba();
    Some(SmallPicture {
        width,
        height,
        rgba,
    })
}

/// Asks for one after the other while the choice is open.
#[derive(Default)]
pub(crate) struct Asking {
    state: Mutex<Round>,
    news: Notify,
}

#[derive(Debug, PartialEq)]
enum Step {
    Ask(u32),
    Wait(Option<Instant>),
}

#[derive(Default)]
struct Round {
    is_open: bool,
    /// How often it was opened, so that a picture from before doesn't count.
    number: u32,
    due: Vec<u32>,
    /// Asked for, and since when.
    asked: Option<(u32, Instant)>,
    /// Nothing came the last time. It asks no more until it is opened again.
    is_silent: bool,
    /// An answer is being read. The next question waits for that.
    is_reading: bool,
    /// These two also count when the choice was closed meanwhile.
    last: Option<Instant>,
    each: HashMap<u32, Instant>,
}

impl Round {
    fn show(&mut self, others: Option<Vec<u32>>) {
        match others {
            Some(_) if self.is_open => {}
            Some(others) => {
                (self.is_open, self.is_silent, self.due) = (true, false, others);
                self.number = self.number.wrapping_add(1);
            }
            None => {
                (self.is_open, self.asked) = (false, None);
                self.due.clear();
            }
        }
    }

    fn listed(&mut self, others: Vec<u32>, is_there: impl Fn(u32) -> bool) {
        if self.is_open {
            self.due = others;
            // Nobody answers for one that isn't on the list any more.
            self.asked.take_if(|(id, _)| !is_there(*id));
        }
    }

    fn next(&mut self, now: Instant) -> Step {
        if let Some((_, since)) = self.asked {
            let end = since + NO_ANSWER;
            if now < end {
                return Step::Wait(Some(end));
            }
            (self.asked, self.is_silent) = (None, true);
        }
        if self.is_reading || self.is_silent || self.due.is_empty() {
            return Step::Wait(None);
        }
        self.each.retain(|_, last| *last + SAME > now);
        let any = self.last.map_or(now, |last| last + EACH);
        let when = |id: &u32| self.each.get(id).map_or(any, |last| any.max(*last + SAME));
        // The first of those that can be asked for soonest.
        let (at, due) = match (self.due.iter().map(when).enumerate()).min_by_key(|(_, due)| *due) {
            Some(first) => first,
            None => return Step::Wait(None),
        };
        if due > now {
            return Step::Wait(Some(due));
        }
        let id = self.due.remove(at);
        self.each.insert(id, now);
        (self.last, self.asked) = (Some(now), Some((id, now)));
        Step::Ask(id)
    }

    /// The number of the round, if this one was asked for.
    fn answered(&mut self, id: u32) -> Option<u32> {
        self.asked.take_if(|(asked, _)| *asked == id)?;
        self.is_reading = true;
        Some(self.number)
    }

    /// Whether somebody still wants to see it.
    fn read(&mut self, number: u32) -> bool {
        self.is_reading = false;
        self.is_open && self.number == number
    }
}

impl Asking {
    pub fn show(&self, others: Option<Vec<u32>>) {
        lock(&self.state).show(others);
        self.news.notify_one();
    }

    pub fn listed(&self, others: Vec<u32>, list: &[Display]) {
        let is_there = |id| list.iter().any(|one| one.id == id);
        lock(&self.state).listed(others, is_there);
        self.news.notify_one();
    }

    pub async fn run(&self, sender: &Sender) -> Infallible {
        loop {
            let step = lock(&self.state).next(Instant::now());
            match step {
                Step::Ask(id) => {
                    let _ = sender.send_json(MessageType::PreviewRequest, &PreviewRequest { id });
                }
                Step::Wait(None) => self.news.notified().await,
                Step::Wait(Some(until)) => tokio::select! {
                    () = self.news.notified() => {}
                    () = sleep_until(until) => {}
                },
            }
        }
    }

    /// Reads it on another thread than the network's.
    pub fn answered(self: &Arc<Self>, payload: &[u8], events: &Arc<dyn SessionEvents>) {
        let Some((id, jpeg)) = parts(payload) else {
            return;
        };
        let Some(number) = lock(&self.state).answered(id) else {
            return;
        };
        // One that is too large is none, and isn't even copied.
        let jpeg = if jpeg.len() > LARGEST_PREVIEW {
            &[]
        } else {
            jpeg
        };
        let (own, events, jpeg) = (self.clone(), events.clone(), jpeg.to_vec());
        spawn_blocking(move || {
            let picture = opened(&jpeg);
            let is_wanted = lock(&own.state).read(number);
            if is_wanted {
                let _ = events.preview(id, picture);
            }
            own.news.notify_one();
        });
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

#[cfg(test)]
mod tests {
    use base64::{Engine, engine::general_purpose::STANDARD};
    use serde_json::{Value, json};

    use super::*;

    /// `packages/protocol/vectors/previews-v1.json`, which Swift reads too.
    #[test]
    fn small_pictures_are_read_as_everywhere() {
        let text = include_str!("../../protocol/vectors/previews-v1.json");
        let all: Value = serde_json::from_str(text).unwrap();
        let check = |group: &str, kind: &str, count, read: &dyn Fn(&str) -> Option<Value>| {
            let examples = all[group][kind].as_array().unwrap();
            assert_eq!(examples.len(), count, "{group} {kind}");
            for example in examples {
                let said = read(example["message"].as_str().unwrap());
                assert_eq!(said.as_ref(), example.get("says"), "{}", example["name"]);
            }
        };
        let request = |text: &str| Some(json!(PreviewRequest::read(text.as_bytes())?));
        check("requests", "good", 4, &request);
        check("requests", "ignored", 10, &request);
        let answer = |text: &str| {
            let payload = STANDARD.decode(text).unwrap();
            let (id, jpeg) = parts(&payload)?;
            Some(match opened(jpeg) {
                Some(SmallPicture { width, height, .. }) => {
                    json!({"id": id, "width": width, "height": height})
                }
                None => json!({ "id": id }),
            })
        };
        check("answers", "good", 7, &answer);
        check("answers", "failing", 9, &answer);
        check("answers", "ignored", 4, &answer);
    }

    /// Noise is the worst there is.
    #[test]
    fn a_picture_gets_smaller_until_it_fits() {
        let mut state = 1u32;
        let noise = (0..1920 * 1080 * 3).map(|_| {
            state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (state >> 24) as u8
        });
        let screen = Pixels::new(1920, 1080, noise.collect()).unwrap();
        for most in [32_768, 16_384, 8_192] {
            let made = PlainJpeg::preview(&screen, most).unwrap();
            let (width, height) = made.size();
            assert!(made.data().len() <= most && width <= 480 && height <= 270);
            assert!(width >= 120, "{width} for {most}");
            let opened = opened(made.data()).unwrap();
            assert_eq!((opened.width, opened.height), (width, height));
            assert_eq!(opened.rgba.len(), (width * height * 4) as usize);
        }
        assert!(PlainJpeg::preview(&screen, 500).is_none());
        // One that is small already keeps its size.
        let small = PlainJpeg::preview(&Pixels::plain([1, 2, 3]), 8_192).unwrap();
        assert_eq!(small.size(), (16, 10));
    }

    #[tokio::test(start_paused = true)]
    async fn the_viewer_asks_for_one_after_the_other() {
        let start = Instant::now();
        let at = |milliseconds| start + Duration::from_millis(milliseconds);
        let wait = |milliseconds| Step::Wait(Some(at(milliseconds)));
        let mut round = Round::default();
        round.listed(vec![2, 3], |_| true);
        assert_eq!(round.next(at(0)), Step::Wait(None), "not open");
        round.show(Some(vec![2, 3]));
        assert_eq!(round.next(at(0)), Step::Ask(2));
        assert_eq!(round.next(at(1)), wait(5000));
        assert_eq!(round.answered(3), None, "nobody asked");
        let number = round.answered(2).unwrap();
        assert_eq!(round.answered(2), None, "only one answer");
        assert_eq!(round.next(at(300)), Step::Wait(None), "still reading");
        assert!(round.read(number));
        assert_eq!(round.next(at(100)), wait(250));
        assert_eq!(round.next(at(250)), Step::Ask(3));

        // A new list asks for all once more, but not for the same one so soon.
        round.listed(vec![2, 3, 4], |_| true);
        assert_eq!(round.next(at(500)), wait(5250));
        let number = round.answered(3).unwrap();
        assert!(round.read(number));
        assert_eq!(round.next(at(500)), Step::Ask(4));
        // It went away, so nobody will answer.
        round.listed(vec![2, 3], |id| id != 4);
        assert_eq!(round.next(at(750)), wait(2000));
        assert_eq!(round.next(at(2000)), Step::Ask(2));

        // Closed while an answer is on the way or being read. Opening it again doesn't get around the limits.
        let number = round.answered(2).unwrap();
        round.show(None);
        round.show(Some(vec![2, 3]));
        assert!(!round.read(number));
        assert_eq!(round.next(at(2100)), wait(2250));
        assert_eq!(round.next(at(2250)), Step::Ask(3));
        round.show(None);
        assert_eq!(round.answered(3), None);
        assert_eq!(round.next(at(9000)), Step::Wait(None));

        // Nothing comes: no more questions, also after a new list, until it is opened again.
        round.show(Some(vec![2, 3]));
        assert_eq!(round.next(at(9000)), Step::Ask(2));
        assert_eq!(round.next(at(14_000)), Step::Wait(None));
        round.listed(vec![2, 3], |_| true);
        assert_eq!(round.next(at(14_000)), Step::Wait(None));
        round.show(None);
        round.show(Some(vec![2, 3]));
        assert_eq!(round.next(at(14_000)), Step::Ask(2));
    }

    /// With the same displays and with new ones each time.
    #[tokio::test(start_paused = true)]
    async fn lists_without_end_get_few_questions() {
        for is_new in [false, true] {
            let (start, mut round, mut count) = (Instant::now(), Round::default(), 0);
            round.show(Some(vec![1]));
            for step in 0..10_000u32 {
                let id = if is_new { step + 1 } else { 1 };
                round.listed(vec![id], |_| true);
                if let Step::Ask(id) = round.next(start + Duration::from_millis(step.into())) {
                    count += 1;
                    let number = round.answered(id).unwrap();
                    round.read(number);
                }
            }
            assert_eq!(count, if is_new { 40 } else { 5 });
            assert!(round.each.len() <= 9);
        }
    }
}
