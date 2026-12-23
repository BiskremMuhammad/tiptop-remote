//! What a Windows app needs and C# does badly. `bindings.rs` next door has what every platform needs.
#![allow(unsafe_code)]

mod capture;
mod decode;
mod discovery;
mod encode;
mod gpu;
mod input;
mod keyboard;
mod keys;
mod scancodes;
mod screen;

use windows::Win32::Media::MediaFoundation::{MF_VERSION, MFSTARTUP_LITE, MFStartup};

/// Media Foundation counts these, and the app needs it until it ends.
fn start_media() -> windows::core::Result<()> {
    unsafe { MFStartup(MF_VERSION, MFSTARTUP_LITE) }
}
