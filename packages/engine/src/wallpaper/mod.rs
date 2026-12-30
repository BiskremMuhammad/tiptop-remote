//! A computer's own wallpaper, for its picture on the owner's other devices. See "Wallpaper" in `PROTOCOL.md`; the Swift version is
//! `Wallpaper*.swift` in RemoteKit.
//!
//! It travels on a visit: a connection of its own that carries this and nothing else, and never becomes an opened one.

mod jpeg;
#[cfg(any(test, all(windows, feature = "uniffi")))]
pub(crate) mod keeper;
#[cfg(any(test, all(windows, feature = "uniffi")))]
pub(crate) mod layout;
#[cfg(any(test, feature = "uniffi"))]
pub(crate) mod lit;
mod rounds;
mod store;
mod visitor;
mod visits;

use std::panic::{AssertUnwindSafe, catch_unwind};

pub(crate) use jpeg::LARGEST_PREVIEW;
#[cfg(all(windows, feature = "uniffi"))]
pub(crate) use jpeg::PREVIEW_SIDE;
pub use jpeg::{Pixels, PlainJpeg};
#[cfg(feature = "uniffi")]
pub(crate) use rounds::now;
pub use rounds::{Busy, WallpaperRounds, WallpaperWays};
pub use store::{KeptWallpaper, WallpaperStore};
pub use visitor::{Arrived, WallpaperNews, WallpaperVisitor};
pub use visits::{WallpaperFile, WallpaperVisits};

/// Bytes in a `wallpaperData`, and what the file is filled up to, so that somebody on the line learns only the rough size.
const PIECE: usize = 16_384;
const FILLED: usize = 65_536;
const LARGEST: usize = 512 * 1024;

/// The Start sign that a Windows PC draws from what is installed there. No other computer sends one.
const SIGN_SIDE: u32 = 96;
const LARGEST_SIGN: usize = 16_384;

/// Whatever came from another computer is looked at in here. However that fails, there is no picture, and the app goes on: it would
/// find the same one at its next start.
pub(crate) fn guarded<T>(look: impl FnOnce() -> Option<T>) -> Option<T> {
    catch_unwind(AssertUnwindSafe(look)).ok().flatten()
}

fn pieces(size: usize) -> usize {
    size.div_ceil(FILLED) * (FILLED / PIECE)
}
