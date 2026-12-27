//! The wallpapers of the computers on the list, on this device only. One that can't be read is as good as none.

use std::{
    collections::{BTreeSet, HashMap},
    sync::{Arc, Mutex, MutexGuard, PoisonError},
};

use serde::{Deserialize, Serialize};
use tokio::sync::watch;

use super::{Arrived, PlainJpeg, WallpaperNews, guarded};
use crate::{
    b64,
    error::Error,
    peers::{PeerStore, Storage, load, save},
};

/// How soon to ask again, in milliseconds: while there is no picture, and when one came. Also when that one was refused, or a
/// computer that was taken over could crash the app again and again with pictures that differ a little.
const SOON: i64 = 15 * MINUTE;
const MINUTE: i64 = 60 * 1000;
/// Sooner at first with a computer that never answered: it may only just have started.
const FIRST: [i64; 2] = [MINUTE, 5 * MINUTE];
const DAILY: i64 = 24 * 60 * 60 * 1000;

/// What the person chose, and which computers have files here.
const LIST: &str = "wallpapers";

/// Two plain JPEGs. `sign` is for the drawn bar of a computer that is drawn as a Windows PC, and for nothing else.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct KeptWallpaper {
    #[serde(with = "b64")]
    pub picture: Vec<u8>,
    #[serde(with = "b64::option", default, skip_serializing_if = "Option::is_none")]
    pub sign: Option<Vec<u8>>,
    /// Of a Windows PC. Also when that PC didn't say. Means nothing for other systems.
    pub has_light_bar: bool,
}

/// Belongs to the note with the same fingerprint.
#[derive(Serialize, Deserialize)]
struct Pictures {
    #[serde(with = "b64")]
    fingerprint: Vec<u8>,
    ours: KeptWallpaper,
}

/// Times are milliseconds since 1970.
#[derive(Default, Serialize, Deserialize)]
struct Note {
    /// The last visit, and the last one that got an answer.
    asked: Option<i64>,
    answered: Option<i64>,
    /// Visits before the first answer. Written down before each one, or an app that crashes on the way would start anew.
    #[serde(default)]
    tries: usize,
    /// Of the last picture that came. Without pictures next to it, it was refused, or the app crashed while it tried it.
    #[serde(with = "b64::option", default)]
    fingerprint: Option<Vec<u8>>,
    /// That computer has an older version, which knows nothing of wallpapers.
    is_older: bool,
    /// It was open here since the last answer, so it may show another one now.
    #[serde(default)]
    is_due: bool,
}

impl Note {
    fn answer(&mut self, now: i64, is_older: bool) {
        (self.answered, self.is_older, self.is_due) = (Some(now), is_older, false);
    }

    /// From one visit to the next while there is no picture.
    fn pause(&self) -> i64 {
        let first = (self.tries.checked_sub(1)).and_then(|number| FIRST.get(number));
        match first {
            Some(first) if self.answered.is_none() && self.fingerprint.is_none() => *first,
            _ => SOON,
        }
    }
}

/// Everything is on until somebody turns it off.
#[derive(Clone, Default, PartialEq, Serialize, Deserialize)]
struct List {
    is_off: bool,
    /// Ids.
    off: BTreeSet<String>,
    kept: BTreeSet<String>,
}

#[derive(Default)]
struct State {
    list: List,
    /// The last visits since the app started and the pauses after them, also when they couldn't be written down.
    asked: HashMap<String, (i64, i64)>,
    /// Fingerprints of the pictures that are being looked at right now. Deleting ends that too.
    trying: HashMap<String, Vec<u8>>,
}

/// Steps 4 and 5. Tests put a crash in its place.
type Remake = Box<dyn Fn(&PlainJpeg) -> Option<PlainJpeg> + Send + Sync>;

/// Slow with a new picture, so not on a thread that the network or the screen needs.
pub struct WallpaperStore {
    storage: Arc<dyn Storage>,
    hosts: Arc<PeerStore>,
    remake: Remake,
    state: Mutex<State>,
    /// Sends whenever a switch was moved.
    switched: watch::Sender<()>,
}

fn note_of(id: &str) -> String {
    format!("wallpaper-{id}")
}

fn pictures_of(id: &str) -> String {
    format!("wallpaper-{id}-pictures")
}

impl WallpaperStore {
    /// Forgets computers that aren't on the list any more, or whose wallpaper the person turned off.
    pub fn open(storage: Arc<dyn Storage>, hosts: Arc<PeerStore>) -> Self {
        Self::with(storage, hosts, Box::new(PlainJpeg::remade))
    }

    fn with(storage: Arc<dyn Storage>, hosts: Arc<PeerStore>, remake: Remake) -> Self {
        let list = match load(&*storage, LIST) {
            Ok(list) => list.unwrap_or_default(),
            // Nobody knows any more what the person turned off, so everything is. They can turn it on again.
            Err(_) => List {
                is_off: true,
                off: BTreeSet::new(),
                kept: hosts.all().iter().map(|host| host.id()).collect(),
            },
        };
        let store = Self {
            storage,
            hosts,
            remake,
            state: Mutex::new(State {
                list,
                ..State::default()
            }),
            switched: watch::Sender::new(()),
        };
        store.remove_unwanted();
        store
    }

    pub fn wallpaper(&self, id: &str) -> Option<KeptWallpaper> {
        self.kept(&self.lock(), id)
    }

    fn kept(&self, state: &State, id: &str) -> Option<KeptWallpaper> {
        let fingerprint = self.note(state, id)?.fingerprint?;
        let pictures: Pictures = load(&*self.storage, &pictures_of(id)).ok()??;
        (pictures.fingerprint == fingerprint).then_some(pictures.ours)
    }

    /// What to send along as `have`.
    pub fn fingerprint(&self, id: &str) -> Option<Vec<u8>> {
        self.note(&self.lock(), id)?.fingerprint
    }

    // MARK: The switches

    pub fn is_on(&self) -> bool {
        !self.lock().list.is_off
    }

    pub fn is_on_for(&self, id: &str) -> bool {
        !self.lock().list.off.contains(id)
    }

    /// Turned off, it counts at once and until the app ends, also if it can't be saved.
    pub fn set_on(&self, on: bool) -> Result<(), Error> {
        self.switch(|list| list.is_off = !on)
    }

    pub fn set_on_for(&self, id: &str, on: bool) -> Result<(), Error> {
        self.switch(|list| {
            if on {
                list.off.remove(id);
            } else {
                list.off.insert(id.into());
            }
        })
    }

    /// The person removed that computer. If it comes back, it starts with everything on.
    pub fn forget(&self, id: &str) -> Result<(), Error> {
        self.set_on_for(id, true)
    }

    fn switch(&self, change: impl FnOnce(&mut List)) -> Result<(), Error> {
        let saved = {
            let mut state = self.lock();
            change(&mut state.list);
            self.save_list(&state)
        };
        self.remove_unwanted();
        self.switched.send_replace(());
        saved
    }

    /// Resolves once nobody wants the wallpaper of this computer any more.
    pub(super) async fn unwanted(&self, id: &str) {
        let (mut listed, mut switched) = (self.hosts.changes(), self.switched.subscribe());
        while self.is_wanted(&self.lock(), id) {
            tokio::select! {
                Ok(()) = listed.changed() => {}
                Ok(()) = switched.changed() => {}
                else => return,
            }
        }
    }

    // MARK: Asking

    /// The computer to visit now, if any, out of those that can be reached. One after the other.
    pub fn next(&self, reachable: &[String], now: i64) -> Option<String> {
        let state = self.lock();
        // A time in the future means that the clock was wrong.
        let is_over = |time: Option<i64>, pause: i64| {
            time.is_none_or(|time| time > now || now - time >= pause)
        };
        let is_due = |id: &&String| {
            let note = self.note(&state, id).unwrap_or_default();
            let (asked, pause) = state.asked.get(*id).copied().unzip();
            self.is_wanted(&state, id)
                && is_over(asked, pause.unwrap_or(SOON))
                && is_over(note.asked, note.pause())
                && (note.fingerprint.is_none() && !note.is_older
                    || note.is_due
                    || is_over(note.answered, DAILY))
        };
        reachable.iter().find(is_due).cloned()
    }

    /// Before each visit, so that a computer that can't be reached isn't tried all the time.
    pub fn is_asking(&self, id: &str, now: i64) {
        let mut state = self.lock();
        let mut pause = SOON;
        let is_noted = self.change(&mut state, id, |note| {
            note.asked = Some(now);
            note.tries = note.tries.saturating_add(1);
            pause = note.pause();
        });
        if self.is_wanted(&state, id) {
            // Tries that can't be counted don't come sooner.
            let pause = if is_noted { pause } else { SOON };
            state.asked.insert(id.into(), (now, pause));
        }
    }

    /// This device just opened that computer, so it is due again. That waits until nothing is open any more, and is written
    /// down already now, in case the app ends before. `offers`: whether it said that it has a wallpaper to ask for.
    pub fn opened(&self, id: &str, offers: bool) {
        let mut state = self.lock();
        // Under the same lock, because a visit that just ended may still be refusing a picture.
        let Some(note) = self.note(&state, id) else {
            return;
        };
        let is_older = note.is_older && !offers;
        // One that was refused has to wait a day.
        let is_refused = note.fingerprint.is_some() && self.kept(&state, id).is_none();
        let is_due = note.is_due || !is_refused && !is_older;
        // It may have made its picture during this session, so the visit after it doesn't wait. The next one does again.
        let is_soon = is_due && !is_refused;
        if !is_soon && (is_older, is_due) == (note.is_older, note.is_due) {
            return;
        }
        let is_noted = self.change(&mut state, id, |note| {
            (note.is_older, note.is_due) = (is_older, is_due);
            if is_soon {
                note.asked = None;
            }
        });
        if is_noted && is_soon {
            state.asked.remove(id);
        }
    }

    /// What the visit brought. Returns whether the picture changed.
    pub fn take(&self, news: WallpaperNews, id: &str, now: i64) -> bool {
        let had = self.wallpaper(id).is_some();
        if let Some((_, pause)) = self.lock().asked.get_mut(id) {
            *pause = SOON;
        }
        let arrived = match news {
            WallpaperNews::Same { has_light_bar } => {
                let mut state = self.lock();
                self.change(&mut state, id, |note| {
                    note.answer(now, false);
                });
                return self.change_bar(&state, id, has_light_bar);
            }
            WallpaperNews::NotOffered => {
                self.change(&mut self.lock(), id, |note| {
                    note.answer(now, true);
                });
                return false;
            }
            WallpaperNews::Nothing | WallpaperNews::UnknownHere => {
                let mut state = self.lock();
                let is_noted = self.change(&mut state, id, |note| {
                    note.answer(now, false);
                    // One that was refused stays refused.
                    if had {
                        note.fingerprint = None;
                    }
                });
                if is_noted || !had {
                    let _ = self.storage.remove(pictures_of(id));
                } else {
                    // Without its picture, the old note would say that it was refused.
                    self.delete_files(id);
                }
                return had;
            }
            WallpaperNews::Picture(arrived) => arrived,
        };

        let fingerprint = arrived.fingerprint.clone();
        {
            let mut state = self.lock();
            // Written down before anything looks at it. If the app crashes on the way, this is what stays: known, and without
            // a picture.
            let is_noted = self.change(&mut state, id, |note| {
                note.answer(now, false);
                note.fingerprint = Some(fingerprint.clone());
            });
            if !is_noted {
                return false;
            }
            // Doesn't belong to the new note, so it is as good as gone even if this fails.
            let _ = self.storage.remove(pictures_of(id));
            state.trying.insert(id.into(), fingerprint.clone());
        }
        let Some(ours) = self.remade(arrived) else {
            self.lock().trying.remove(id);
            return had;
        };
        self.keep(ours, fingerprint, id) || had
    }

    /// One bad picture takes the other one along.
    fn remade(&self, arrived: Arrived) -> Option<KeptWallpaper> {
        let has_light_bar = arrived.has_light_bar;
        // However it fails, the picture is refused.
        guarded(|| {
            let (picture, sign) = arrived.opened()?;
            let ours = |theirs: &PlainJpeg| Some((self.remake)(theirs)?.data().to_vec());
            Some(KeptWallpaper {
                picture: ours(&picture)?,
                sign: match &sign {
                    Some(sign) => Some(ours(sign)?),
                    None => None,
                },
                has_light_bar,
            })
        })
    }

    fn keep(&self, ours: KeptWallpaper, fingerprint: Vec<u8>, id: &str) -> bool {
        let mut state = self.lock();
        // The computer may have been removed or turned off meanwhile.
        if !self.is_wanted(&state, id) || state.trying.get(id) != Some(&fingerprint) {
            return false;
        }
        state.trying.remove(id);
        let pictures = Pictures { fingerprint, ours };
        let is_saved = save(&*self.storage, &pictures_of(id), &pictures).is_ok();
        if !is_saved {
            // The disk may be full. The note would say that the picture was refused, and it is a good one.
            self.delete_files(id);
        }
        is_saved
    }

    /// The picture stays as it is. Writes it again only when the bar is another one. Returns whether it did.
    fn change_bar(&self, state: &State, id: &str, has_light_bar: bool) -> bool {
        // Next to a picture that was refused there is no bar either.
        let kept = self.kept(state, id);
        let Some(mut ours) = kept.filter(|kept| kept.has_light_bar != has_light_bar) else {
            return false;
        };
        let Some(fingerprint) = self.note(state, id).and_then(|note| note.fingerprint) else {
            return false;
        };
        ours.has_light_bar = has_light_bar;
        // If it can't be saved, the old one stays until the next visit.
        save(
            &*self.storage,
            &pictures_of(id),
            &Pictures { fingerprint, ours },
        )
        .is_ok()
    }

    // MARK: Deleting

    /// When this device was removed from the account or signed out. The switches stay.
    pub fn remove_all(&self) {
        let mut state = self.lock();
        let kept = state.list.kept.clone();
        self.delete(&mut state, kept);
    }

    /// Whenever the list of computers or the switches change. Change those first: then nothing can come back in between.
    pub fn remove_unwanted(&self) {
        let mut state = self.lock();
        let kept = state.list.kept.iter();
        let unwanted = kept.filter(|id| !self.is_wanted(&state, id)).cloned();
        let unwanted = unwanted.collect();
        self.delete(&mut state, unwanted);
    }

    fn delete(&self, state: &mut State, ids: BTreeSet<String>) {
        if ids.is_empty() {
            return;
        }
        for id in ids {
            state.asked.remove(&id);
            state.trying.remove(&id);
            // What couldn't be deleted is tried again at the next start.
            if self.delete_files(&id) {
                state.list.kept.remove(&id);
            }
        }
        let _ = self.save_list(state);
    }

    fn delete_files(&self, id: &str) -> bool {
        let files = [pictures_of(id), note_of(id)];
        files.map(|name| self.storage.remove(name).is_ok()) == [true; 2]
    }

    // MARK: Files

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Ids are ours, made from the computer's key.
    fn is_wanted(&self, state: &State, id: &str) -> bool {
        !state.list.is_off
            && !state.list.off.contains(id)
            && self.hosts.all().iter().any(|host| host.id() == id)
    }

    fn save_list(&self, state: &State) -> Result<(), Error> {
        save(&*self.storage, LIST, &state.list)
    }

    fn note(&self, state: &State, id: &str) -> Option<Note> {
        if !self.is_wanted(state, id) {
            return None;
        }
        load(&*self.storage, &note_of(id)).ok()?
    }

    /// Nothing is written for a computer that isn't on the list, or is turned off. False when nothing was saved.
    fn change(&self, state: &mut State, id: &str, change: impl FnOnce(&mut Note)) -> bool {
        if !self.is_wanted(state, id) {
            return false;
        }
        // On the list first: a file that isn't on it would never be deleted.
        if state.list.kept.insert(id.into()) && self.save_list(state).is_err() {
            state.list.kept.remove(id);
            return false;
        }
        let mut note = self.note(state, id).unwrap_or_default();
        change(&mut note);
        save(&*self.storage, &note_of(id), &note).is_ok()
    }
}

#[cfg(test)]
mod tests {
    use std::sync::{
        OnceLock,
        atomic::{AtomicBool, Ordering},
    };

    use super::*;
    use crate::{
        channel::sha256,
        error::PlatformError,
        wallpaper::{FILLED, WallpaperFile, jpeg::tests::*},
    };

    #[derive(Default)]
    struct Disk {
        files: Mutex<HashMap<String, Vec<u8>>>,
        is_full: AtomicBool,
    }

    impl Disk {
        fn names(&self) -> Vec<String> {
            let mut names: Vec<_> = self.files.lock().unwrap().keys().cloned().collect();
            names.retain(|name| name != "hosts" && name != LIST);
            names.sort();
            names
        }
        fn copy(&self) -> Arc<Self> {
            Arc::new(Self {
                files: Mutex::new(self.files.lock().unwrap().clone()),
                is_full: AtomicBool::new(false),
            })
        }
    }

    impl Storage for Disk {
        fn load(&self, name: String) -> Result<Option<Vec<u8>>, PlatformError> {
            let bytes = self.files.lock().unwrap().get(&name).cloned();
            match bytes {
                Some(bytes) if bytes == b"unreadable" => Err(PlatformError::Failed {
                    why: "damaged".into(),
                }),
                bytes => Ok(bytes),
            }
        }
        fn save(&self, name: String, bytes: Vec<u8>) -> Result<(), PlatformError> {
            if self.is_full.load(Ordering::SeqCst) {
                return Err(PlatformError::Failed { why: "full".into() });
            }
            self.files.lock().unwrap().insert(name, bytes);
            Ok(())
        }
        fn remove(&self, name: String) -> Result<(), PlatformError> {
            self.files.lock().unwrap().remove(&name);
            Ok(())
        }
    }

    const START: i64 = 1_800_000_000_000;

    struct Phone {
        disk: Arc<Disk>,
        hosts: Arc<PeerStore>,
        studio: String,
        air: String,
    }

    impl Phone {
        fn new() -> Self {
            let disk = Arc::new(Disk::default());
            let hosts = Arc::new(PeerStore::hosts(disk.clone()).unwrap());
            let add = |key: u8| {
                let host = hosts.trust(&[key; 65], "Studio".into(), None, None);
                host.unwrap().id()
            };
            let (studio, air) = (add(1), add(2));
            Self {
                disk,
                hosts,
                studio,
                air,
            }
        }

        fn store(&self) -> WallpaperStore {
            WallpaperStore::open(self.disk.clone(), self.hosts.clone())
        }

        fn store_with(
            &self,
            remake: impl Fn(&PlainJpeg) -> Option<PlainJpeg> + Send + Sync + 'static,
        ) -> WallpaperStore {
            WallpaperStore::with(self.disk.clone(), self.hosts.clone(), Box::new(remake))
        }

        fn files_of(&self, ids: &[&String]) -> Vec<String> {
            let mut names: Vec<_> = (ids.iter())
                .flat_map(|id| [note_of(id), pictures_of(id)])
                .collect();
            names.sort();
            names
        }
    }

    fn picture(width: u32) -> PlainJpeg {
        PlainJpeg::from_pixels(painted(width, 40)).unwrap()
    }

    fn arrived(file: Vec<u8>, sign: Option<usize>) -> WallpaperNews {
        let (fingerprint, size) = (sha256(&[&file]).to_vec(), file.len());
        let mut bytes = file;
        bytes.resize(size.next_multiple_of(FILLED), 0);
        WallpaperNews::Picture(Arrived {
            fingerprint,
            size,
            sign,
            has_light_bar: sign.is_none(),
            bytes,
        })
    }

    /// The same picture, with a light bar and with a dark one.
    const SAME: WallpaperNews = WallpaperNews::Same {
        has_light_bar: true,
    };
    const DARK: WallpaperNews = WallpaperNews::Same {
        has_light_bar: false,
    };

    fn good() -> WallpaperNews {
        arrived(picture(60).data().to_vec(), None)
    }

    fn fingerprint(picture: &PlainJpeg) -> Option<Vec<u8>> {
        Some(WallpaperFile::new(picture).fingerprint().to_vec())
    }

    #[test]
    fn a_picture_is_kept_only_as_we_made_it() {
        let (phone, ours, theirs) = (Phone::new(), picture(20), picture(60));
        let made = ours.clone();
        let store = phone.store_with(move |_| Some(made.clone()));
        assert!(store.take(good(), &phone.studio, START));
        let kept = store.wallpaper(&phone.studio).unwrap();
        assert_eq!(kept.picture, ours.data());
        assert_eq!(store.fingerprint(&phone.studio), fingerprint(&theirs));
        assert_eq!(phone.disk.names(), phone.files_of(&[&phone.studio]));
        let again = phone.store().wallpaper(&phone.studio);
        assert_eq!(again, Some(kept), "also after a restart");
        assert!(store.wallpaper(&phone.air).is_none());
        // What was made of it is another file than what arrived.
        phone.store().take(good(), &phone.studio, START);
        let kept = phone.store().wallpaper(&phone.studio).unwrap();
        assert_ne!(kept.picture, theirs.data());
    }

    /// Steps 1 and 2, with the examples that every platform has. One bad picture also takes the old one away.
    #[test]
    fn bad_pictures_are_remembered_and_good_ones_kept() {
        let (phone, vectors) = (Phone::new(), vectors());
        let (store, id) = (phone.store(), &phone.studio);
        let refused = (vectors.refused.iter().map(|example| (example, None)))
            .chain((vectors.refused_signs.iter()).map(|example| (example, example.sign)));
        for (example, sign) in refused.filter(|example| !example.0.file().is_empty()) {
            assert!(store.take(good(), id, START), "{}", example.name);
            let bad = arrived(example.file(), sign.map(|sign| sign as usize));
            assert!(store.take(bad, id, START), "{}", example.name);
            assert!(store.wallpaper(id).is_none(), "{}", example.name);
            let expected = sha256(&[&example.file()]).to_vec();
            assert_eq!(store.fingerprint(id), Some(expected), "{}", example.name);
        }
        for example in &vectors.good_signs {
            let sign = example.sign.map(|sign| sign as usize);
            let news = arrived(example.file(), sign);
            let WallpaperNews::Picture(file) = &news else {
                unreachable!()
            };
            assert_eq!(Some(file.fingerprint.clone()), example.fingerprint());
            assert!(store.take(news, id, START), "{}", example.name);
            let kept = store.wallpaper(id).unwrap();
            assert!(!kept.has_light_bar);
            let size = |data: Vec<u8>| PlainJpeg::new(data).map(|file| file.size());
            assert_eq!(size(kept.picture), example.width.zip(example.height));
            assert_eq!(size(kept.sign.unwrap()), Some((96, 96)));
        }
        store.take(good(), id, START);
        let kept = store.wallpaper(id).unwrap();
        assert!(kept.sign.is_none() && kept.has_light_bar);

        // Step 1: something hidden in the filling, or another fingerprint.
        let WallpaperNews::Picture(right) = good() else {
            unreachable!()
        };
        let mut hidden = right.clone();
        *hidden.bytes.last_mut().unwrap() = 1;
        let mut other = right.clone();
        other.fingerprint[0] ^= 1;
        let (long, short) = (right.bytes.len() + 1, right.size - 1);
        let sized = |size| Arrived {
            size,
            ..right.clone()
        };
        for bad in [hidden, other, sized(long), sized(short)] {
            assert!(bad.opened().is_none());
        }
        assert!(right.opened().is_some());
    }

    /// The app dies inside the decoder. What is on the disk at that moment is all the next start has.
    #[test]
    fn a_picture_that_crashed_the_app_is_never_tried_again() {
        let (phone, bad) = (Phone::new(), picture(61));
        phone.store().take(good(), &phone.studio, START);
        let afterwards: Arc<OnceLock<Arc<Disk>>> = Arc::default();
        let (disk, crash) = (phone.disk.clone(), afterwards.clone());
        let store = phone.store_with(move |_| {
            let _ = crash.set(disk.copy());
            None
        });
        store.take(arrived(bad.data().to_vec(), None), &phone.studio, START);
        let disk = afterwards.get().unwrap().clone();
        let next = WallpaperStore::open(disk, phone.hosts.clone());
        // So the other computer says that it is the same, and sends nothing.
        assert_eq!(next.fingerprint(&phone.studio), fingerprint(&bad));
        assert!(next.wallpaper(&phone.studio).is_none());
        assert!(!next.take(DARK, &phone.studio, START));
        assert!(next.wallpaper(&phone.studio).is_none());
    }

    #[test]
    fn the_bar_changes_without_a_new_picture() {
        let phone = Phone::new();
        let id = &phone.studio;
        let made = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let count = made.clone();
        let store = phone.store_with(move |theirs| {
            count.fetch_add(1, Ordering::SeqCst);
            Some(theirs.clone())
        });
        // Nothing to paint a bar under yet.
        assert!(!store.take(DARK, id, START) && store.wallpaper(id).is_none());
        store.take(good(), id, START);
        let first = store.wallpaper(id).unwrap();
        assert!(first.has_light_bar);
        let on_disk = || phone.disk.files.lock().unwrap()[&pictures_of(id)].clone();
        let before = on_disk();
        assert!(!store.take(SAME, id, START), "nothing changed");
        // An old file would have been written over with the same bytes, so look whether it was touched at all.
        phone.disk.files.lock().unwrap().insert(pictures_of(id), {
            let mut marked = before.clone();
            marked.push(b' ');
            marked
        });
        assert!(!store.take(SAME, id, START));
        assert!(on_disk().ends_with(b" "), "written for nothing");

        assert!(store.take(DARK, id, START));
        for store in [&store, &phone.store()] {
            let kept = store.wallpaper(id).unwrap();
            assert!(!kept.has_light_bar && kept.picture == first.picture);
        }
        assert!(!store.take(DARK, id, START));
        assert!(store.take(SAME, id, START) && store.wallpaper(id).unwrap() == first);
        // A full disk: the old one stays, and nothing is lost.
        phone.disk.is_full.store(true, Ordering::SeqCst);
        assert!(!store.take(DARK, id, START));
        assert_eq!(store.wallpaper(id).as_ref(), Some(&first));
        assert_eq!(made.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn it_is_deleted_when_it_has_to_be() {
        let phone = Phone::new();
        let (store, studio, air) = (phone.store(), &phone.studio, &phone.air);
        let fill = || {
            for id in [studio, air] {
                store.take(good(), id, START);
            }
        };
        for news in [WallpaperNews::Nothing, WallpaperNews::UnknownHere] {
            fill();
            assert!(store.take(news, studio, START));
            assert!(store.wallpaper(studio).is_none() && store.fingerprint(studio).is_none());
            assert!(store.wallpaper(air).is_some());
        }
        fill();
        for news in [WallpaperNews::NotOffered, SAME] {
            assert!(!store.take(news, studio, START) && store.wallpaper(studio).is_some());
        }
        phone.hosts.remove(&[1; 65]).unwrap();
        assert!(
            store.wallpaper(studio).is_none(),
            "also before it is deleted"
        );
        store.remove_unwanted();
        assert_eq!(phone.disk.names(), phone.files_of(&[air]));
        // Nothing for a computer that isn't on the list.
        assert!(!store.take(good(), studio, START));
        assert_eq!(phone.disk.names(), phone.files_of(&[air]));
        // A start does the same.
        phone.hosts.remove(&[2; 65]).unwrap();
        phone.store();
        assert!(phone.disk.names().is_empty());
        phone
            .hosts
            .trust(&[2; 65], "Air".into(), None, None)
            .unwrap();
        store.take(good(), air, START);
        store.remove_all();
        assert!(phone.disk.names().is_empty() && store.wallpaper(air).is_none());
    }

    #[test]
    fn turned_off_nothing_is_kept_shown_or_asked_for() {
        let phone = Phone::new();
        let (store, studio, air) = (phone.store(), &phone.studio, &phone.air);
        for everything in [true, false] {
            let switch = |on| match everything {
                true => store.set_on(on),
                false => store.set_on_for(studio, on),
            };
            for id in [studio, air] {
                store.take(good(), id, START);
            }
            switch(false).unwrap();
            assert_eq!(
                (store.is_on(), store.is_on_for(studio)),
                (!everything, everything)
            );
            let left = if everything { vec![] } else { vec![air] };
            assert_eq!(phone.disk.names(), phone.files_of(&left));
            for store in [&store, &phone.store()] {
                assert!(store.wallpaper(studio).is_none());
                assert_eq!(store.next(std::slice::from_ref(studio), START), None);
                assert!(!store.take(good(), studio, START));
            }
            assert_eq!(phone.disk.names(), phone.files_of(&left));
            switch(true).unwrap();
            // Turned on again, it asks at once.
            assert_eq!(
                store.next(std::slice::from_ref(studio), START).as_ref(),
                Some(studio)
            );
        }
        // A full disk: off all the same.
        phone.disk.is_full.store(true, Ordering::SeqCst);
        assert!(store.set_on(false).is_err() && !store.is_on());
        phone.disk.is_full.store(false, Ordering::SeqCst);
        store.set_on(true).unwrap();
        store.set_on_for(studio, false).unwrap();
        store.forget(studio).unwrap();
        assert!(store.is_on_for(studio), "if it comes back, it starts new");
        // Nobody knows any more what was turned off.
        store.take(good(), studio, START);
        let list = b"unreadable".to_vec();
        phone.disk.save(LIST.into(), list).unwrap();
        assert!(!phone.store().is_on());
        assert!(phone.disk.names().is_empty());
    }

    /// Removed, or turned off, while the picture is being decoded.
    #[test]
    fn a_picture_that_comes_too_late_is_not_kept() {
        let phone = Phone::new();
        let hosts = phone.hosts.clone();
        let store = phone.store_with(move |file| {
            hosts.remove(&[1; 65]).unwrap();
            file.remade()
        });
        assert!(!store.take(good(), &phone.studio, START));
        store.remove_unwanted();
        assert!(phone.disk.names().is_empty());

        // Off and on again meanwhile.
        let own: Arc<OnceLock<Arc<WallpaperStore>>> = Arc::default();
        let (later, id) = (own.clone(), phone.air.clone());
        let store = Arc::new(phone.store_with(move |file| {
            for on in [false, true] {
                later.get().unwrap().set_on_for(&id, on).unwrap();
            }
            file.remade()
        }));
        assert!(own.set(store.clone()).is_ok());
        assert!(!store.take(good(), &phone.air, START));
        assert!(phone.disk.names().is_empty());
    }

    /// The disk is full exactly while the picture is being decoded.
    #[test]
    fn a_good_picture_that_cannot_be_saved_is_not_refused() {
        let phone = Phone::new();
        let disk = phone.disk.clone();
        let store = phone.store_with(move |file| {
            disk.is_full.store(true, Ordering::SeqCst);
            file.remade()
        });
        let ids = [phone.studio.clone()];
        store.is_asking(&phone.studio, START);
        assert!(!store.take(good(), &phone.studio, START));
        assert!(store.fingerprint(&phone.studio).is_none() && phone.disk.names().is_empty());
        assert_eq!(store.next(&ids, START + SOON - 1), None, "not all the time");
        assert!(store.next(&ids, START + SOON).is_some());
        // Already full when it comes: what was there before stays.
        phone.disk.is_full.store(false, Ordering::SeqCst);
        let store = phone.store();
        store.take(good(), &phone.studio, START);
        phone.disk.is_full.store(true, Ordering::SeqCst);
        let other = arrived(picture(61).data().to_vec(), None);
        assert!(!store.take(other, &phone.studio, START));
        assert_eq!(store.fingerprint(&phone.studio), fingerprint(&picture(60)));
        assert!(store.wallpaper(&phone.studio).is_some());
    }

    /// Pictures that differ a little and all crash the app: one a day.
    #[test]
    fn after_a_refused_picture_it_waits_a_day_and_nothing_makes_it_forget() {
        let phone = Phone::new();
        let (store, id) = (phone.store_with(|_| None), &phone.studio);
        let ids = [id.clone()];
        store.is_asking(id, START);
        store.take(good(), id, START);
        assert_eq!(store.next(&ids, START + DAILY - 1), None);
        assert!(store.next(&ids, START + DAILY).is_some());
        use WallpaperNews::{NotOffered, Nothing, UnknownHere};
        for news in [Nothing, UnknownHere, DARK, NotOffered] {
            store.take(news, id, START);
            assert_eq!(store.fingerprint(id), fingerprint(&picture(60)));
            assert!(store.wallpaper(id).is_none());
            assert_eq!(store.next(&ids, START + DAILY - 1), None);
        }
    }

    #[test]
    fn a_newer_version_is_noticed_when_the_computer_is_opened() {
        let phone = Phone::new();
        let (store, id) = (phone.store(), &phone.studio);
        let is_due = |after: i64| {
            let next = store.next(std::slice::from_ref(id), START + after);
            next.is_some()
        };
        store.is_asking(id, START);
        store.take(WallpaperNews::NotOffered, id, START);
        store.opened(id, false);
        assert!(!is_due(DAILY - 1), "still the older one");
        store.opened(id, true);
        assert!(is_due(1));
        // A refused picture still waits.
        let store = phone.store_with(|_| None);
        store.take(good(), id, START);
        store.take(WallpaperNews::NotOffered, id, START);
        store.opened(id, true);
        assert_eq!(
            store.next(std::slice::from_ref(id), START + DAILY - 1),
            None
        );
        // Nothing is written for a computer that nobody asked yet.
        store.opened(&phone.air, true);
        assert!(!phone.disk.names().contains(&note_of(&phone.air)));
    }

    #[test]
    fn after_a_session_it_is_due_once() {
        let phone = Phone::new();
        let id = &phone.studio;
        let is_due = |store: &WallpaperStore, after: i64| {
            let next = store.next(std::slice::from_ref(id), START + after);
            next.is_some()
        };
        for news in [SAME, good(), WallpaperNews::NotOffered] {
            let store = phone.store();
            store.is_asking(id, START);
            store.take(good(), id, START);
            assert!(!is_due(&store, DAILY - 1));
            store.opened(id, true);
            // At once, also when it was asked a moment ago, and when the app ended meanwhile.
            for store in [&store, &phone.store()] {
                assert!(is_due(store, 1));
            }
            // It couldn't be reached: it stays due, and waits as always.
            store.is_asking(id, START + SOON);
            assert!(!is_due(&store, 2 * SOON - 1) && is_due(&store, 2 * SOON));
            store.is_asking(id, START + 2 * SOON);
            store.take(news, id, START + 2 * SOON);
            assert!(!is_due(&store, 2 * SOON + DAILY - 1), "once is enough");
        }
        // It had none to show, and may have one now.
        let store = phone.store();
        store.is_asking(id, START);
        store.take(WallpaperNews::Nothing, id, START);
        assert!(!is_due(&store, SOON - 1));
        store.opened(id, true);
        assert!(is_due(&store, 1));
        store.is_asking(id, START + 1);
        store.take(WallpaperNews::Nothing, id, START + 1);
        assert!(!is_due(&store, SOON) && is_due(&store, SOON + 1));
        // It has an older version now, and says so.
        store.take(WallpaperNews::NotOffered, id, START);
        store.opened(id, false);
        assert!(!is_due(&store, DAILY - 1));

        // One that was refused: no session makes it sooner, or a computer that was taken over could send the next one.
        let store = phone.store_with(|_| None);
        store.take(good(), id, START);
        for offers in [true, false] {
            store.opened(id, offers);
            assert!(!is_due(&store, DAILY - 1) && is_due(&store, DAILY));
        }
        // Also when it was due before that one came.
        phone.store().take(good(), id, START);
        store.opened(id, true);
        store.take(good(), id, START);
        assert!(!is_due(&store, DAILY - 1));
    }

    /// A visit that just ended refuses its picture at the same moment.
    #[test]
    fn a_picture_refused_while_the_computer_is_opened_waits_a_day() {
        /// Stops for a moment whenever somebody has just read the pictures.
        struct Slow(Arc<Disk>, AtomicBool, std::sync::mpsc::SyncSender<()>);
        impl Storage for Slow {
            fn load(&self, name: String) -> Result<Option<Vec<u8>>, PlatformError> {
                let is_first = name.ends_with("-pictures") && self.1.swap(false, Ordering::SeqCst);
                let bytes = self.0.load(name);
                if is_first {
                    self.2.send(()).unwrap();
                    std::thread::sleep(std::time::Duration::from_millis(300));
                }
                bytes
            }
            fn save(&self, name: String, bytes: Vec<u8>) -> Result<(), PlatformError> {
                self.0.save(name, bytes)
            }
            fn remove(&self, name: String) -> Result<(), PlatformError> {
                self.0.remove(name)
            }
        }
        let phone = Phone::new();
        let id = &phone.studio;
        phone.store().take(good(), id, START);
        let (send, reading) = std::sync::mpsc::sync_channel(1);
        let slow = Arc::new(Slow(phone.disk.clone(), AtomicBool::new(false), send));
        let store = WallpaperStore::with(slow.clone(), phone.hosts.clone(), Box::new(|_| None));
        slow.1.store(true, Ordering::SeqCst);
        std::thread::scope(|scope| {
            scope.spawn(|| store.opened(id, true));
            reading.recv().unwrap();
            store.take(good(), id, START);
        });
        assert!(store.wallpaper(id).is_none());
        assert_eq!(
            store.next(std::slice::from_ref(id), START + DAILY - 1),
            None
        );
    }

    /// Notes of the version before don't say whether it is due.
    #[test]
    fn older_notes_are_still_read() {
        let phone = Phone::new();
        let note = format!(r#"{{"asked":{START},"answered":{START},"is_older":true}}"#);
        let name = note_of(&phone.studio);
        phone.disk.save(name, note.into_bytes()).unwrap();
        let next = |after: i64| {
            let ids = [phone.studio.clone()];
            phone.store().next(&ids, START + after)
        };
        assert!(next(DAILY - 1).is_none() && next(DAILY).is_some());
    }

    /// Not a crash of the app, but the decoder gives up in the middle.
    #[test]
    fn a_picture_that_the_decoder_fails_on_is_refused() {
        let phone = Phone::new();
        let store = phone.store_with(|_| panic!("a mistake in the decoder"));
        let id = &phone.studio;
        phone.store().take(good(), id, START);
        let bad = arrived(picture(61).data().to_vec(), None);
        assert!(store.take(bad, id, START), "the old one is gone");
        assert!(store.wallpaper(id).is_none());
        assert_eq!(store.fingerprint(id), fingerprint(&picture(61)));
        assert_eq!(
            store.next(std::slice::from_ref(id), START + DAILY - 1),
            None
        );
    }

    #[test]
    fn when_to_ask_again() {
        let phone = Phone::new();
        let (store, studio, air) = (phone.store(), &phone.studio, &phone.air);
        let all = ["nobody".into(), studio.clone(), air.clone()];
        let next = |after: i64| store.next(&all, START + after);
        assert_eq!(next(0).as_ref(), Some(studio));
        assert_eq!(store.next(&[], START), None);
        store.is_asking(studio, START);
        assert_eq!(next(0).as_ref(), Some(air), "one after the other");
        store.is_asking(air, START);
        store.take(good(), air, START);
        // One that never answered: after 1 minute, then 5, then every 15. The other one has a picture.
        let mut last = 0;
        for pause in [MINUTE, 5 * MINUTE, SOON, SOON] {
            assert_eq!(next(last + pause - 1), None);
            assert_eq!(next(last + pause).as_ref(), Some(studio));
            let again = phone.store();
            let next = |after: i64| again.next(&all, START + after);
            assert_eq!(next(last + pause - 1), None, "also after a restart");
            assert_eq!(next(last + pause).as_ref(), Some(studio));
            last += pause;
            store.is_asking(studio, START + last);
        }
        // Moving a switch starts anew.
        store.set_on_for(studio, false).unwrap();
        store.set_on_for(studio, true).unwrap();
        assert_eq!(next(last).as_ref(), Some(studio));
        store.is_asking(studio, START + last);
        assert_eq!(next(last + MINUTE - 1), None);
        assert_eq!(next(last + MINUTE).as_ref(), Some(studio));
        // There is none to show: that is an answer, so no more quick tries.
        store.take(WallpaperNews::Nothing, studio, START + last);
        for store in [&store, &phone.store()] {
            assert_eq!(store.next(&all, START + last + SOON - 1), None);
            let next = store.next(&all, START + last + SOON);
            assert_eq!(next.as_ref(), Some(studio), "no picture yet");
        }
        // An older version: that is an answer too.
        store.is_asking(studio, START + SOON);
        store.take(WallpaperNews::NotOffered, studio, START + SOON);
        assert_eq!(next(DAILY - 1), None);
        assert_eq!(next(DAILY).as_ref(), Some(air));
        // It couldn't be reached: soon again, not only tomorrow.
        store.is_asking(air, START + DAILY);
        let only = [air.clone()];
        let next = |after: i64| store.next(&only, START + after).is_some();
        assert!(!next(DAILY + SOON - 1) && next(DAILY + SOON));
        store.take(SAME, air, START + DAILY + SOON);
        assert!(!next(DAILY + 2 * SOON));
        assert!(next(-2 * DAILY), "the clock was wrong");
    }
}
