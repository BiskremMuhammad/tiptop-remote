//! Wire messages. The byte values and JSON names are shared by every platform: change them only together with
//! `packages/protocol/PROTOCOL.md` and `Messages.swift`.

use serde::{Deserialize, Serialize};

use crate::{b64, pin::PinRecord};

macro_rules! message_types {
    ($($name:ident = $value:literal),+ $(,)?) => {
        #[derive(Debug, Clone, Copy, PartialEq, Eq)]
        #[repr(u8)]
        pub enum MessageType { $($name = $value),+ }

        impl MessageType {
            /// `None` for a type from a newer version, which is skipped.
            pub fn from_byte(byte: u8) -> Option<Self> {
                match byte { $($value => Some(Self::$name),)+ _ => None }
            }
        }
    };
}

message_types! {
    HostAuth = 1, PairRequest = 2, PairConfirm = 3, Unlock = 4, Accepted = 5, Denied = 6,
    PinRequest = 7, PinChallenge = 8, PinProof = 9, PinWrong = 10,
    VideoConfig = 16, VideoFrame = 17, VideoAck = 18, KeyframeRequest = 19, VideoRequest = 20,
    Pointer = 32, Button = 33, Scroll = 34, Key = 35, ReleaseAll = 36, Clipboard = 37,
    Ping = 48, Pong = 49,
}

/// `look` says what kind of computer it is, so the viewer can draw it. Only a hint.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct HostAuth {
    pub name: String,
    #[serde(with = "b64")]
    pub key: Vec<u8>,
    #[serde(with = "b64")]
    pub signature: Vec<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub look: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PairRequest {
    pub name: String,
    #[serde(with = "b64")]
    pub key: Vec<u8>,
}

/// `device_key` signs PIN requests later. `pin` keeps the owner's one PIN the same on every device.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PairConfirm {
    #[serde(with = "b64")]
    pub signature: Vec<u8>,
    #[serde(with = "b64::option", default, skip_serializing_if = "Option::is_none")]
    pub device_key: Option<Vec<u8>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pin: Option<PinRecord>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Unlock {
    #[serde(with = "b64")]
    pub key: Vec<u8>,
    #[serde(with = "b64")]
    pub signature: Vec<u8>,
    #[serde(with = "b64::option", default, skip_serializing_if = "Option::is_none")]
    pub device_key: Option<Vec<u8>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pin: Option<PinRecord>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Accepted {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pin: Option<PinRecord>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum DenialReason {
    UnknownDevice,
    PairingClosed,
    Declined,
    BadSignature,
    PinNotSet,
    PinLocked,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Denied {
    pub reason: DenialReason,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PinRequest {
    #[serde(with = "b64")]
    pub key: Vec<u8>,
    #[serde(with = "b64")]
    pub signature: Vec<u8>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PinChallenge {
    #[serde(with = "b64")]
    pub salt: Vec<u8>,
    pub rounds: i64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PinProof {
    #[serde(with = "b64")]
    pub proof: Vec<u8>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PinWrong {
    pub left: u32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoConfig {
    pub codec: String,
    pub width: u32,
    pub height: u32,
    /// VPS (only for `hevc`), SPS, PPS, without start codes.
    #[serde(with = "b64::list")]
    pub parameter_sets: Vec<Vec<u8>>,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct VideoAck {
    pub sequence: u32,
}

/// What the viewer can show, best first.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct VideoRequest {
    pub codecs: Vec<String>,
}

/// Positions are fractions of the shared display, origin top left.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Pointer {
    pub x: f64,
    pub y: f64,
}

/// `button`: 0 left, 1 right, 2 middle, then extra buttons. `modifiers`: see [`modifier`].
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Button {
    pub x: f64,
    pub y: f64,
    pub button: u8,
    pub down: bool,
    pub clicks: u32,
    pub modifiers: u8,
}

/// `precise`: pixels, else lines.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Scroll {
    pub dx: f64,
    pub dy: f64,
    pub precise: bool,
    pub modifiers: u8,
}

/// `usage` is a USB HID keyboard-page usage, so every platform means the same physical key.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Key {
    pub usage: u16,
    pub down: bool,
    pub is_repeat: bool,
    pub modifiers: u8,
}

pub mod modifier {
    pub const SHIFT: u8 = 1;
    pub const CONTROL: u8 = 2;
    pub const OPTION: u8 = 4;
    pub const COMMAND: u8 = 8;
    pub const CAPS_LOCK: u8 = 16;
    pub const FUNCTION: u8 = 32;
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Clipboard {
    pub text: String,
}

impl Clipboard {
    pub const LIMIT: usize = 1_000_000;
}
