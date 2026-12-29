use std::{
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    time::{SystemTime, UNIX_EPOCH},
};

use serde::{Deserialize, Deserializer, Serialize};
use tiptop_account::clean_name;
use tokio::sync::watch;

use crate::{
    b64,
    channel::sha256,
    error::{Error, PlatformError},
};

/// Small files the platform keeps. What is in them is Rust's business.
///
/// Encrypt them with a key bound to this device's hardware: the one named `pin` can be used to guess the PIN.
#[cfg_attr(feature = "uniffi", uniffi::export(foreign))]
pub trait Storage: Send + Sync {
    /// `None` if it was never saved. Fail if it exists but can't be read, so that nothing is quietly forgotten.
    fn load(&self, name: String) -> Result<Option<Vec<u8>>, PlatformError>;

    /// Replaces the whole file, and returns only once it is on disk: wrong PIN tries are counted this way.
    fn save(&self, name: String, bytes: Vec<u8>) -> Result<(), PlatformError>;

    /// Deletes the file. Fine if there is none.
    fn remove(&self, name: String) -> Result<(), PlatformError>;
}

/// Which system a computer runs. It only decides how the computer is drawn, never anything about trust or rights.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum HostSystem {
    Mac,
    Windows,
    Linux,
}

impl HostSystem {
    /// The one this app was built for. `None` on a phone.
    pub fn here() -> Option<Self> {
        match std::env::consts::OS {
            "macos" => Some(Self::Mac),
            "windows" => Some(Self::Windows),
            "linux" => Some(Self::Linux),
            _ => None,
        }
    }

    /// For serde. Any value but the three names counts as missing, and never spoils what stands next to it.
    pub(crate) fn read<'de, D: Deserializer<'de>>(from: D) -> Result<Option<Self>, D::Error> {
        let said = serde_json::Value::deserialize(from)?;
        Ok(match said.as_str() {
            Some("mac") => Some(Self::Mac),
            Some("windows") => Some(Self::Windows),
            Some("linux") => Some(Self::Linux),
            _ => None,
        })
    }
}

/// A device this one trusts.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct Peer {
    #[serde(with = "b64")]
    pub key: Vec<u8>,
    pub name: String,
    /// Milliseconds since 1970.
    pub added: i64,
    /// Signs this device's PIN requests. Learned when it paired or last opened with the biometric.
    #[serde(with = "b64::option", default, skip_serializing_if = "Option::is_none")]
    pub device_key: Option<Vec<u8>>,
    /// What it says it looks like, such as `laptop-pro`. Only for drawing it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub look: Option<String>,
    /// What it said last, or for a computer on the account what the account says. Only for drawing it.
    #[serde(
        default,
        deserialize_with = "HostSystem::read",
        skip_serializing_if = "Option::is_none"
    )]
    pub system: Option<HostSystem>,
    /// The account's device list vouches for it, instead of a pairing code.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub from_account: bool,
}

#[cfg_attr(feature = "uniffi", uniffi::export)]
impl Peer {
    /// Short public name for its key, advertised on the local network. Never proof of anything.
    pub fn id(&self) -> String {
        id(&self.key)
    }
}

pub(crate) fn id(key: &[u8]) -> String {
    sha256(&[key])[..16]
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect()
}

/// The devices this one trusts, by public key.
pub struct PeerStore {
    storage: Arc<dyn Storage>,
    name: &'static str,
    peers: Mutex<Vec<Peer>>,
    changed: watch::Sender<()>,
}

impl PeerStore {
    /// The computers this device may open.
    pub fn hosts(storage: Arc<dyn Storage>) -> Result<Self, Error> {
        Self::open(storage, "hosts")
    }

    /// The devices that may open this computer.
    pub fn devices(storage: Arc<dyn Storage>) -> Result<Self, Error> {
        Self::open(storage, "devices")
    }

    fn open(storage: Arc<dyn Storage>, name: &'static str) -> Result<Self, Error> {
        Ok(Self {
            peers: Mutex::new(load(&*storage, name)?.unwrap_or_default()),
            storage,
            name,
            changed: watch::Sender::new(()),
        })
    }

    pub fn all(&self) -> Vec<Peer> {
        self.lock().clone()
    }

    pub fn peer(&self, key: &[u8]) -> Option<Peer> {
        self.lock().iter().find(|peer| peer.key == key).cloned()
    }

    /// Whether this device takes over a PIN that `signer` signed. `by_hand`: see [`crate::PinStore::adopt`].
    pub(crate) fn vouches_for_pin(&self, signer: &[u8], by_hand: Option<&[u8]>) -> bool {
        let peers = self.lock();
        let is_listed = peers.iter().any(|peer| peer.from_account);
        let mut own = peers.iter().filter(|peer| peer.key == signer);
        own.any(|peer| peer.from_account || (!is_listed && by_hand == Some(signer)))
    }

    /// `name` is what the device calls itself. One that was paired by hand already keeps the name it has here: its owner may have chosen it.
    pub fn trust(
        &self,
        key: &[u8],
        name: String,
        device_key: Option<Vec<u8>>,
        look: Option<String>,
    ) -> Result<Peer, Error> {
        let added = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |time| time.as_millis() as i64);
        let mut peer = Peer {
            key: key.to_vec(),
            name,
            added,
            device_key,
            look,
            system: None,
            from_account: false,
        };
        self.update(|peers| {
            let old = peers.iter().find(|known| known.key == key);
            if let Some(old) = old.filter(|old| !old.from_account) {
                peer.name.clone_from(&old.name);
            }
            peers.retain(|known| known.key != key);
            peers.push(peer.clone());
        })?;
        Ok(peer)
    }

    pub(crate) fn learn(&self, device_key: Option<Vec<u8>>, key: &[u8]) -> Result<(), Error> {
        if device_key.is_none()
            || self
                .peer(key)
                .is_none_or(|known| known.device_key == device_key)
        {
            return Ok(());
        }
        self.update(|peers| {
            for peer in peers.iter_mut().filter(|peer| peer.key == key) {
                peer.device_key.clone_from(&device_key);
            }
        })
    }

    /// What a computer said about its system counts until it says something else, or nothing. For one on the account, the
    /// account knows. Nothing depends on it, so it is fine if this can't be saved.
    pub(crate) fn note_system(&self, key: &[u8], system: Option<HostSystem>) {
        let _ = self.update(|peers| {
            for peer in peers
                .iter_mut()
                .filter(|peer| peer.key == key && !peer.from_account)
            {
                peer.system = system;
            }
        });
    }

    /// Makes the trusted devices match the account's list. Devices paired by hand stay as they are.
    pub(crate) fn match_account(&self, mut listed: Vec<Peer>) -> Result<(), Error> {
        self.update(|peers| {
            for new in &mut listed {
                if let Some(old) = peers.iter().find(|old| old.key == new.key) {
                    new.added = old.added;
                }
            }
            peers.retain(|peer| !peer.from_account && listed.iter().all(|new| new.key != peer.key));
            peers.append(&mut listed);
        })
    }

    pub(crate) fn changes(&self) -> watch::Receiver<()> {
        self.changed.subscribe()
    }

    /// Resolves once this device isn't trusted any more.
    pub(crate) async fn removal(&self, key: &[u8]) {
        let mut changes = self.changes();
        while self.peer(key).is_some() && changes.changed().await.is_ok() {}
    }

    /// Only one that was paired by hand. Names on the account are changed there, for all devices.
    pub fn rename(&self, key: &[u8], name: &str) -> Result<(), Error> {
        let Some(name) = chosen_name(name) else {
            return Ok(());
        };
        self.update(|peers| {
            let mut peers = peers.iter_mut();
            if let Some(peer) = peers.find(|peer| peer.key == key && !peer.from_account) {
                peer.name = name;
            }
        })
    }

    /// All that were paired by hand, from both or from none. Returns whether there were any.
    pub(crate) fn remove_paired(hosts: &Self, devices: &Self) -> Result<bool, Error> {
        let (mut known_hosts, mut known_devices) = (hosts.lock(), devices.lock());
        let without = |peers: &[Peer]| -> Vec<Peer> {
            let listed = peers.iter().filter(|peer| peer.from_account);
            listed.cloned().collect()
        };
        let (next_hosts, next_devices) = (without(&known_hosts), without(&known_devices));
        // Also when nothing changes here: an earlier removal may not have been saved.
        let saved = save(&*hosts.storage, hosts.name, &next_hosts)
            .and_then(|()| save(&*devices.storage, devices.name, &next_devices));
        if let Err(error) = saved {
            // If this fails too, the next try saves both again.
            let _ = save(&*hosts.storage, hosts.name, &*known_hosts);
            return Err(error);
        }
        let had_any = *known_hosts != next_hosts || *known_devices != next_devices;
        (*known_hosts, *known_devices) = (next_hosts, next_devices);
        drop((known_hosts, known_devices));
        for store in [hosts, devices] {
            store.changed.send_replace(());
        }
        Ok(had_any)
    }

    pub fn remove(&self, key: &[u8]) -> Result<(), Error> {
        self.update(|peers| peers.retain(|peer| peer.key != key))
    }

    fn update(&self, change: impl FnOnce(&mut Vec<Peer>)) -> Result<(), Error> {
        let mut peers = self.lock();
        let mut next = peers.clone();
        change(&mut next);
        if next == *peers {
            return Ok(());
        }
        let saved = save(&*self.storage, self.name, &next);
        match saved {
            Ok(()) => *peers = next,
            // The disk may be full. Whoever was removed is out for as long as the app runs, and nothing else changes.
            Err(_) => peers.retain(|old| next.iter().any(|new| new.key == old.key)),
        }
        drop(peers);
        self.changed.send_replace(());
        saved
    }

    fn lock(&self) -> MutexGuard<'_, Vec<Peer>> {
        self.peers.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

pub(crate) fn load<T: serde::de::DeserializeOwned>(
    storage: &dyn Storage,
    name: &str,
) -> Result<Option<T>, Error> {
    let Some(bytes) = storage.load(name.into())? else {
        return Ok(None);
    };
    serde_json::from_slice(&bytes)
        .map(Some)
        .map_err(|error| Error::Platform {
            why: format!("{name} can't be read: {error}"),
        })
}

pub(crate) fn save(storage: &dyn Storage, name: &str, value: &impl Serialize) -> Result<(), Error> {
    let bytes = serde_json::to_vec(value).map_err(|error| Error::Platform {
        why: error.to_string(),
    })?;
    Ok(storage.save(name.into(), bytes)?)
}

/// Names come from the other side: keep them short and free of control characters. Same rule as `asDeviceName` in Swift.
pub(crate) fn device_name(name: &str) -> String {
    clean_name(name).unwrap_or_else(|| "Unnamed device".into())
}

/// The same for a name that a person typed. `None` when nothing is left.
pub(crate) fn chosen_name(name: &str) -> Option<String> {
    Some(device_name(name)).filter(|name| name != "Unnamed device")
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicBool, Ordering};

    use super::*;

    #[derive(Default)]
    struct Disk {
        is_full: AtomicBool,
    }

    impl Storage for Disk {
        fn load(&self, _: String) -> Result<Option<Vec<u8>>, PlatformError> {
            Ok(None)
        }
        fn save(&self, _: String, _: Vec<u8>) -> Result<(), PlatformError> {
            match self.is_full.load(Ordering::SeqCst) {
                true => Err(PlatformError::Failed { why: "full".into() }),
                false => Ok(()),
            }
        }
        fn remove(&self, _: String) -> Result<(), PlatformError> {
            Ok(())
        }
    }

    #[tokio::test]
    async fn a_removal_counts_even_when_it_cant_be_saved() {
        let disk = Arc::new(Disk::default());
        let store = PeerStore::devices(disk.clone()).unwrap();
        let listed = |key: u8, name: &str| Peer {
            key: vec![key],
            name: name.into(),
            added: 0,
            device_key: None,
            look: None,
            system: Some(HostSystem::Linux),
            from_account: true,
        };
        store
            .match_account(vec![listed(1, "Stolen"), listed(2, "Mine")])
            .unwrap();
        store.trust(&[3], "By hand".into(), None, None).unwrap();
        disk.is_full.store(true, Ordering::SeqCst);
        let gone = store.removal(&[1]);
        assert!(
            store
                .match_account(vec![listed(2, "Mine"), listed(4, "New")])
                .is_err()
        );
        gone.await;
        let keys = || {
            store
                .all()
                .into_iter()
                .map(|peer| peer.key[0])
                .collect::<Vec<_>>()
        };
        assert_eq!(keys(), [2, 3]);
        assert!(store.remove(&[3]).is_err());
        assert_eq!(keys(), [2]);
    }

    /// Keeps what was saved, and fails for one name.
    #[derive(Default)]
    struct Files {
        saved: Mutex<std::collections::HashMap<String, Vec<u8>>>,
        broken: Mutex<Option<&'static str>>,
    }

    impl Storage for Files {
        fn load(&self, name: String) -> Result<Option<Vec<u8>>, PlatformError> {
            Ok(self.saved.lock().unwrap().get(&name).cloned())
        }
        fn save(&self, name: String, data: Vec<u8>) -> Result<(), PlatformError> {
            if *self.broken.lock().unwrap() == Some(&*name) {
                return Err(PlatformError::Failed { why: "full".into() });
            }
            self.saved.lock().unwrap().insert(name, data);
            Ok(())
        }
        fn remove(&self, _: String) -> Result<(), PlatformError> {
            Ok(())
        }
    }

    #[test]
    fn all_that_were_paired_by_hand_go_or_none() {
        let files = Arc::new(Files::default());
        let open = || {
            let hosts = PeerStore::hosts(files.clone()).unwrap();
            (hosts, PeerStore::devices(files.clone()).unwrap())
        };
        let (hosts, devices) = open();
        for store in [&hosts, &devices] {
            let mine = store.trust(&[1], "Mine".into(), None, None).unwrap();
            let listed = Peer {
                from_account: true,
                ..mine
            };
            store.remove(&[1]).unwrap();
            store.match_account(vec![listed]).unwrap();
        }
        assert!(!PeerStore::remove_paired(&hosts, &devices).unwrap());
        for store in [&hosts, &devices] {
            store.trust(&[2], "By hand".into(), None, None).unwrap();
        }
        let count =
            |(hosts, devices): &(PeerStore, PeerStore)| (hosts.all().len(), devices.all().len());
        for broken in ["hosts", "devices"] {
            *files.broken.lock().unwrap() = Some(broken);
            // The second try notices it too.
            for _ in 0..2 {
                assert!(PeerStore::remove_paired(&hosts, &devices).is_err());
                assert_eq!((hosts.all().len(), devices.all().len()), (2, 2));
                assert_eq!(count(&open()), (2, 2), "the same after a restart");
            }
        }
        *files.broken.lock().unwrap() = None;
        assert!(PeerStore::remove_paired(&hosts, &devices).unwrap());
        assert_eq!((hosts.all().len(), devices.all().len()), (1, 1));
        assert_eq!(count(&open()), (1, 1));
    }

    #[test]
    fn what_a_computer_says_about_its_system_counts_until_it_says_something_else() {
        let store = PeerStore::hosts(Arc::new(Disk::default())).unwrap();
        store.trust(&[1], "By hand".into(), None, None).unwrap();
        let of = |key: u8| store.peer(&[key]).and_then(|peer| peer.system);
        for system in [Some(HostSystem::Mac), Some(HostSystem::Windows), None] {
            store.note_system(&[1], system);
            assert_eq!(of(1), system);
        }
        // Nobody gets on the list this way.
        store.note_system(&[2], Some(HostSystem::Mac));
        assert_eq!(store.all().len(), 1);
        // The account wins, also over what was there before.
        store.note_system(&[1], Some(HostSystem::Mac));
        let mut listed = store.peer(&[1]).unwrap();
        (listed.system, listed.from_account) = (Some(HostSystem::Linux), true);
        store.match_account(vec![listed]).unwrap();
        store.note_system(&[1], Some(HostSystem::Mac));
        store.note_system(&[1], None);
        assert_eq!(of(1), Some(HostSystem::Linux));
    }

    #[test]
    fn a_list_without_systems_or_with_strange_ones_still_loads() {
        let read = |more: &str| {
            let text = format!(r#"{{"key":"AQ==","name":"Air","added":0{more}}}"#);
            serde_json::from_str::<Peer>(&text).unwrap()
        };
        assert_eq!(read("").system, None);
        assert_eq!(read(r#","system":"beos""#).system, None);
        let linux = read(r#","system":"linux""#);
        assert_eq!(linux.system, Some(HostSystem::Linux));
        assert!(
            serde_json::to_string(&linux)
                .unwrap()
                .contains(r#""system":"linux""#)
        );
    }

    #[test]
    fn names_from_strangers_are_cleaned_up() {
        assert_eq!(device_name(" Studio\u{202E} Mac\n "), "Studio Mac");
        assert_eq!(device_name("\u{200B}\t "), "Unnamed device");
        assert_eq!(device_name(&"é".repeat(100)), "é".repeat(48));
    }

    #[test]
    fn ids_match_what_hosts_advertise() {
        // `printf abc | shasum -a 256`, first 16 bytes.
        let peer = Peer {
            key: b"abc".to_vec(),
            name: String::new(),
            added: 0,
            device_key: None,
            look: None,
            system: None,
            from_account: false,
        };
        assert_eq!(peer.id(), "ba7816bf8f01cfea414140de5dae2223");
    }
}
