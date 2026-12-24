use crate::{Id, Key, base64_bytes, flat::is_flat, is_key, sha256};
use serde::{Deserialize, Serialize};

const MAX_RECORD: usize = 1024;
const MAX_NAME: usize = 48;
const MAX_LOOK: usize = 24;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Platform {
    Mac,
    Windows,
    Linux,
    Ios,
    Android,
}

/// What a device says about itself. Hashes and signatures cover the exact bytes the device wrote, so keep
/// those next to it and never write a received record again.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Record {
    /// Needs a person for every signature.
    #[serde(with = "base64_bytes")]
    pub viewer_key: Key,
    /// Signs unattended. On a computer it is also the host key.
    #[serde(with = "base64_bytes")]
    pub device_key: Key,
    pub name: String,
    pub platform: Platform,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub look: Option<String>,
}

#[derive(Debug, PartialEq, Eq, thiserror::Error)]
#[error("not a valid device record")]
pub struct BadRecord;

impl Record {
    pub fn read(bytes: &[u8]) -> Result<Record, BadRecord> {
        if bytes.len() > MAX_RECORD || !is_flat(bytes) {
            return Err(BadRecord);
        }
        let record: Record = serde_json::from_slice(bytes).map_err(|_| BadRecord)?;
        let fits = record.name.chars().count() <= MAX_NAME
            && record
                .look
                .as_ref()
                .is_none_or(|look| look.chars().count() <= MAX_LOOK);
        let keys = is_key(&record.viewer_key)
            && is_key(&record.device_key)
            && record.viewer_key != record.device_key;
        if fits && keys {
            Ok(record)
        } else {
            Err(BadRecord)
        }
    }

    /// For this device's own record. Write it once and keep the bytes.
    pub fn write(&self) -> Result<Vec<u8>, BadRecord> {
        let bytes = serde_json::to_vec(self).map_err(|_| BadRecord)?;
        Record::read(&bytes)?;
        Ok(bytes)
    }

    pub fn id(&self) -> Id {
        Id::of(&self.device_key)
    }
}

impl Id {
    /// The id of the device with this device key. The same id computers advertise on the local network.
    pub fn of(device_key: &Key) -> Id {
        let mut id = [0; 16];
        id.copy_from_slice(&sha256(&[device_key])[..16]);
        Id(id)
    }
}
