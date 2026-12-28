//! With Windows' software keys, because GitHub's machines have no chip. Every start is a new one: nothing is kept in memory.

use std::{cell::Cell, collections::BTreeMap, sync::Arc};

use windows::core::w;

use super::*;
use crate::{
    peers::{PeerStore, Storage},
    windows::{
        WindowsPc,
        keys::{DeviceKey, tests::SOFTWARE},
    },
};

const PHONE: [u8; 65] = [1; 65];
const TABLET: [u8; 65] = [2; 65];

/// Folders and keys of its own, gone when it is dropped.
struct Pc {
    base: PathBuf,
    keys: String,
}

impl Drop for Pc {
    fn drop(&mut self) {
        let store = Provider::open(SOFTWARE).unwrap();
        for kind in ["old", "new", "device", "viewer"] {
            if let Ok(Some(key)) = store.key(&HSTRING::from(self.key(kind))) {
                let _ = key.delete();
            }
        }
        let _ = fs::remove_dir_all(&self.base);
    }
}

impl Pc {
    fn new(test: &str) -> Self {
        let keys = format!("tiptop moving test {} {test}", std::process::id());
        let base = std::env::temp_dir().join(keys.replace(' ', "-"));
        fs::create_dir_all(&base).unwrap();
        Self { base, keys }
    }

    /// With everything that a plain copy saves.
    fn with_lists(test: &str) -> Self {
        let pc = Self::new(test);
        let plain = pc.plain();
        for (name, contents) in others() {
            plain.save(name, contents).unwrap();
        }
        for store in [PeerStore::hosts, PeerStore::devices] {
            let store = store(plain.clone()).unwrap();
            for (key, name) in [(PHONE, "Phone"), (TABLET, "Tablet")] {
                store.trust(&key, name.into(), None, None).unwrap();
            }
        }
        fs::write(pc.old().join(SETTINGS), b"{}").unwrap();
        fs::write(pc.old().join("pin.next"), b"cut short").unwrap();
        pc
    }

    fn key(&self, kind: &str) -> String {
        format!("{} {kind}", self.keys)
    }

    fn old(&self) -> PathBuf {
        self.base.join("plain")
    }

    fn new_folder(&self) -> PathBuf {
        self.base.join("home").join(FOLDER)
    }

    /// A plain copy of the app starts. It makes what is missing, as always.
    fn plain(&self) -> Arc<SealedFiles> {
        Arc::new(SealedFiles::open_in(SOFTWARE, &self.old(), &self.key("old")).unwrap())
    }

    fn start_in(
        &self,
        provider: PCWSTR,
        is_plain_open: bool,
        after: &dyn Fn(&'static str) -> Result<()>,
    ) -> Result<PathBuf> {
        Move {
            provider,
            old: &self.old(),
            old_key: &self.key("old"),
            home: &self.base.join("home"),
            new_key: &self.key("new"),
            is_plain_open: &|| Ok(is_plain_open),
            after,
        }
        .run()
    }

    fn start(&self) -> Result<PathBuf> {
        self.start_in(SOFTWARE, false, &|_| Ok(()))
    }

    /// Ends right after this step.
    fn stop_after(&self, last: &str) {
        let is_over = Cell::new(false);
        let _ = self.start_in(SOFTWARE, false, &|step| {
            assert!(!is_over.get(), "{step} after the end");
            is_over.set(step == last);
            if is_over.get() {
                Err(failed_because("stopped"))
            } else {
                Ok(())
            }
        });
        assert!(is_over.get(), "never came to: {last}");
    }

    /// What the package reads after it started.
    fn package(&self) -> Arc<SealedFiles> {
        let files = SealedFiles::open_existing(SOFTWARE, &self.new_folder(), &self.key("new"));
        Arc::new(files.unwrap())
    }

    fn is_marked(&self) -> bool {
        self.package().load(MARK.into()).unwrap() == Some(vec![1])
    }

    fn has_old_key(&self) -> bool {
        let store = Provider::open(SOFTWARE).unwrap();
        store
            .key(&HSTRING::from(self.key("old")))
            .unwrap()
            .is_some()
    }

    fn assert_complete(&self, after: &str) {
        let files = self.package();
        assert!(self.is_marked(), "no mark after: {after}");
        for (name, contents) in others() {
            assert_eq!(files.load(name).unwrap(), Some(contents), "after: {after}");
        }
        assert_eq!(devices(&files), ["Phone", "Tablet"], "after: {after}");
        assert_eq!(PeerStore::hosts(files).unwrap().all().len(), 2);
        assert_eq!(fs::read(self.new_folder().join(SETTINGS)).unwrap(), b"{}");
        assert!(!self.has_old_key());
        assert!(!self.old().join(STORAGE_KEY).exists());
        assert!(!has_lists(&self.old()).unwrap());
    }
}

fn others() -> Vec<(String, Vec<u8>)> {
    let id = "0123456789abcdef".repeat(2);
    let names = ["account", "pin", "viewer", "wallpapers"].map(String::from);
    let pictures = [
        format!("wallpaper-{id}"),
        format!("wallpaper-{id}-pictures"),
    ];
    (names.into_iter().chain(pictures))
        .map(|name| (name.clone(), format!("what is in {name}").into_bytes()))
        .collect()
}

fn devices(files: &Arc<SealedFiles>) -> Vec<String> {
    let mut names: Vec<_> = (PeerStore::devices(files.clone()).unwrap().all())
        .into_iter()
        .map(|peer| peer.name)
        .collect();
    names.sort();
    names
}

fn remove_phone(files: Arc<SealedFiles>) {
    PeerStore::devices(files).unwrap().remove(&PHONE).unwrap();
}

/// Whether it stopped with the promise that the older copy is as it was.
fn says_untouched(started: Result<PathBuf>) -> bool {
    started.unwrap_err().to_string().starts_with(UNTOUCHED)
}

/// Every file in a folder.
fn all(folder: &Path) -> BTreeMap<String, Vec<u8>> {
    let files = fs::read_dir(folder).unwrap().map(|entry| {
        let entry = entry.unwrap();
        let name = entry.file_name().into_string().unwrap();
        (name, fs::read(entry.path()).unwrap())
    });
    files.collect()
}

#[test]
fn stopped_after_any_step_nothing_is_lost() {
    for stop in 0.. {
        let pc = Pc::with_lists(&format!("steps {stop}"));
        let (count, last) = (Cell::new(0), Cell::new(None));
        let _ = pc.start_in(SOFTWARE, false, &|step| {
            assert_eq!(last.get(), None, "{step} after the end");
            count.set(count.get() + 1);
            if count.get() <= stop {
                return Ok(());
            }
            last.set(Some(step));
            Err(failed_because("stopped"))
        });
        let Some(last) = last.get() else {
            pc.assert_complete("no stop");
            assert!(stop > 20, "only {stop} steps");
            return;
        };
        pc.start().unwrap();
        pc.assert_complete(last);
        // And once more, which changes nothing.
        let before = all(&pc.new_folder());
        pc.start().unwrap();
        assert_eq!(all(&pc.new_folder()), before);
    }
}

#[test]
fn a_phone_that_a_plain_copy_removes_in_between_stays_removed() {
    for last in [
        "a list is copied",
        "the copy is compared",
        "the new folder has its name",
    ] {
        let pc = Pc::with_lists("in between");
        pc.stop_after(last);
        assert!(pc.has_old_key());
        remove_phone(pc.plain());
        pc.start().unwrap();
        assert_eq!(devices(&pc.package()), ["Tablet"], "after: {last}");
        assert!(pc.is_marked());
    }
}

#[test]
fn once_the_old_key_is_gone_the_new_folder_counts() {
    let pc = Pc::with_lists("key gone");
    pc.stop_after("the old key is gone");
    let mut before = all(&pc.new_folder());
    pc.start().unwrap();
    let mut now = all(&pc.new_folder());
    assert!(now.remove("moved.sealed").is_some() && before.remove("moved.sealed").is_none());
    assert_eq!(now, before);
    pc.assert_complete("the old key is gone");
}

/// The app tells the person that nothing in the older copy was changed, so that has to be true.
#[test]
fn the_older_copy_is_only_called_untouched_while_it_is() {
    for (last, is_untouched) in [
        ("the new folder has its name", true),
        ("the old key is gone", false),
        ("the mark is there", false),
    ] {
        let pc = Pc::with_lists("untouched");
        let before = all(&pc.old());
        let started = pc.start_in(SOFTWARE, false, &|step| {
            if step == last {
                Err(failed_because("stopped"))
            } else {
                Ok(())
            }
        });
        assert_eq!(says_untouched(started), is_untouched, "{last}");
        assert_eq!(all(&pc.old()) == before && pc.has_old_key(), is_untouched);
    }
}

#[test]
fn a_new_plain_copy_never_brings_a_removed_phone_back() {
    for starts_empty in [false, true] {
        let pc = if starts_empty {
            Pc::new("later")
        } else {
            Pc::with_lists("later")
        };
        pc.start().unwrap();
        assert!(pc.is_marked());
        if !starts_empty {
            remove_phone(pc.package());
        }
        let expected = devices(&pc.package());

        let store = PeerStore::devices(pc.plain()).unwrap();
        store.trust(&PHONE, "Phone".into(), None, None).unwrap();
        let theirs = all(&pc.old());
        for _ in 0..2 {
            pc.start().unwrap();
            assert_eq!(devices(&pc.package()), expected);
            assert_eq!(all(&pc.old()), theirs, "the plain copy's files stay");
            assert!(pc.has_old_key());
        }
    }
}

#[test]
fn a_deleted_folder_means_a_new_start() {
    let pc = Pc::with_lists("deleted");
    // An earlier try left a whole new folder. It may be older than the wish to start again.
    pc.stop_after("the new folder has its name");
    fs::remove_dir_all(pc.old()).unwrap();
    pc.start().unwrap();
    assert!(pc.is_marked() && !pc.has_old_key());
    assert!(devices(&pc.package()).is_empty());

    // Looking makes nothing.
    let pc = Pc::new("nothing");
    pc.start().unwrap();
    assert!(!pc.old().exists() && !pc.has_old_key());
    assert!(pc.is_marked());
}

#[test]
fn forgetting_the_keys_goes_on_in_the_package() {
    let pc = Pc::with_lists("forgetting");
    // Both are made the same way here. The real one needs Windows Hello.
    let key = |kind| DeviceKey::open_in(SOFTWARE, &pc.key(kind)).unwrap();
    let public = |key: DeviceKey| crate::SigningKey::public_key(&key).unwrap();
    let (device, viewer) = (public(key("device")), public(key("viewer")));
    let plain = pc.plain();
    plain
        .save(crate::windows::FORGETTING.into(), vec![1])
        .unwrap();
    // The app itself starts here, so it has to be a real one.
    plain.remove("pin".into()).unwrap();
    let store = crate::PinStore::open(plain.clone()).unwrap();
    store.set("246810").unwrap();
    let pin = plain.load("pin".into()).unwrap();

    pc.start().unwrap();
    let files = pc.package();
    assert!(pin.is_some() && files.load("pin".into()).unwrap() == pin);
    let windows = WindowsPc::with(SOFTWARE, &pc.keys, "Office".into(), files.clone()).unwrap();
    assert!(!windows.has_key());
    assert_ne!(public(key("device")), device);
    assert_ne!(public(key("viewer")), viewer);
    assert!(devices(&files).is_empty());
    assert!(PeerStore::hosts(files.clone()).unwrap().all().is_empty());
    assert_eq!(files.load(crate::windows::FORGETTING.into()).unwrap(), None);
    assert!(pc.is_marked());
}

#[test]
fn whatever_is_unclear_stops_it_and_changes_nothing() {
    let stops = |what: &str, change: &dyn Fn(&Pc), provider, is_plain_open| {
        let pc = Pc::with_lists("unclear");
        change(&pc);
        let before = all(&pc.old());
        let started = pc.start_in(provider, is_plain_open, &|_| Ok(()));
        // Without an answer from the key store nobody knows whether there is an older copy.
        assert_eq!(says_untouched(started), provider == SOFTWARE, "{what}");
        assert_eq!(all(&pc.old()), before, "{what}");
        assert!(pc.has_old_key(), "{what}");
        assert!(
            !is_there(&sealed(&pc.new_folder(), MARK)).unwrap(),
            "{what}"
        );
    };
    let damage = |pc: &Pc| {
        let file = sealed(&pc.old(), "pin");
        let mut bytes = fs::read(&file).unwrap();
        *bytes.last_mut().unwrap() ^= 1;
        fs::write(file, bytes).unwrap();
    };
    stops("a damaged file", &damage, SOFTWARE, false);
    for name in [
        "later",
        "moved",
        "wallpaper-1",
        "PIN2",
        "wallpaper-..",
        "Later.SEALED",
    ] {
        let unknown = |pc: &Pc| {
            let file = pc.old().join(name);
            let file = if name.contains(".S") {
                file
            } else {
                sealed(&pc.old(), name)
            };
            fs::copy(sealed(&pc.old(), "pin"), file).unwrap();
        };
        stops(name, &unknown, SOFTWARE, false);
    }
    let longer = |pc: &Pc| {
        let file = pc.old().join(STORAGE_KEY);
        let bytes = [fs::read(&file).unwrap(), vec![0]].concat();
        fs::write(file, bytes).unwrap();
    };
    stops("a storage key that is too long", &longer, SOFTWARE, false);
    let only_lists = |pc: &Pc| fs::remove_file(pc.old().join(STORAGE_KEY)).unwrap();
    stops(
        "lists without their storage key",
        &only_lists,
        SOFTWARE,
        false,
    );
    let nowhere = w!("Tiptop knows no such key store");
    stops("a key store that doesn't answer", &|_| {}, nowhere, false);
    stops("a plain copy that is open", &|_| {}, SOFTWARE, true);

    let pc = Pc::with_lists("held");
    let before = all(&pc.old());
    let held = hold(&pc.old().join(STORAGE_KEY)).unwrap().unwrap();
    assert!(pc.start().is_err());
    drop(held);
    assert_eq!(all(&pc.old()), before);
    pc.start().unwrap();
    pc.assert_complete("somebody held it");
}

/// Neither may lead back to old lists, or to new ones.
#[test]
fn a_mark_that_cannot_be_opened_stops_it() {
    let marked = || {
        let pc = Pc::with_lists("mark");
        pc.start().unwrap();
        // A plain copy has lists again.
        pc.plain();
        pc
    };
    let stops = |pc: Pc, what| {
        let (old, new) = (all(&pc.old()), all(&pc.new_folder()));
        assert!(!says_untouched(pc.start()), "{what}");
        assert_eq!(
            (all(&pc.old()), all(&pc.new_folder())),
            (old, new),
            "{what}"
        );
    };
    let pc = marked();
    fs::write(sealed(&pc.new_folder(), MARK), [0; 40]).unwrap();
    stops(pc, "a damaged mark");

    let pc = marked();
    fs::remove_file(pc.new_folder().join(STORAGE_KEY)).unwrap();
    stops(pc, "no storage key");

    let pc = marked();
    let store = Provider::open(SOFTWARE).unwrap();
    let key = store.key(&HSTRING::from(pc.key("new"))).unwrap();
    key.unwrap().delete().unwrap();
    stops(pc, "the new key is gone");
}

/// The tests run as a plain program.
#[test]
fn a_plain_copy_keeps_its_folder() {
    assert_eq!(package().unwrap(), None);
    let folder = std::env::temp_dir()
        .join("tiptop never made")
        .into_os_string();
    let folder = folder.into_string().unwrap();
    assert_eq!(own_folder(folder.clone()).unwrap(), folder);
    assert!(!Path::new(&folder).exists());
    // Whatever is open on this PC, Windows has to answer.
    is_plain_open("nobody").unwrap();
}

#[test]
fn only_the_apps_own_package_may_take_the_lists() {
    let own = Some(OWN_FAMILY.to_string());
    assert_eq!(only_own(own.clone()).unwrap(), own);
    assert_eq!(only_own(None).unwrap(), None);
    for other in [
        "TiptopTry_drsmqkmzvjyq0",
        "biskremer.TiptopRemote_0000000000000",
        "",
    ] {
        assert!(only_own(Some(other.into())).is_err(), "{other}");
    }
}
