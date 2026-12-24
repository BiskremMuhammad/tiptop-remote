use crate::{
    Hash, Id, Key, Record, Signature, base64_bytes, flat::is_flat, is_key, sha256, verify,
};
use serde::{Deserialize, Serialize};

pub const MAX_DEVICES: usize = 32;
pub const MAX_BODY: usize = 4096;

/// One signed change to the device list.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Entry {
    /// JSON, kept as the exact bytes that were signed.
    #[serde(with = "base64_bytes")]
    pub body: Vec<u8>,
    #[serde(with = "base64_bytes")]
    pub signer: Key,
    #[serde(with = "base64_bytes")]
    pub signature: Signature,
}

impl Entry {
    pub fn hash(&self) -> Hash {
        sha256(&[b"tiptop entry v1", &self.body])
    }
}

/// What the signer of an entry signs.
pub fn entry_message(body: &[u8]) -> Vec<u8> {
    [b"tiptop account v1", body].concat()
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Body {
    version: u64,
    account: String,
    sequence: u64,
    #[serde(with = "base64_bytes")]
    previous: Hash,
    time: i64,
    /// Kept as text, so an action from a newer version can be told apart from a broken entry.
    action: String,
    #[serde(
        default,
        skip_serializing_if = "Option::is_none",
        with = "base64_bytes::option"
    )]
    device: Option<Vec<u8>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    device_id: Option<String>,
    #[serde(
        default,
        skip_serializing_if = "Option::is_none",
        with = "base64_bytes::option"
    )]
    recovery_key: Option<Vec<u8>>,
}

/// A change to write. Records are the bytes their device wrote.
#[derive(Clone, Copy, Debug)]
pub enum Change<'a> {
    Start {
        record: &'a [u8],
        recovery_key: &'a Key,
    },
    Add {
        record: &'a [u8],
    },
    Remove {
        device: Id,
    },
    Recovery {
        recovery_key: &'a Key,
    },
    Recover {
        record: &'a [u8],
        recovery_key: &'a Key,
    },
}

/// Why an entry was refused. `code` is the name used in the test vectors and by the server.
#[derive(Clone, Copy, Debug, PartialEq, Eq, thiserror::Error)]
pub enum Refusal {
    #[error("the entry can't be read, or a field is missing")]
    Malformed,
    #[error("the entry is too long")]
    TooLong,
    #[error("made by a newer version")]
    Version,
    #[error("for another account")]
    Account,
    #[error("not the next entry")]
    Sequence,
    #[error("doesn't follow the last entry")]
    Previous,
    #[error("wrong signature")]
    Signature,
    #[error("an action from a newer version")]
    Action,
    #[error("the first entry, and only that one, starts the list")]
    Start,
    #[error("the signer may not do this")]
    Signer,
    #[error("not a valid device record")]
    Record,
    #[error("one of the new device's keys is already on the list")]
    KeyInUse,
    #[error("the recovery key is missing, not valid, or not a new one")]
    RecoveryKey,
    #[error("that device isn't on the list")]
    UnknownDevice,
    #[error("too many devices")]
    TooManyDevices,
}

impl Refusal {
    pub fn code(self) -> &'static str {
        match self {
            Refusal::Malformed => "malformed",
            Refusal::TooLong => "tooLong",
            Refusal::Version => "version",
            Refusal::Account => "account",
            Refusal::Sequence => "sequence",
            Refusal::Previous => "previous",
            Refusal::Signature => "signature",
            Refusal::Action => "action",
            Refusal::Start => "start",
            Refusal::Signer => "signer",
            Refusal::Record => "record",
            Refusal::KeyInUse => "keyInUse",
            Refusal::RecoveryKey => "recoveryKey",
            Refusal::UnknownDevice => "unknownDevice",
            Refusal::TooManyDevices => "tooManyDevices",
        }
    }

    /// The entry may be fine, but this version can't tell. Ask the person to update instead of warning them.
    pub fn needs_update(self) -> bool {
        matches!(self, Refusal::Version | Refusal::Action)
    }
}

/// A device on the list.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Device {
    pub id: Id,
    pub record: Record,
    /// The record as its device wrote it.
    pub bytes: Vec<u8>,
}

/// The log of one account, with every entry in it checked. It only grows: a different history is refused.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AccountLog {
    account: Id,
    entries: Vec<Entry>,
    hashes: Vec<Hash>,
    devices: Vec<Device>,
    recovery_key: Option<Key>,
}

impl AccountLog {
    pub fn new(account: Id) -> Self {
        AccountLog {
            account,
            entries: vec![],
            hashes: vec![],
            devices: vec![],
            recovery_key: None,
        }
    }

    /// Checks a whole log from its first signature. Refuses all of it if any entry is wrong.
    pub fn read(account: Id, entries: impl IntoIterator<Item = Entry>) -> Result<Self, Refusal> {
        let mut log = Self::new(account);
        entries
            .into_iter()
            .try_for_each(|entry| log.append(entry))?;
        Ok(log)
    }

    pub fn account(&self) -> Id {
        self.account
    }
    pub fn entries(&self) -> &[Entry] {
        &self.entries
    }
    /// The devices on the list now, oldest first.
    pub fn devices(&self) -> &[Device] {
        &self.devices
    }
    pub fn device(&self, id: Id) -> Option<&Device> {
        self.devices.iter().find(|device| device.id == id)
    }
    /// None only while the log is empty.
    pub fn recovery_key(&self) -> Option<&Key> {
        self.recovery_key.as_ref()
    }
    /// The hash of the last entry, or zeros when there is none: the next entry's `previous`.
    pub fn head(&self) -> Hash {
        self.hashes.last().copied().unwrap_or_default()
    }

    /// Checks the next entry and applies it. A refused entry changes nothing.
    pub fn append(&mut self, entry: Entry) -> Result<(), Refusal> {
        if entry.body.len() > MAX_BODY {
            return Err(Refusal::TooLong);
        }
        // Read on its own first, because a newer version may have other fields.
        #[derive(Deserialize)]
        struct Version {
            version: u64,
        }
        let Version { version } =
            serde_json::from_slice(&entry.body).map_err(|_| Refusal::Malformed)?;
        if version != 1 {
            return Err(Refusal::Version);
        }
        if !is_flat(&entry.body) {
            return Err(Refusal::Malformed);
        }
        let body: Body = serde_json::from_slice(&entry.body).map_err(|_| Refusal::Malformed)?;
        if body.account != self.account.to_string() {
            return Err(Refusal::Account);
        }
        if body.sequence != self.entries.len() as u64 {
            return Err(Refusal::Sequence);
        }
        if body.previous != self.head() {
            return Err(Refusal::Previous);
        }
        if !verify(&entry.signer, &entry_message(&entry.body), &entry.signature) {
            return Err(Refusal::Signature);
        }

        let by_device = self
            .devices
            .iter()
            .any(|device| device.record.viewer_key == entry.signer);
        let allow = |allowed: bool| {
            if allowed {
                Ok(())
            } else {
                Err(Refusal::Signer)
            }
        };
        let mut recovery_key = self.recovery_key;
        let devices = match (body.action.as_str(), self.entries.is_empty()) {
            ("start", true) => {
                let device = self.new_device(&body)?;
                allow(entry.signer == device.record.viewer_key)?;
                recovery_key = Some(self.new_recovery_key(&body)?);
                vec![device]
            }
            ("add", false) => {
                allow(by_device)?;
                if self.devices.len() >= MAX_DEVICES {
                    return Err(Refusal::TooManyDevices);
                }
                let mut devices = self.devices.clone();
                devices.push(self.new_device(&body)?);
                devices
            }
            ("remove", false) => {
                let id = body.device_id.as_deref().ok_or(Refusal::Malformed)?;
                let id: Id = id.parse().map_err(|_| Refusal::Malformed)?;
                let device = self.device(id);
                let by_itself =
                    device.is_some_and(|device| device.record.device_key == entry.signer);
                allow(by_device || by_itself)?;
                device.ok_or(Refusal::UnknownDevice)?;
                self.devices
                    .iter()
                    .filter(|device| device.id != id)
                    .cloned()
                    .collect()
            }
            ("recovery", false) => {
                allow(by_device)?;
                recovery_key = Some(self.new_recovery_key(&body)?);
                self.devices.clone()
            }
            ("recover", false) => {
                allow(Some(entry.signer) == self.recovery_key)?;
                recovery_key = Some(self.new_recovery_key(&body)?);
                vec![self.new_device(&body)?]
            }
            ("start" | "add" | "remove" | "recovery" | "recover", _) => return Err(Refusal::Start),
            _ => return Err(Refusal::Action),
        };

        self.devices = devices;
        self.recovery_key = recovery_key;
        self.hashes.push(entry.hash());
        self.entries.push(entry);
        Ok(())
    }

    fn new_device(&self, body: &Body) -> Result<Device, Refusal> {
        let bytes = body.device.clone().ok_or(Refusal::Malformed)?;
        let record = Record::read(&bytes).map_err(|_| Refusal::Record)?;
        for Device { record: listed, .. } in &self.devices {
            for key in [listed.viewer_key, listed.device_key] {
                if key == record.viewer_key || key == record.device_key {
                    return Err(Refusal::KeyInUse);
                }
            }
        }
        Ok(Device {
            id: record.id(),
            record,
            bytes,
        })
    }

    fn new_recovery_key(&self, body: &Body) -> Result<Key, Refusal> {
        let key = body.recovery_key.as_deref().ok_or(Refusal::RecoveryKey)?;
        let key: Key = key.try_into().map_err(|_| Refusal::RecoveryKey)?;
        if is_key(&key) && Some(key) != self.recovery_key {
            Ok(key)
        } else {
            Err(Refusal::RecoveryKey)
        }
    }

    /// The body of the next entry. Have [`entry_message`] of it signed, then [`append`](Self::append) it before
    /// sending it anywhere: that checks it the way everyone else will. `time` is milliseconds since 1970.
    pub fn write(&self, change: &Change, time: i64) -> Vec<u8> {
        write_body(
            self.account,
            self.entries.len() as u64,
            &self.head(),
            change,
            time,
        )
    }

    /// For a device that was just added: whether this log goes on from the `head` the approving device showed,
    /// and adds exactly this record after it, for good. Ask only once the person said the codes match.
    pub fn continues(&self, head: &Hash, record: &[u8]) -> bool {
        let Some(start) = self.hashes.iter().position(|hash| hash == head) else {
            return false;
        };
        let mut is_added = false;
        for entry in &self.entries[start + 1..] {
            let Ok(body) = serde_json::from_slice::<Body>(&entry.body) else {
                return false;
            };
            let adds_it = body.action == "add" && body.device.as_deref() == Some(record);
            // It was off the list again for a moment. Whoever brought it back isn't who approved it.
            if is_added && (adds_it || body.action == "recover") {
                return false;
            }
            is_added |= adds_it;
        }
        is_added && self.devices.iter().any(|device| device.bytes == record)
    }
}

/// The body of an entry on top of a log this device can't read: `recover`, from what the server says the head is.
/// Read the log afterwards and accept it only if it is valid and ends with this entry.
pub fn write_recover(
    account: Id,
    sequence: u64,
    previous: &Hash,
    record: &[u8],
    recovery_key: &Key,
    time: i64,
) -> Vec<u8> {
    write_body(
        account,
        sequence,
        previous,
        &Change::Recover {
            record,
            recovery_key,
        },
        time,
    )
}

fn write_body(account: Id, sequence: u64, previous: &Hash, change: &Change, time: i64) -> Vec<u8> {
    let (action, device, device_id, recovery_key) = match *change {
        Change::Start {
            record,
            recovery_key,
        } => ("start", Some(record), None, Some(recovery_key)),
        Change::Add { record } => ("add", Some(record), None, None),
        Change::Remove { device } => ("remove", None, Some(device), None),
        Change::Recovery { recovery_key } => ("recovery", None, None, Some(recovery_key)),
        Change::Recover {
            record,
            recovery_key,
        } => ("recover", Some(record), None, Some(recovery_key)),
    };
    let body = Body {
        version: 1,
        account: account.to_string(),
        sequence,
        previous: *previous,
        time,
        action: action.into(),
        device: device.map(Into::into),
        device_id: device_id.map(|id| id.to_string()),
        recovery_key: recovery_key.map(|key| key.to_vec()),
    };
    serde_json::to_vec(&body).expect("text and numbers always become JSON")
}
