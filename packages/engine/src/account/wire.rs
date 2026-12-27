//! What the server says, as JSON. The replies are in the "Server" section of `ACCOUNT.md`.

use serde::Deserialize;
use tiptop_account::{Entry, Hash, Id, Nonce, base64_bytes};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub(super) enum Standing {
    New,
    Pending,
    Active,
}

#[derive(Deserialize)]
pub(super) struct Challenge {
    #[serde(with = "base64_bytes")]
    pub nonce: Nonce,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct SignedIn {
    pub account: Id,
    pub state: Standing,
    pub token: String,
    /// Missing from an older server.
    #[serde(default)]
    pub can_start_own: bool,
}

#[derive(Deserialize)]
pub(super) struct NewToken {
    pub state: Standing,
    pub token: String,
}

#[derive(Deserialize)]
pub(super) struct Head {
    pub sequence: u64,
    #[serde(with = "base64_bytes")]
    pub previous: Hash,
}

#[derive(Deserialize)]
pub(super) struct Entries {
    pub entries: Vec<Entry>,
}

#[derive(Deserialize)]
pub(super) struct Devices {
    pub devices: Vec<Presence>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Presence {
    pub id: Id,
    pub online: bool,
    pub hosting: bool,
    pub last_seen: Option<i64>,
}

#[derive(Deserialize)]
pub(super) struct ServedProfile {
    /// 0 when there is none yet.
    pub version: i64,
    #[serde(with = "crate::b64::option", default)]
    pub body: Option<Vec<u8>>,
}

#[derive(Deserialize)]
pub(super) struct Asked {
    pub id: Id,
}

#[derive(Deserialize)]
pub(super) struct Joins {
    pub joins: Vec<Join>,
}

#[derive(Deserialize)]
pub(super) struct Join {
    pub id: Id,
    #[serde(with = "base64_bytes")]
    pub commit: Hash,
    #[serde(default)]
    pub platform: String,
    pub answer: Option<Answer>,
    pub reveal: Option<Reveal>,
    #[serde(default)]
    pub declined: bool,
}

#[derive(Clone, Deserialize)]
pub(super) struct Answer {
    #[serde(with = "base64_bytes")]
    pub nonce: Nonce,
    #[serde(with = "base64_bytes")]
    pub head: Hash,
}

#[derive(Deserialize)]
pub(super) struct Reveal {
    #[serde(with = "base64_bytes")]
    pub nonce: Nonce,
    #[serde(with = "base64_bytes")]
    pub device: Vec<u8>,
}

#[derive(Deserialize)]
pub(super) struct Hint {
    pub changed: Option<String>,
    pub call: Option<Id>,
}

/// The name comes from the browser, so it is only a suggestion.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Collected {
    pub id_token: String,
    pub name: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct SignIns {
    pub sign_ins: Vec<Way>,
}

#[derive(Deserialize)]
pub(super) struct Way {
    pub provider: String,
    #[serde(default)]
    pub made: bool,
}

#[derive(Deserialize)]
pub(super) struct Nothing {}
