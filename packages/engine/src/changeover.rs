//! The first picture at once, and the better encoder as soon as it works.
//!
//! A graphics card may need many seconds until its encoder delivers. Meanwhile the processor makes the pictures, in H.264. The card
//! gets ready on a thread of its own, and takes over with a whole picture. If it never does, the processor goes on.

use std::{
    sync::{
        Arc, Mutex, PoisonError,
        atomic::{
            AtomicBool,
            Ordering::{Relaxed, SeqCst},
        },
        mpsc::{Receiver, channel},
    },
    thread,
    time::{Duration, Instant},
};

use crate::video::{Again, EncodedPicture, H264, HEVC, MOST_BITS};

/// One that fails this often within `FORGETS` never works here.
const TRIES: u32 = 3;
const FORGETS: Duration = Duration::from_secs(60);
/// A card that needs this long for a picture may need as long for the next. So the processor goes on until the card is quick again.
const SLOW: Duration = Duration::from_millis(200);

pub(crate) trait Maker: Send + Sync + 'static {
    type Running: Running;

    /// On the processor, in H.264, for screens of this size.
    fn quick(&self, size: (u32, u32)) -> Option<Self::Running>;

    /// On the graphics card. May take long.
    fn card(&self, codec: &'static str, size: (u32, u32)) -> Option<Self::Running>;

    /// Has a card's encoder make pictures that nobody sees, until it is quick. `false` if it doesn't get there, or isn't wanted any
    /// more.
    fn warm_up(&self, running: &mut Self::Running, is_wanted: &dyn Fn() -> bool) -> bool;
}

/// It begins with a whole picture. Dropping it ends it.
pub(crate) trait Running: Send + 'static {
    type Picture;

    /// See [`Encoder::aim`](crate::video::Encoder::aim).
    fn aim(&mut self, bits_per_second: u32);
    fn adapts(&self) -> bool;

    /// `None`: it failed, and is of no use any more.
    fn encode(&mut self, picture: &Self::Picture, keyframe: bool) -> Option<EncodedPicture>;
}

pub(crate) struct Changeover<M: Maker> {
    maker: Arc<M>,
    /// Only one card's encoder starts or ends at a time in the whole app, also when somebody opens the computer again quickly.
    turn: &'static Mutex<()>,
    /// Asks for the newest picture once more, because on a still screen no other one comes.
    again: Again,
    /// What the viewer wants, if this computer can.
    codec: &'static str,
    size: (u32, u32),
    bits_per_second: u32,
    quick: Option<M::Running>,
    card: Option<M::Running>,
    /// The card hasn't sent anything yet, so its next one has to be a whole one.
    is_new: bool,
    starting: Option<Starting<M::Running>>,
    /// The one from before, until it is ended or warmed up again.
    old: Option<M::Running>,
    /// A start that waits for the last one to end, and whether it goes on with `old`. A viewer can ask for another codec as often as
    /// it likes, so there is never more than one thread for each session.
    due: Option<bool>,
    is_busy: Arc<AtomicBool>,
    slow: Duration,
    misses: u32,
    missed_last: Option<Instant>,
    hevc_works: bool,
    card_works: bool,
}

struct Starting<R> {
    ready: Receiver<Option<R>>,
    is_over: Arc<AtomicBool>,
}

impl<R> Drop for Starting<R> {
    /// Nobody waits for the thread: a start can't be interrupted.
    fn drop(&mut self) {
        self.is_over.store(true, Relaxed);
    }
}

impl<M: Maker> Drop for Changeover<M> {
    /// The card's encoder ends in its turn, before another one starts, and nobody waits for that either.
    fn drop(&mut self) {
        (self.hevc_works, self.card_works) = (false, false);
        // The last one gives up by itself.
        self.is_busy = Arc::default();
        self.start(false);
    }
}

impl<M: Maker> Changeover<M> {
    pub fn new(maker: M, codec: &'static str, turn: &'static Mutex<()>) -> Self {
        Self {
            maker: Arc::new(maker),
            turn,
            again: Arc::new(|| {}),
            codec,
            size: (0, 0),
            bits_per_second: MOST_BITS,
            quick: None,
            card: None,
            is_new: false,
            starting: None,
            old: None,
            due: None,
            is_busy: Arc::default(),
            slow: SLOW,
            misses: 0,
            missed_last: None,
            hevc_works: true,
            card_works: true,
        }
    }

    pub fn when_better(&mut self, again: Again) {
        self.again = again;
    }

    pub fn aim(&mut self, bits_per_second: u32) {
        self.bits_per_second = bits_per_second;
    }

    pub fn adapts(&self) -> bool {
        let last = self.card.as_ref().filter(|_| !self.is_new);
        last.or(self.quick.as_ref()).is_some_and(Running::adapts)
    }

    pub fn hevc_works(&self) -> bool {
        self.hevc_works
    }

    pub fn use_codec(&mut self, codec: &'static str) {
        if codec != self.codec {
            (self.codec, self.misses) = (codec, 0);
            if self.size != (0, 0) {
                self.start(false);
            }
        }
    }

    /// `None`: not even the processor can.
    pub fn encode(
        &mut self,
        picture: &<M::Running as Running>::Picture,
        size: (u32, u32),
        keyframe: bool,
    ) -> Option<EncodedPicture> {
        if size != self.size {
            (self.size, self.quick) = (size, None);
            self.start(false);
        }
        self.start_due();
        let ready = self.starting.as_ref().map(|own| own.ready.try_recv());
        if let Some(Ok(made)) = ready {
            (self.starting, self.is_new) = (None, true);
            self.card = made;
            if self.card.is_none() {
                self.missed(false);
            }
        }
        if let Some(card) = &mut self.card {
            let start = Instant::now();
            card.aim(self.bits_per_second);
            let made = card.encode(picture, keyframe || self.is_new);
            // Another kind of video can't go on from the last picture.
            if let Some(made) = made.filter(|made| made.is_keyframe || !self.is_new) {
                (self.is_new, self.quick) = (false, None);
                if start.elapsed() > self.slow {
                    self.missed(true);
                }
                return Some(made);
            }
            self.missed(false);
        }
        for _ in 0..TRIES {
            let is_new = self.quick.is_none();
            if is_new {
                self.quick = self.maker.quick(size);
            }
            let made = (self.quick.as_mut())
                .and_then(|quick| {
                    quick.aim(self.bits_per_second);
                    quick.encode(picture, keyframe || is_new)
                })
                .filter(|made| made.is_keyframe || !is_new);
            if made.is_some() {
                return made;
            }
            self.quick = None;
        }
        None
    }

    /// What the card is to make.
    fn wanted(&self) -> Option<&'static str> {
        if self.codec == HEVC && self.hevc_works {
            Some(HEVC)
        } else {
            self.card_works.then_some(H264)
        }
    }

    /// The card failed. Tries it again, and at some point something easier. `is_slow`: it did deliver, so the same one goes on.
    fn missed(&mut self, is_slow: bool) {
        let before = self.missed_last.replace(Instant::now());
        if before.is_some_and(|before| before.elapsed() > FORGETS) {
            self.misses = 0;
        }
        self.misses += 1;
        let gives_up = self.misses >= TRIES;
        if gives_up {
            self.misses = 0;
            if self.wanted() == Some(HEVC) {
                self.hevc_works = false;
            } else {
                self.card_works = false;
            }
        }
        self.start(is_slow && !gives_up);
    }

    /// `keeps`: only until the one that is there is quick again.
    fn start(&mut self, keeps: bool) {
        // One that is ready, but that no picture has taken yet, ends in its turn too.
        let ready = (self.starting.take()).and_then(|own| own.ready.try_recv().ok().flatten());
        self.old = self.card.take().or(ready).or(self.old.take());
        self.due = Some(keeps);
        self.start_due();
    }

    fn start_due(&mut self) {
        if self.is_busy.load(SeqCst) {
            return;
        }
        let Some(keeps) = self.due.take() else {
            return;
        };
        let (old, size, codec) = (self.old.take(), self.size, self.wanted());
        if old.is_none() && codec.is_none() {
            return;
        }
        let (send, ready) = channel();
        let is_over = Arc::new(AtomicBool::new(false));
        self.starting = Some(Starting {
            ready,
            is_over: is_over.clone(),
        });
        let (maker, turn, again) = (self.maker.clone(), self.turn, self.again.clone());
        let is_busy = self.is_busy.clone();
        is_busy.store(true, SeqCst);
        let work = move || {
            let tells = {
                let _turn = turn.lock().unwrap_or_else(PoisonError::into_inner);
                let is_wanted = || !is_over.load(Relaxed);
                // Ending one may take long too.
                let kept = old.filter(|_| keeps);
                let made = codec.filter(|_| is_wanted()).and_then(|codec| {
                    let mut card = kept.or_else(|| maker.card(codec, size))?;
                    maker.warm_up(&mut card, &is_wanted).then_some(card)
                });
                let works = made.is_some();
                // Before the answer, which may start the next one at once.
                is_busy.store(false, SeqCst);
                // If nobody wants it any more it ends here, still in its turn. Then another one may be due.
                let is_unwanted = send.send(made).is_err();
                is_unwanted || works
            };
            if tells {
                again();
            }
        };
        // Without the thread the processor goes on.
        let begun = thread::Builder::new()
            .name("tiptop-card".into())
            .spawn(work);
        if begun.is_err() {
            self.is_busy.store(false, SeqCst);
        }
    }
}

#[cfg(test)]
mod tests {
    use std::{
        sync::{Condvar, atomic::AtomicUsize},
        time::{Duration, Instant},
    };

    use super::*;
    use crate::message::VideoConfig;

    const SIZE: (u32, u32) = (1920, 1080);

    /// What a graphics card does, and what happened to it.
    #[derive(Default)]
    struct Card {
        /// How many starts may finish.
        starts: Mutex<usize>,
        may: Condvar,
        began: Mutex<Vec<(&'static str, (u32, u32))>>,
        busy: AtomicUsize,
        most: AtomicUsize,
        never_starts: AtomicBool,
        fails: AtomicBool,
        forgets_keyframes: AtomicBool,
        is_slow: AtomicBool,
        is_cold: AtomicBool,
        again: AtomicUsize,
        /// The threads that ended one.
        ended_on: Mutex<Vec<Option<String>>>,
    }

    impl Card {
        fn allow(&self, starts: usize) {
            *self.starts.lock().unwrap() += starts;
            self.may.notify_all();
        }
        fn began(&self) -> usize {
            self.began.lock().unwrap().len()
        }
    }

    struct Fake(Arc<Card>);

    struct FakeRunning {
        codec: &'static str,
        card: Option<Arc<Card>>,
        has_begun: bool,
        bits: u32,
    }

    impl Maker for Fake {
        type Running = FakeRunning;
        fn quick(&self, _: (u32, u32)) -> Option<FakeRunning> {
            Some(FakeRunning {
                codec: H264,
                card: None,
                has_begun: false,
                bits: 0,
            })
        }
        fn warm_up(&self, _: &mut FakeRunning, is_wanted: &dyn Fn() -> bool) -> bool {
            while self.0.is_cold.load(SeqCst) && is_wanted() {
                thread::sleep(Duration::from_millis(1));
            }
            is_wanted()
        }
        fn card(&self, codec: &'static str, size: (u32, u32)) -> Option<FakeRunning> {
            let own = &self.0;
            own.most
                .fetch_max(own.busy.fetch_add(1, SeqCst) + 1, SeqCst);
            own.began.lock().unwrap().push((codec, size));
            let starts = own.starts.lock().unwrap();
            *own.may.wait_while(starts, |starts| *starts == 0).unwrap() -= 1;
            own.busy.fetch_sub(1, SeqCst);
            (!own.never_starts.load(SeqCst)).then(|| FakeRunning {
                codec,
                card: Some(own.clone()),
                has_begun: true,
                bits: 0,
            })
        }
    }

    impl Drop for FakeRunning {
        fn drop(&mut self) {
            if let Some(card) = &self.card {
                let name = thread::current().name().map(Into::into);
                card.ended_on.lock().unwrap().push(name);
            }
        }
    }

    impl Running for FakeRunning {
        type Picture = ();
        fn aim(&mut self, bits_per_second: u32) {
            self.bits = bits_per_second;
        }
        fn adapts(&self) -> bool {
            self.bits == 7
        }
        fn encode(&mut self, _: &(), keyframe: bool) -> Option<EncodedPicture> {
            let mut is_keyframe = !std::mem::replace(&mut self.has_begun, true) || keyframe;
            if let Some(card) = &self.card {
                if card.fails.load(SeqCst) {
                    return None;
                }
                is_keyframe &= !card.forgets_keyframes.load(SeqCst);
                if card.is_slow.load(SeqCst) {
                    thread::sleep(Duration::from_millis(80));
                }
            }
            Some(EncodedPicture {
                is_keyframe,
                config: VideoConfig {
                    codec: self.codec.into(),
                    width: SIZE.0,
                    height: SIZE.1,
                    parameter_sets: vec![vec![1]],
                    display: None,
                },
                data: vec![],
            })
        }
    }

    fn turn() -> &'static Mutex<()> {
        Box::leak(Box::default())
    }

    fn new(card: &Arc<Card>, turn: &'static Mutex<()>) -> Changeover<Fake> {
        let mut own = Changeover::new(Fake(card.clone()), HEVC, turn);
        // A busy machine isn't a slow card.
        own.slow = Duration::from_secs(20);
        let told = card.clone();
        own.when_better(Arc::new(move || {
            told.again.fetch_add(1, SeqCst);
        }));
        own
    }

    /// The codec of the next picture, and whether it is a whole one.
    fn next(own: &mut Changeover<Fake>, keyframe: bool) -> (String, bool) {
        let made = own.encode(&(), SIZE, keyframe).unwrap();
        (made.config.codec, made.is_keyframe)
    }

    fn is(codec: &str, is_keyframe: bool) -> (String, bool) {
        (codec.into(), is_keyframe)
    }

    fn until(mut what: impl FnMut() -> bool) {
        let start = Instant::now();
        while !what() {
            assert!(start.elapsed() < Duration::from_secs(20), "took too long");
            thread::sleep(Duration::from_millis(1));
        }
    }

    #[test]
    fn the_first_picture_never_waits_for_the_card() {
        let card = Arc::new(Card::default());
        let mut own = new(&card, turn());
        assert_eq!(next(&mut own, true), is(H264, true));
        assert_eq!(next(&mut own, false), is(H264, false));
        until(|| card.began() == 1);
        assert_eq!(next(&mut own, false), is(H264, false));
        // Now it is ready, and says so, because the screen may be still.
        card.allow(1);
        until(|| card.again.load(SeqCst) == 1);
        assert_eq!(next(&mut own, false), is(HEVC, true));
        assert_eq!(next(&mut own, false), is(HEVC, false));
        assert_eq!(next(&mut own, true), is(HEVC, true));
        assert_eq!(*card.began.lock().unwrap(), [(HEVC, SIZE)]);
    }

    #[test]
    fn whichever_makes_the_picture_keeps_to_the_limit() {
        let card = Arc::new(Card::default());
        let mut own = new(&card, turn());
        assert!(!own.adapts());
        own.aim(7);
        assert_eq!(next(&mut own, true), is(H264, true));
        assert!(own.adapts());
        card.allow(1);
        until(|| card.again.load(SeqCst) == 1);
        assert_eq!(next(&mut own, false), is(HEVC, true));
        assert!(own.quick.is_none() && own.adapts());
        own.aim(8);
        assert_eq!(next(&mut own, false), is(HEVC, false));
        assert!(!own.adapts());
    }

    #[test]
    fn a_card_that_never_works_is_left_alone_at_some_point() {
        let card = Arc::new(Card::default());
        card.never_starts.store(true, SeqCst);
        card.allow(100);
        let mut own = new(&card, turn());
        assert_eq!(next(&mut own, true), is(H264, true));
        until(|| {
            assert_eq!(next(&mut own, false), is(H264, false));
            own.starting.is_none()
        });
        let tried = card.began.lock().unwrap().clone();
        assert_eq!(tried, [[(HEVC, SIZE); 3], [(H264, SIZE); 3]].concat());
        assert_eq!(card.again.load(SeqCst), 0);
        assert!(!own.hevc_works());
    }

    #[test]
    fn a_card_that_fails_later_hands_back_at_once() {
        let card = Arc::new(Card::default());
        let mut own = new(&card, turn());
        assert_eq!(next(&mut own, true), is(H264, true));
        card.allow(1);
        until(|| card.again.load(SeqCst) == 1);
        assert_eq!(next(&mut own, false), is(HEVC, true));
        card.fails.store(true, SeqCst);
        // The same picture, and a whole one, although nobody asked for that.
        assert_eq!(next(&mut own, false), is(H264, true));
        assert_eq!(next(&mut own, false), is(H264, false));
        until(|| card.began() == 2);
    }

    #[test]
    fn a_card_that_gets_slow_waits_until_it_is_quick_again() {
        let card = Arc::new(Card::default());
        let mut own = new(&card, turn());
        own.slow = Duration::from_millis(50);
        assert_eq!(next(&mut own, true), is(H264, true));
        card.allow(1);
        until(|| card.again.load(SeqCst) == 1);
        card.is_slow.store(true, SeqCst);
        card.is_cold.store(true, SeqCst);
        // The slow one still counts. The next ones don't wait for the card.
        assert_eq!(next(&mut own, false), is(HEVC, true));
        assert_eq!(next(&mut own, false), is(H264, true));
        assert_eq!(next(&mut own, false), is(H264, false));
        assert_eq!(card.again.load(SeqCst), 1);
        card.is_slow.store(false, SeqCst);
        card.is_cold.store(false, SeqCst);
        until(|| card.again.load(SeqCst) == 2);
        assert_eq!(next(&mut own, false), is(HEVC, true));
        // The same encoder all the time.
        assert_eq!(card.began(), 1);
        // And leaving ends the warming up.
        card.is_cold.store(true, SeqCst);
        own.missed(true);
        let turn = own.turn;
        drop(own);
        drop(turn.lock().unwrap());
    }

    #[test]
    fn a_card_never_begins_in_the_middle() {
        let card = Arc::new(Card::default());
        card.forgets_keyframes.store(true, SeqCst);
        let mut own = new(&card, turn());
        assert_eq!(next(&mut own, true), is(H264, true));
        card.allow(1);
        until(|| card.again.load(SeqCst) == 1);
        assert_eq!(next(&mut own, false), is(H264, false));
    }

    #[test]
    fn another_size_or_codec_starts_anew() {
        let card = Arc::new(Card::default());
        let mut own = new(&card, turn());
        assert_eq!(next(&mut own, true), is(H264, true));
        card.allow(1);
        until(|| card.again.load(SeqCst) == 1);
        assert_eq!(next(&mut own, false), is(HEVC, true));
        let made = own.encode(&(), (800, 600), false).unwrap();
        assert_eq!((&*made.config.codec, made.is_keyframe), (H264, true));
        until(|| card.began() == 2);
        // This one is for the size before, so nobody gets it.
        assert_eq!(next(&mut own, false), is(H264, true));
        card.allow(1);
        until(|| card.again.load(SeqCst) == 2);
        assert_eq!(next(&mut own, false), is(H264, false));
        until(|| card.began() == 3);
        own.use_codec(H264);
        card.allow(1);
        until(|| card.again.load(SeqCst) == 3);
        assert_eq!(next(&mut own, false), is(H264, false));
        card.allow(1);
        until(|| card.again.load(SeqCst) == 4);
        assert_eq!(next(&mut own, false), is(H264, true));
        let tried = card.began.lock().unwrap().clone();
        let all = [(HEVC, SIZE), (HEVC, (800, 600)), (HEVC, SIZE), (H264, SIZE)];
        assert_eq!(tried, all);
    }

    /// Or a viewer that does so all the time would fill the computer with waiting threads.
    #[test]
    fn asking_for_another_codec_again_and_again_starts_only_the_last_one() {
        let card = Arc::new(Card::default());
        let mut own = new(&card, turn());
        assert_eq!(next(&mut own, true), is(H264, true));
        until(|| card.began() == 1);
        for _ in 0..500 {
            own.use_codec(H264);
            next(&mut own, false);
            own.use_codec(HEVC);
            next(&mut own, false);
        }
        assert_eq!(card.began(), 1);
        card.allow(1);
        // Each thread that ends says so: the first one, and the one that is due then.
        until(|| card.again.load(SeqCst) == 1);
        assert_eq!(next(&mut own, false), is(H264, false));
        card.allow(1);
        until(|| card.again.load(SeqCst) == 2);
        assert_eq!(next(&mut own, false), is(HEVC, true));
        assert_eq!((card.began(), card.again.load(SeqCst)), (2, 2));
    }

    #[test]
    fn one_that_nobody_has_taken_yet_ends_on_the_thread_too() {
        let card = Arc::new(Card::default());
        let mut own = new(&card, turn());
        assert_eq!(next(&mut own, true), is(H264, true));
        card.allow(1);
        until(|| card.again.load(SeqCst) == 1);
        own.encode(&(), (800, 600), false).unwrap();
        until(|| card.began() == 2);
        card.allow(1);
        until(|| card.again.load(SeqCst) == 2);
        drop(own);
        until(|| card.ended_on.lock().unwrap().len() == 2);
        let ended_on = card.ended_on.lock().unwrap().clone();
        assert_eq!(ended_on, vec![Some("tiptop-card".to_string()); 2]);
    }

    /// Somebody leaves and opens again while the card still starts.
    #[test]
    fn leaving_waits_for_nothing_and_only_one_starts_at_a_time() {
        let (card, turn) = (Arc::new(Card::default()), turn());
        let mut first = new(&card, turn);
        assert_eq!(next(&mut first, true), is(H264, true));
        until(|| card.began() == 1);
        let start = Instant::now();
        drop(first);
        for _ in 0..5 {
            assert_eq!(next(&mut new(&card, turn), true), is(H264, true));
        }
        let mut last = new(&card, turn);
        assert_eq!(next(&mut last, true), is(H264, true));
        assert!(start.elapsed() < Duration::from_secs(5));
        assert_eq!(card.began(), 1);
        // The first one ends, those in between never begin, and the last one works.
        card.allow(2);
        until(|| card.again.load(SeqCst) == 7);
        assert_eq!(next(&mut last, false), is(HEVC, true));
        assert_eq!((card.began(), card.most.load(SeqCst)), (2, 1));
    }
}
