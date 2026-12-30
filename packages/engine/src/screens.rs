//! Several displays, see "Several displays" in PROTOCOL.md. This is the side of the computer that is opened.
//!
//! The platform says which displays there are, and takes pictures of the ones that are [`wanted`](Screens::wanted). The session decides
//! which one is shown, and what input counts.

use std::{
    collections::{BTreeSet, HashMap},
    sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError},
    time::Duration,
};

use tokio::{sync::Notify, time::Instant};

use crate::{
    channel::Sender,
    message::{Button, Display, Displays, Key, MessageType, Pointer, Scroll, ShowDisplay},
    session::HostInput,
    video::VideoSender,
};

/// The whole list goes out at most this often.
const LIST_EVERY: Duration = Duration::from_secs(1);
/// A display that is gone may come back, as when its resolution changes.
const COMES_BACK: Duration = Duration::from_secs(2);
/// A display that has no picture by then can't be shown. Viewers wait for 5 seconds.
const NO_PICTURE: Duration = Duration::from_secs(4);

/// A display that is on, as the platform sees it.
#[derive(Debug, Clone, PartialEq)]
pub struct Seen {
    /// The same for the same display, also when it was away. `None`: nobody can say. It never leaves this computer.
    pub key: Option<String>,
    /// How the platform finds it now.
    pub handle: String,
    /// Where it is, in the same unit for all of them.
    pub x: i32,
    pub y: i32,
    pub width: u32,
    pub height: u32,
}

/// The platform takes pictures of this display, and gives them to [`Screens::submit`].
#[derive(Debug, Clone, PartialEq)]
pub struct Wanted {
    pub id: u32,
    pub handle: String,
    /// Another one means another wish. Then its pictures begin anew, because the first one may be the only one.
    wish: u32,
}

/// What the platform and the session both know.
pub struct Screens {
    state: Mutex<State>,
    /// For the session.
    news: Notify,
    /// For the platform.
    wishes: Condvar,
}

struct There {
    /// It is known by its key.
    is_sure: bool,
    handle: String,
    display: Display,
}

struct State {
    /// In the order of the list.
    now: Vec<There>,
    known: HashMap<String, u32>,
    last_id: u32,
    last_wish: u32,
    /// And the number of its wish.
    shown: (u32, u32),
    target: Option<(u32, u32)>,
    sent: Vec<Display>,
    sent_at: Instant,
    /// The platform hasn't looked at it yet.
    is_new: bool,
    is_over: bool,
}

impl State {
    fn list(&self) -> Vec<Display> {
        self.now.iter().map(|one| one.display).collect()
    }

    fn find(&self, id: u32) -> Option<&There> {
        self.now.iter().find(|one| one.display.id == id)
    }

    fn see(&mut self, seen: Vec<Seen>) {
        // None at all: everything stays as it was, also what pictures are taken of.
        let Some(main) = seen.first().map(|main| (main.x, main.y)) else {
            return;
        };
        let twice = |key: &String| {
            let same = seen.iter().filter(|one| one.key.as_ref() == Some(key));
            same.count() > 1
        };
        // Nobody can say which of the two is the one from before, not even when only one is left.
        for key in seen
            .iter()
            .filter_map(|one| one.key.as_ref())
            .filter(|key| twice(key))
        {
            self.known.remove(key);
        }
        let mut now: Vec<There> = Vec::new();
        for one in &seen {
            let key = one.key.as_ref().filter(|key| !twice(key));
            let known = match key {
                Some(key) => self.known.get(key).copied(),
                // Only as long as it stays.
                None => {
                    let before = self
                        .now
                        .iter()
                        .find(|old| !old.is_sure && old.handle == one.handle);
                    before.map(|old| old.display.id)
                }
            };
            let id = known.unwrap_or_else(|| {
                self.last_id += 1;
                self.last_id
            });
            if let Some(key) = key {
                self.known.insert(key.clone(), id);
            }
            now.push(There {
                is_sure: key.is_some(),
                handle: one.handle.clone(),
                display: Display {
                    id,
                    x: one.x.saturating_sub(main.0),
                    y: one.y.saturating_sub(main.1),
                    width: one.width,
                    height: one.height,
                },
            });
        }
        now[1..].sort_by_key(|one| (one.display.x, one.display.y));
        while now.len() > Displays::MOST {
            let last = now.iter().rposition(|one| one.display.id != self.shown.0);
            now.remove(last.unwrap_or(1));
        }
        self.now = now;
    }
}

impl Screens {
    /// Tells the viewer about them. `seen` begins with the main one and isn't empty. `shown`: the `handle` of the one that is shown first.
    /// Call it before the first picture, because the list goes out first.
    pub fn begin(sender: &Sender, seen: Vec<Seen>, shown: &str) -> Arc<Self> {
        let mut state = State {
            now: Vec::new(),
            known: HashMap::new(),
            last_id: 0,
            last_wish: 1,
            shown: (0, 1),
            target: None,
            sent: Vec::new(),
            sent_at: Instant::now(),
            is_new: true,
            is_over: false,
        };
        state.see(seen);
        let first = (state.now.iter()).find(|one| one.handle == shown);
        state.shown.0 = first.or(state.now.first()).map_or(0, |one| one.display.id);
        state.sent = state.list();
        let displays = state.sent.clone();
        let _ = sender.send_json(MessageType::Displays, &Displays { displays });
        Arc::new(Self {
            state: Mutex::new(state),
            news: Notify::new(),
            wishes: Condvar::new(),
        })
    }

    /// Call it about once a second with all that are on, the main one first.
    pub fn see(&self, seen: Vec<Seen>) {
        let mut state = self.lock();
        let before = state.list();
        state.see(seen);
        if state.list() != before {
            state.is_new = true;
            drop(state);
            self.news.notify_one();
        }
    }

    /// Waits until this may have changed, or for `at_most`. Two at most: the one that is shown, and the one that is to come. Only
    /// displays that are there. `None`: the session is over.
    pub fn wanted(&self, at_most: Duration) -> Option<Vec<Wanted>> {
        let state = self.lock();
        let waited = (self.wishes)
            .wait_timeout_while(state, at_most, |state| !state.is_new && !state.is_over);
        let mut state = waited.unwrap_or_else(PoisonError::into_inner).0;
        state.is_new = false;
        let both = [Some(state.shown), state.target].into_iter().flatten();
        let wanted = both.filter_map(|(id, wish)| {
            let handle = state.find(id)?.handle.clone();
            Some(Wanted { id, handle, wish })
        });
        let wanted = wanted.collect();
        (!state.is_over).then_some(wanted)
    }

    /// A picture of this one. It never blocks.
    pub fn submit<P: Send + Sync + 'static>(
        &self,
        video: &VideoSender<P>,
        from: &Wanted,
        picture: P,
    ) {
        let state = self.lock();
        let own = (from.id, from.wish);
        if own == state.shown || Some(own) == state.target {
            let waits = video.submit_from(from.id, picture);
            drop(state);
            if waits {
                self.news.notify_one();
            }
        }
    }

    /// [`wanted`](Self::wanted) says so from now on. The session does it too when it ends, but it may never have begun.
    pub fn end(&self) {
        self.lock().is_over = true;
        self.wishes.notify_all();
    }

    /// Whether another display is about to be shown.
    pub(crate) fn is_changing(&self) -> bool {
        self.lock().target.is_some()
    }

    /// How the platform finds this one now.
    pub(crate) fn handle(&self, id: u32) -> Option<String> {
        self.lock().find(id).map(|one| one.handle.clone())
    }

    /// Whether this one was on the last list that went out.
    pub(crate) fn is_listed(&self, id: u32) -> bool {
        self.lock().sent.iter().any(|one| one.id == id)
    }

    pub(crate) async fn news(&self) {
        self.news.notified().await;
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

struct Target {
    since: Instant,
    /// The host's own change, because the one that was shown is gone.
    is_own: bool,
}

/// Which display is shown, and what input counts. Belongs to the session.
pub(crate) struct Gate {
    screens: Arc<Screens>,
    sender: Sender,
    target: Option<Target>,
    /// Where clicks land.
    place: Option<Display>,
    /// Since when the one that is shown is gone, although there is another one.
    away: Option<Instant>,
    /// The chosen one couldn't be shown, so the list goes out although nothing changed.
    owes_list: bool,
    /// Where the last left or right click went, or the display that the session began with. Keys go there.
    clicked: u32,
    /// Only what was pressed here can be let go.
    held: BTreeSet<u8>,
    /// A list with only one display went out, and no whole picture since.
    is_single: bool,
    /// Typing goes on once the viewer has confirmed this picture, because all windows are on the display that is left.
    alone: Option<u32>,
    /// The host changed by itself. Clicks without a display count again once the viewer has confirmed this picture.
    own_change: Option<u32>,
}

impl Drop for Gate {
    fn drop(&mut self) {
        self.screens.end();
    }
}

impl Gate {
    pub fn new<P: Send + Sync + 'static>(
        screens: Arc<Screens>,
        sender: Sender,
        video: &VideoSender<P>,
    ) -> Self {
        let clicked = screens.lock().shown.0;
        // It may be gone before its first picture.
        video.begin_with(clicked);
        Self {
            screens,
            sender,
            target: None,
            place: None,
            away: None,
            owes_list: false,
            clicked,
            held: BTreeSet::new(),
            is_single: false,
            alone: None,
            own_change: None,
        }
    }

    pub fn screens(&self) -> Arc<Screens> {
        self.screens.clone()
    }

    /// Call it after [`Screens::news`], after a message, and when the time comes that it returns.
    pub fn look<P: Send + Sync + 'static>(
        &mut self,
        video: &VideoSender<P>,
        input: &mut dyn HostInput,
    ) -> Option<Instant> {
        let now = Instant::now();
        let screens = self.screens.clone();
        let mut state = screens.lock();
        let mut due: Vec<Instant> = Vec::new();

        let is_gone = !state.now.is_empty() && state.find(state.shown.0).is_none();
        self.away = is_gone.then(|| self.away.unwrap_or(now));
        if state.now.len() == 1 && self.alone.is_some_and(|mark| video.is_confirmed(mark)) {
            (self.alone, self.clicked) = (None, state.shown.0);
        }
        // It may have moved, or have another size. Clicks don't wait for the list.
        let place = state.find(state.shown.0).map(|one| one.display);
        if let Some(place) = place
            && self.place != Some(place)
        {
            input.shows(&place);
            self.place = Some(place);
        }

        if let (Some(target), Some((id, _))) = (&self.target, state.target) {
            let is_late = now >= target.since + NO_PICTURE;
            if is_late || state.find(id).is_none() {
                self.owes_list |= !target.is_own;
                self.give_up(&mut state, video);
            }
        }

        let list = state.list();
        let is_new = list != state.sent;
        if is_new || self.owes_list {
            let next = state.sent_at + LIST_EVERY;
            if now < next {
                due.push(next);
            } else {
                self.is_single = list.len() == 1 && (is_new || self.is_single);
                if list.len() > 1 {
                    // Another one is back, and the window that gets the keys may be there.
                    self.alone = None;
                }
                self.owes_list = false;
                (state.sent, state.sent_at) = (list.clone(), now);
                let _ =
                    (self.sender).send_json(MessageType::Displays, &Displays { displays: list });
            }
        }
        let is_told = state.sent == state.list();

        if let Some(since) = self.away
            && self.target.is_none()
        {
            let next = since + COMES_BACK;
            if now < next {
                due.push(next);
            } else if is_told {
                let main = state.now[0].display.id;
                self.aim(&mut state, video, main, true);
            }
        }

        if let (Some(target), Some((id, wish))) = (&self.target, state.target) {
            // The list goes out before a videoConfig that names something new.
            let place = state.find(id).map(|one| one.display).filter(|_| is_told);
            if let Some(place) = place
                && video.has_from(id)
            {
                // Before the picture, so that nothing stays pressed on the old display.
                input.release_all();
                self.held.clear();
                input.shows(&place);
                self.place = Some(place);
                let mark = video.switch_to(id);
                self.own_change = mark.filter(|_| target.is_own);
                self.alone = mark.filter(|_| std::mem::take(&mut self.is_single));
                (state.shown, state.target) = ((id, wish), None);
                (self.target, self.away) = (None, None);
                state.is_new = true;
                screens.wishes.notify_all();
            } else {
                due.push(target.since + NO_PICTURE);
            }
        }

        if self.is_single && self.target.is_none() && self.away.is_none() && is_told {
            (self.is_single, self.alone) = (false, Some(video.fresh()));
        }
        due.into_iter().min()
    }

    fn aim<P: Send + Sync + 'static>(
        &mut self,
        state: &mut State,
        video: &VideoSender<P>,
        id: u32,
        is_own: bool,
    ) {
        // Whoever asks for the same one over and over doesn't get more time.
        if state.target.is_some_and(|target| target.0 == id) {
            if let Some(target) = &mut self.target {
                target.is_own &= is_own;
            }
            return;
        }
        video.forget_other();
        state.last_wish = state.last_wish.wrapping_add(1);
        (state.target, state.is_new) = (Some((id, state.last_wish)), true);
        let since = Instant::now();
        self.target = Some(Target { since, is_own });
        self.screens.wishes.notify_all();
    }

    /// The old one stays.
    fn give_up<P: Send + Sync + 'static>(&mut self, state: &mut State, video: &VideoSender<P>) {
        if self.target.take().is_some() {
            video.forget_other();
            (state.target, state.is_new) = (None, true);
            self.screens.wishes.notify_all();
        }
    }

    /// What can't be read, or isn't on the last list, does nothing.
    pub fn show<P: Send + Sync + 'static>(&mut self, payload: &[u8], video: &VideoSender<P>) {
        let Some(ShowDisplay { id }) = ShowDisplay::read(payload) else {
            return;
        };
        let screens = self.screens.clone();
        let mut state = screens.lock();
        if !state.sent.iter().any(|one| one.id == id) {
            return;
        }
        if id != state.shown.0 {
            self.aim(&mut state, video, id, false);
        } else if self.target.as_ref().is_some_and(|target| !target.is_own) {
            self.give_up(&mut state, video);
        }
    }

    /// Whether something counts that belongs to a place in the picture.
    fn counts<P: Send + Sync + 'static>(
        &self,
        display: Option<u32>,
        video: &VideoSender<P>,
    ) -> bool {
        self.away.is_none()
            && match display {
                Some(display) => display == self.screens.lock().shown.0,
                None => self.own_change.is_none_or(|mark| video.is_confirmed(mark)),
            }
    }

    pub fn pointer<P: Send + Sync + 'static>(
        &self,
        pointer: Pointer,
        video: &VideoSender<P>,
        input: &mut dyn HostInput,
    ) {
        if self.counts(pointer.display, video) {
            input.pointer(pointer);
        }
    }

    pub fn scroll<P: Send + Sync + 'static>(
        &self,
        scroll: Scroll,
        video: &VideoSender<P>,
        input: &mut dyn HostInput,
    ) {
        if self.counts(scroll.display, video) {
            input.scroll(scroll);
        }
    }

    pub fn button<P: Send + Sync + 'static>(
        &mut self,
        button: Button,
        video: &VideoSender<P>,
        input: &mut dyn HostInput,
    ) {
        let counts = self.counts(button.display, video);
        if button.down {
            if counts {
                if matches!(button.button, 0 | 1) {
                    self.clicked = self.screens.lock().shown.0;
                }
                self.held.insert(button.button);
                input.button(button);
            }
        } else if self.held.remove(&button.button) {
            if counts {
                input.button(button);
            } else {
                input.let_go(button.button);
            }
        }
    }

    pub fn key(&self, key: Key, input: &mut dyn HostInput) {
        if !key.down || self.types() {
            input.key(key);
        }
    }

    /// Whether keys and text go to a window that the person may see.
    pub fn types(&self) -> bool {
        self.away.is_none() && self.clicked == self.screens.lock().shown.0
    }

    pub fn release_all(&mut self, input: &mut dyn HostInput) {
        self.held.clear();
        input.release_all();
    }
}
