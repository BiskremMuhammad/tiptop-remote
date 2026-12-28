//! The first picture at once, and the better encoder as soon as it works.
//!
//! A graphics card may need many seconds until its encoder delivers. Meanwhile the processor makes the pictures, in H.264. The card
//! gets ready on a thread of its own, and takes over with a whole picture. If it never does, the processor goes on.

use std::{
    sync::{
        Arc, Mutex, PoisonError,
        atomic::{AtomicBool, Ordering::Relaxed},
        mpsc::{Receiver, channel},
    },
    thread,
};

use crate::video::{Again, EncodedPicture, H264, HEVC};

/// One that fails this often in a row never works here.
const TRIES: u32 = 3;

pub(crate) trait Maker: Send + Sync + 'static {
    type Running: Running;

    /// On the processor, in H.264, for screens of this size.
    fn quick(&self, size: (u32, u32)) -> Option<Self::Running>;

    /// On the graphics card. May take long, and only returns one that delivers quickly by now. Stops early when it isn't wanted any
    /// more.
    fn card(
        &self,
        codec: &'static str,
        size: (u32, u32),
        is_wanted: &dyn Fn() -> bool,
    ) -> Option<Self::Running>;
}

/// It begins with a whole picture. Dropping it ends it.
pub(crate) trait Running: Send + 'static {
    type Picture;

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
    quick: Option<M::Running>,
    card: Option<M::Running>,
    /// The card hasn't sent anything yet, so its next one has to be a whole one.
    is_new: bool,
    starting: Option<Starting<M::Running>>,
    misses: u32,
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
        self.start();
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
            quick: None,
            card: None,
            is_new: false,
            starting: None,
            misses: 0,
            hevc_works: true,
            card_works: true,
        }
    }

    pub fn when_better(&mut self, again: Again) {
        self.again = again;
    }

    pub fn hevc_works(&self) -> bool {
        self.hevc_works
    }

    pub fn use_codec(&mut self, codec: &'static str) {
        if codec != self.codec {
            (self.codec, self.misses) = (codec, 0);
            if self.size != (0, 0) {
                self.start();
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
            self.start();
        }
        let ready = self.starting.as_ref().map(|own| own.ready.try_recv());
        if let Some(Ok(made)) = ready {
            (self.starting, self.is_new) = (None, true);
            self.card = made;
            if self.card.is_none() {
                self.missed();
            }
        }
        if let Some(card) = &mut self.card {
            let made = card.encode(picture, keyframe || self.is_new);
            // Another kind of video can't go on from the last picture.
            if let Some(made) = made.filter(|made| made.is_keyframe || !self.is_new) {
                (self.misses, self.is_new, self.quick) = (0, false, None);
                return Some(made);
            }
            self.missed();
        }
        for _ in 0..TRIES {
            let is_new = self.quick.is_none();
            if is_new {
                self.quick = self.maker.quick(size);
            }
            let made = (self.quick.as_mut())
                .and_then(|quick| quick.encode(picture, keyframe || is_new))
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

    /// The card failed. Tries it again, and at some point something easier.
    fn missed(&mut self) {
        self.misses += 1;
        if self.misses >= TRIES {
            self.misses = 0;
            if self.wanted() == Some(HEVC) {
                self.hevc_works = false;
            } else {
                self.card_works = false;
            }
        }
        self.start();
    }

    fn start(&mut self) {
        let (old, size, codec) = (self.card.take(), self.size, self.wanted());
        self.starting = None;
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
        // Without the thread the processor goes on.
        let _ = thread::Builder::new()
            .name("tiptop-card".into())
            .spawn(move || {
                let _turn = turn.lock().unwrap_or_else(PoisonError::into_inner);
                // Ending one may take long too.
                drop(old);
                let Some(codec) = codec.filter(|_| !is_over.load(Relaxed)) else {
                    return;
                };
                let made = maker.card(codec, size, &|| !is_over.load(Relaxed));
                let works = made.is_some();
                // If nobody wants it any more it ends here, still in its turn.
                if send.send(made).is_ok() && works {
                    again();
                }
            });
    }
}

#[cfg(test)]
mod tests {
    use std::{
        sync::{
            Condvar,
            atomic::{AtomicUsize, Ordering::SeqCst},
        },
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
        again: AtomicUsize,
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
    }

    impl Maker for Fake {
        type Running = FakeRunning;
        fn quick(&self, _: (u32, u32)) -> Option<FakeRunning> {
            Some(FakeRunning {
                codec: H264,
                card: None,
                has_begun: false,
            })
        }
        fn card(
            &self,
            codec: &'static str,
            size: (u32, u32),
            is_wanted: &dyn Fn() -> bool,
        ) -> Option<FakeRunning> {
            assert!(is_wanted());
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
            })
        }
    }

    impl Running for FakeRunning {
        type Picture = ();
        fn encode(&mut self, _: &(), keyframe: bool) -> Option<EncodedPicture> {
            let mut is_keyframe = !std::mem::replace(&mut self.has_begun, true) || keyframe;
            if let Some(card) = &self.card {
                if card.fails.load(SeqCst) {
                    return None;
                }
                is_keyframe &= !card.forgets_keyframes.load(SeqCst);
            }
            Some(EncodedPicture {
                is_keyframe,
                config: VideoConfig {
                    codec: self.codec.into(),
                    width: SIZE.0,
                    height: SIZE.1,
                    parameter_sets: vec![vec![1]],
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
    fn a_card_never_begins_in_the_middle() {
        let card = Arc::new(Card::default());
        card.forgets_keyframes.store(true, SeqCst);
        card.allow(1);
        let mut own = new(&card, turn());
        assert_eq!(next(&mut own, true), is(H264, true));
        until(|| card.again.load(SeqCst) == 1);
        assert_eq!(next(&mut own, false), is(H264, false));
    }

    #[test]
    fn another_size_or_codec_starts_anew() {
        let card = Arc::new(Card::default());
        let mut own = new(&card, turn());
        card.allow(1);
        assert_eq!(next(&mut own, true), is(H264, true));
        until(|| card.again.load(SeqCst) == 1);
        assert_eq!(next(&mut own, false), is(HEVC, true));
        let made = own.encode(&(), (800, 600), false).unwrap();
        assert_eq!((&*made.config.codec, made.is_keyframe), (H264, true));
        until(|| card.began() == 2);
        // This one is for the size before, so nobody gets it.
        assert_eq!(next(&mut own, false), is(H264, true));
        card.allow(1);
        until(|| card.began() == 3);
        assert_eq!(next(&mut own, false), is(H264, false));
        own.use_codec(H264);
        card.allow(2);
        until(|| card.again.load(SeqCst) == 2);
        assert_eq!(next(&mut own, false), is(H264, true));
        let tried = card.began.lock().unwrap().clone();
        let all = [(HEVC, SIZE), (HEVC, (800, 600)), (HEVC, SIZE), (H264, SIZE)];
        assert_eq!(tried, all);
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
        until(|| card.again.load(SeqCst) == 1);
        assert_eq!(next(&mut last, false), is(HEVC, true));
        assert_eq!((card.began(), card.most.load(SeqCst)), (2, 1));
    }
}
