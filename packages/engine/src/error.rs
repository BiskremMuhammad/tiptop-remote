use crate::message::{DenialReason, MessageType};

/// The apps see it as `EngineException`: called just `Error` there, it would become `Exception` and hide Kotlin's own.
pub type Error = EngineError;

/// Why a device was not opened, or why a connection ended.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Error))]
pub enum EngineError {
    #[error("that address isn't running Tiptop")]
    NotTiptop,
    #[error("the two devices run different versions of the protocol")]
    WrongVersion,
    /// Tampered with, or a broken program at the other end.
    #[error("the connection broke the protocol: {why}")]
    Broken { why: String },
    #[error("the connection closed")]
    Closed,
    #[error("can't reach that device: {why}")]
    Unreachable { why: String },
    /// The computer is there, but nothing listens at that address.
    #[error("Tiptop isn't running there")]
    NotRunning,
    /// On the account, but remote access is off there, or it isn't connected.
    #[error("that device isn't online")]
    Away,
    #[error("that device couldn't prove who it is")]
    HostNotGenuine,
    /// Or it was removed while it was being opened.
    #[error("this isn't the device that was paired")]
    HostChanged,
    /// Picked as a new one, but it is on the list. Open it from there.
    #[error("that device is already paired")]
    AlreadyKnown,
    /// Picked as a new one, but what answered isn't the one that was announced.
    #[error("another device answered")]
    OtherHost,
    #[error("the codes don't match, or pairing was cancelled")]
    CodeRejected,
    /// The PIN was changed on one of the two. Opening once with the biometric matches them.
    #[error("the two devices know different PINs")]
    PinDiffers,
    #[error("the other device refused: {reason:?}")]
    Denied { reason: DenialReason },
    /// It only sends video that this device can't show.
    #[error("Tiptop on that computer needs an update")]
    NeedsUpdate,
    /// `allowed` is false when the system there doesn't let Tiptop see the screen.
    #[error("that computer can't show its screen")]
    NoPicture { allowed: bool },
    #[error("took too long")]
    TimedOut,
    #[error("cancelled")]
    Cancelled,
    /// A key, the storage or a dialog on this device failed.
    #[error("this device failed: {why}")]
    Platform { why: String },
}

impl EngineError {
    pub(crate) fn broken(why: &str) -> Self {
        Self::Broken { why: why.into() }
    }

    pub(crate) fn unexpected(kind: MessageType) -> Self {
        Self::Broken {
            why: format!("unexpected {kind:?}"),
        }
    }
}

/// What the platform's own code may answer with instead of a result.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Error))]
pub enum PlatformError {
    /// The person dismissed it. For the viewer key this leads to the PIN.
    #[error("cancelled")]
    Cancelled,
    #[error("{why}")]
    Failed { why: String },
}

impl From<PlatformError> for EngineError {
    fn from(error: PlatformError) -> Self {
        match error {
            PlatformError::Cancelled => Self::Cancelled,
            PlatformError::Failed { why } => Self::Platform { why },
        }
    }
}

/// An exception the platform's code didn't expect either.
#[cfg(feature = "uniffi")]
impl From<uniffi::UnexpectedUniFFICallbackError> for PlatformError {
    fn from(error: uniffi::UnexpectedUniFFICallbackError) -> Self {
        Self::Failed { why: error.reason }
    }
}
