//! `packages/protocol/PROTOCOL.md` in Rust, for the apps that are not written in Swift.
//!
//! The Swift version is `packages/RemoteKit`. Both must behave the same: `packages/protocol/vectors` pins the bytes, and
//! `RustInteropTests` in RemoteKit opens one from the other.
//!
//! How a viewer opens a host:
//!
//! 1. [`Channel`] gives an encrypted pipe to an unknown party.
//! 2. [`ViewerAuthenticator`] and [`HostAuthenticator`] settle who that is. Only they can make an [`Opened`].
//! 3. [`ViewerSession`] and [`HostSession`] need an [`Opened`], so no screen is ever sent before that.
//!
//! [`AccountService`] signs in and keeps the list of the owner's devices, so that they trust each other without pairing. The rules
//! are `packages/protocol/ACCOUNT.md`. It only decides who may ask to open a device; opening goes the same way as above.
//!
//! The platform supplies what Rust can't do itself: [`SigningKey`] (hardware keys and their system prompt), [`Storage`]
//! (sealed files), and the questions in [`ViewerPrompts`] and [`HostPrompts`].

#[cfg(feature = "uniffi")]
uniffi::setup_scaffolding!("tiptop");

#[cfg(feature = "uniffi")]
pub mod bindings;

mod account;
mod b64;
#[cfg(any(test, all(windows, feature = "uniffi")))]
mod changeover;
mod channel;
mod displays;
#[cfg(feature = "uniffi")]
mod drawing;
mod error;
mod files;
mod host;
mod hosting;
mod keys;
mod line;
pub mod message;
mod newest;
#[cfg(feature = "uniffi")]
mod note;
mod peers;
mod pin;
mod previews;
#[cfg(any(test, all(windows, feature = "uniffi")))]
mod quality;
mod reach;
mod screens;
mod session;
pub mod tcp;
#[cfg(any(windows, test))]
mod updates;
mod video;
mod viewer;
#[cfg(any(test, all(windows, feature = "uniffi")))]
mod viewport;
mod wallpaper;
#[cfg(all(windows, feature = "uniffi"))]
pub mod windows;

pub use account::{
    AccountDevice, AccountEvents, AccountPhase, AccountProblem, AccountService, AccountSetup,
    AccountSignIn, AccountState, AppleBrowser, AppleWay, DevicePlatform, IdTokens, JoinRequest,
    PushAnswer, RelayStream, is_apple_answer, is_local_server, is_recovery_code, test_id_token,
};
pub use channel::{Channel, Receiver, Sender};
pub use error::{EngineError, Error, PlatformError};
pub use files::{
    FileContent, FileNews, FileProblem, FileProgress, FileState, FileTransfers, Lent, Limits,
    Outgoing, remove_leftovers,
};
pub use host::{HostAuthenticator, HostPrompts, PairingAnswer};
pub use hosting::{HostPlatform, HostSetup, Hosting, HostingState, RELAY};
pub use keys::{SignReason, SigningKey, is_valid, proof, public_key_from_spki, signature_from_der};
pub use message::Display;
pub use newest::{AppVersion, Newest, newest};
pub use peers::{HostSystem, Peer, PeerStore, Storage};
pub use pin::{PinChange, PinGoAhead, PinRecord, PinStore, Verdict, pin_is_allowed};
pub use previews::{Previews, SmallPicture};
pub use reach::{Met, Stream, reach};
pub use screens::{Screens, Seen, Wanted};
pub use session::{HostInput, HostSession, SessionEvents, ViewerSession};
pub use video::{
    Again, EncodedPicture, Encoder, H264, HEVC, MOST_BITS, Picture, RELAY_BITS, Stage, VideoSender,
};
pub use viewer::{Picked, PinAnswer, PinQuestion, ViewerAuthenticator, ViewerPrompts};
pub use wallpaper::{
    Arrived, Busy, KeptWallpaper, Pixels, PlainJpeg, WallpaperFile, WallpaperNews, WallpaperRounds,
    WallpaperStore, WallpaperVisitor, WallpaperVisits, WallpaperWays,
};

use std::{sync::Arc, time::Duration};

/// Where hosts listen.
pub const PORT: u16 = 47110;

/// How long opening may take in all, people included.
pub const OPEN_TIMEOUT: Duration = Duration::from_secs(120);

/// How long another computer may stay silent where it answers by itself, and how long its first picture may take.
pub(crate) const PATIENCE: Duration = Duration::from_secs(15);

/// Proof that the other side was let in. Only [`ViewerAuthenticator`] and [`HostAuthenticator`] make one.
pub struct Opened {
    channel: Channel,
    pub peer: Peer,
    /// The computer said that it has a wallpaper to ask for. Only the device that opened it learns that.
    pub offers_wallpaper: bool,
    /// Where the peer is trusted. The session ends when it is removed there.
    trusted: Arc<PeerStore>,
}

impl Opened {
    pub fn into_channel(self) -> Channel {
        self.channel
    }
}
