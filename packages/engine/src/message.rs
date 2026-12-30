//! Wire messages. The byte values and JSON names are shared by every platform: change them only together with
//! `packages/protocol/PROTOCOL.md` and `Messages.swift`.

use serde::{Deserialize, Serialize, de::DeserializeOwned};

use crate::{
    b64,
    peers::HostSystem,
    pin::{self, PinRecord},
};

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

impl MessageType {
    pub fn is_about_files(self) -> bool {
        (Self::FilesCopied as u8..=Self::FileStop as u8).contains(&(self as u8))
    }
}

message_types! {
    HostAuth = 1, PairRequest = 2, PairConfirm = 3, Unlock = 4, Accepted = 5, Denied = 6,
    PinRequest = 7, PinChallenge = 8, PinProof = 9, PinWrong = 10,
    VideoConfig = 16, VideoFrame = 17, VideoAck = 18, KeyframeRequest = 19, VideoRequest = 20,
    NoPicture = 21, Displays = 22, ShowDisplay = 23, PreviewRequest = 24, Preview = 25,
    Pointer = 32, Button = 33, Scroll = 34, Key = 35, ReleaseAll = 36, Clipboard = 37,
    Text = 38,
    Ping = 48, Pong = 49,
    FilesCopied = 64, FileRequest = 65, FileOffer = 66, FileAck = 67, FileData = 68, FileStop = 69,
    // Only on a visit, see "Wallpaper" in PROTOCOL.md. Never in an opened connection.
    WallpaperRequest = 80, Wallpaper = 81, WallpaperData = 82, WallpaperAck = 83,
}

/// `look` says what kind of computer it is, so the viewer can draw it. Only a hint. `wallpaper`: it answers visits.
/// `system`: also only for drawing.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct HostAuth {
    pub name: String,
    #[serde(with = "b64")]
    pub key: Vec<u8>,
    #[serde(with = "b64")]
    pub signature: Vec<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub look: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub wallpaper: Option<bool>,
    #[serde(
        default,
        deserialize_with = "HostSystem::read",
        skip_serializing_if = "Option::is_none"
    )]
    pub system: Option<HostSystem>,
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
    #[serde(
        default,
        deserialize_with = "pin::read",
        skip_serializing_if = "Option::is_none"
    )]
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
    #[serde(
        default,
        deserialize_with = "pin::read",
        skip_serializing_if = "Option::is_none"
    )]
    pub pin: Option<PinRecord>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Accepted {
    #[serde(
        default,
        deserialize_with = "pin::read",
        skip_serializing_if = "Option::is_none"
    )]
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

/// `key` is the viewer key, but the device key signs. `have`: fingerprint of the wallpaper it has from this computer.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct WallpaperRequest {
    #[serde(with = "b64")]
    pub key: Vec<u8>,
    #[serde(with = "b64")]
    pub signature: Vec<u8>,
    #[serde(with = "b64::option", default, skip_serializing_if = "Option::is_none")]
    pub have: Option<Vec<u8>>,
}

/// No `fingerprint`: there is none to show. No `size` next to one: it is the one you have. `sign` and `light_bar` mean something
/// only for a Windows PC. No `light_bar`: it is light.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WallpaperAnswer {
    #[serde(with = "b64::option", default, skip_serializing_if = "Option::is_none")]
    pub fingerprint: Option<Vec<u8>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub size: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sign: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub light_bar: Option<bool>,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct WallpaperAck {
    pub pieces: u32,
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
    /// The [`Display`] that the pictures from here on show.
    #[serde(
        default,
        deserialize_with = "display_id::given",
        skip_serializing_if = "Option::is_none"
    )]
    pub display: Option<u32>,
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

/// Why the host can't show its screen. It closes the connection after this. An unknown reason counts as `failed`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct NoPicture {
    pub reason: String,
}

impl NoPicture {
    pub const NOT_ALLOWED: &str = "notAllowed";
    pub const FAILED: &str = "failed";
}

/// One display of the host. `id` means something only in this session. The place is seen from the main one's top left corner.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct Display {
    #[serde(deserialize_with = "display_id::read")]
    pub id: u32,
    pub x: i32,
    pub y: i32,
    pub width: u32,
    pub height: u32,
}

/// All displays that are on, the main one first.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Displays {
    pub displays: Vec<Display>,
}

impl Displays {
    pub const MOST: usize = 16;
    pub const LIMIT: usize = 4096;
    const FARTHEST: u32 = 1_000_000;

    /// `None`: ignore it, and keep the list from before.
    pub fn read(payload: &[u8]) -> Option<Self> {
        let list: Self = small(payload, Self::LIMIT)?;
        let place = |at: i32| at.unsigned_abs() <= Self::FARTHEST;
        let side = |long: u32| (1..=Self::FARTHEST).contains(&long);
        let all = &list.displays;
        let is_good = (1..=Self::MOST).contains(&all.len())
            && all.iter().enumerate().all(|(at, one)| {
                (place(one.x) && place(one.y) && side(one.width) && side(one.height))
                    && all[..at].iter().all(|other| other.id != one.id)
            });
        is_good.then_some(list)
    }
}

/// The viewer wants to see this one of [`Displays`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct ShowDisplay {
    #[serde(deserialize_with = "display_id::read")]
    pub id: u32,
}

impl ShowDisplay {
    pub const LIMIT: usize = 4096;

    /// `None`: ignore it.
    pub fn read(payload: &[u8]) -> Option<Self> {
        small(payload, Self::LIMIT)
    }
}

/// The viewer wants a small picture of this one of [`Displays`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct PreviewRequest {
    #[serde(deserialize_with = "display_id::read")]
    pub id: u32,
}

impl PreviewRequest {
    pub const LIMIT: usize = 4096;

    /// `None`: ignore it.
    pub fn read(payload: &[u8]) -> Option<Self> {
        small(payload, Self::LIMIT)
    }
}

/// Looks at the size first.
fn small<T: DeserializeOwned>(payload: &[u8], limit: usize) -> Option<T> {
    (payload.len() <= limit).then(|| serde_json::from_slice(payload).ok())?
}

/// From 1 to the largest `u32`.
mod display_id {
    use std::num::NonZeroU32;

    use serde::{Deserialize, Deserializer};

    pub fn read<'de, D: Deserializer<'de>>(from: D) -> Result<u32, D::Error> {
        NonZeroU32::deserialize(from).map(NonZeroU32::get)
    }

    /// One that is there but can't be read, also `null`, never counts as missing.
    pub fn given<'de, D: Deserializer<'de>>(from: D) -> Result<Option<u32>, D::Error> {
        read(from).map(Some)
    }
}

/// Positions are fractions of `display`, origin top left. It is the one in the picture that the person sees.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Pointer {
    pub x: f64,
    pub y: f64,
    #[serde(
        default,
        deserialize_with = "display_id::given",
        skip_serializing_if = "Option::is_none"
    )]
    pub display: Option<u32>,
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
    #[serde(
        default,
        deserialize_with = "display_id::given",
        skip_serializing_if = "Option::is_none"
    )]
    pub display: Option<u32>,
}

/// `precise`: pixels, else lines.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Scroll {
    pub dx: f64,
    pub dy: f64,
    pub precise: bool,
    pub modifiers: u8,
    #[serde(
        default,
        deserialize_with = "display_id::given",
        skip_serializing_if = "Option::is_none"
    )]
    pub display: Option<u32>,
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

/// What an on-screen keyboard typed: characters, not keys, so the host's keyboard language doesn't matter.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Text {
    pub text: String,
}

impl Text {
    pub const LIMIT: usize = 4096;

    /// As many messages as it takes.
    pub fn parts(mut text: &str) -> impl Iterator<Item = Self> {
        std::iter::from_fn(move || {
            let (part, rest) = text.split_at(text.floor_char_boundary(Self::LIMIT));
            text = rest;
            (!part.is_empty()).then(|| Self { text: part.into() })
        })
    }

    /// What may be typed of it: nothing that would act as a key.
    pub fn plain(&self) -> String {
        let fits = self.text.len() <= Self::LIMIT;
        let characters = self.text.chars().filter(|character| {
            fits && !character.is_control() && !('\u{F700}'..='\u{F8FF}').contains(character)
        });
        characters.collect()
    }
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

/// Files were copied on the host. `count` 0: no longer.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FilesCopied {
    pub id: u32,
    pub count: u32,
    pub name: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct FileRequest {
    pub id: u32,
}

/// No `size`: a folder. It comes before what is in it.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FileItem {
    pub path: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub size: Option<u64>,
}

/// `more`: another part follows, after a [`FileAck`] with 0. `left_out`: links that stay behind, in the last part.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FileOffer {
    pub id: u32,
    pub items: Vec<FileItem>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub more: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub left_out: Option<u32>,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct FileAck {
    pub id: u32,
    pub bytes: u64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FileStop {
    pub id: u32,
    pub reason: String,
}

#[cfg(test)]
mod tests {
    use serde_json::{Value, json};

    use super::*;

    /// `packages/protocol/vectors/displays-v1.json`, which Swift reads too.
    #[test]
    fn displays_are_read_as_everywhere() {
        fn again<T: DeserializeOwned + Serialize>(payload: &[u8]) -> Option<Value> {
            let message: T = serde_json::from_slice(payload).ok()?;
            Some(json!(message))
        }
        let list = |payload: &[u8]| Displays::read(payload).map(|list| json!(list));
        let choice = |payload: &[u8]| ShowDisplay::read(payload).map(|choice| json!(choice));
        let text = include_str!("../../protocol/vectors/displays-v1.json");
        let all: Value = serde_json::from_str(text).unwrap();
        let check =
            |group: &str, kind: &str, count, read: &dyn Fn(&Value, &[u8]) -> Option<Value>| {
                let examples = all[group][kind].as_array().unwrap();
                assert_eq!(examples.len(), count, "{group} {kind}");
                for example in examples {
                    let said = read(example, example["message"].as_str().unwrap().as_bytes());
                    // Whole numbers may be written as 1 or 1.0.
                    let plain = |value: &Value| value.to_string().replace(".0", "");
                    let should = example.get("says").map(plain);
                    assert_eq!(said.as_ref().map(plain), should, "{}", example["name"]);
                }
            };
        check("lists", "good", 6, &|_, payload| list(payload));
        check("lists", "ignored", 33, &|_, payload| list(payload));
        check("choices", "good", 4, &|_, payload| choice(payload));
        check("choices", "ignored", 11, &|_, payload| choice(payload));
        let message = |example: &Value, payload: &[u8]| match example["type"].as_u64() {
            Some(16) => again::<VideoConfig>(payload),
            Some(32) => again::<Pointer>(payload),
            Some(33) => again::<Button>(payload),
            Some(34) => again::<Scroll>(payload),
            _ => panic!("{example}"),
        };
        check("messages", "good", 12, &message);
        check("messages", "refused", 32, &message);
    }

    #[test]
    fn long_text_goes_in_parts_and_arrives_whole() {
        let long = "سلام 🙂 é ".repeat(700);
        let parts: Vec<Text> = Text::parts(&long).collect();
        assert!(parts.len() > 2 && parts.iter().all(|part| part.text.len() <= Text::LIMIT));
        assert_eq!(parts.iter().map(Text::plain).collect::<String>(), long);
        assert_eq!(Text::parts("").count(), 0);
    }

    #[test]
    fn what_acts_as_a_key_is_not_text() {
        let text = "a\r\n\t\u{8}\u{1B}\u{7F}\u{F700}\u{F8FF}b".to_owned();
        assert_eq!(Text { text }.plain(), "ab");
        let text = "x".repeat(Text::LIMIT + 1);
        assert_eq!(Text { text }.plain(), "");
    }
}
