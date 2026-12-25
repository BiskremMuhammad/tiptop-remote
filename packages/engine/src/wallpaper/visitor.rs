//! On the device that shows it.

use std::{sync::Arc, time::Duration};

use tokio::io::{AsyncRead, AsyncWrite};

use super::{LARGEST, LARGEST_SIGN, PIECE, PlainJpeg, SIGN_SIDE, pieces};
use crate::{
    channel::{Channel, decode, sha256},
    error::Error,
    keys::{SignReason, SigningKey, is_valid, proof},
    message::{
        DenialReason, Denied, HostAuth, MessageType, WallpaperAck, WallpaperAnswer,
        WallpaperRequest,
    },
    peers::PeerStore,
    viewer::soon,
};

/// How a visit ended.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WallpaperNews {
    /// An older version.
    NotOffered,
    /// There is none to show, or its owner turned that off.
    Nothing,
    /// The picture this device has already. The bar of a Windows PC may have changed without it.
    Same {
        has_light_bar: bool,
    },
    /// That computer doesn't know this device. Never a reason to forget the computer.
    UnknownHere,
    Picture(Arrived),
}

/// What came from another computer: whole, but nobody looked at it yet.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Arrived {
    pub(super) fingerprint: Vec<u8>,
    pub(super) size: usize,
    /// How many of the last bytes are the Start sign of a Windows PC.
    pub(super) sign: Option<usize>,
    /// Whether that PC's bar is light. Means nothing for other systems.
    pub(super) has_light_bar: bool,
    /// The file, filled up with zeros.
    pub(super) bytes: Vec<u8>,
}

impl Arrived {
    pub fn has_light_bar(&self) -> bool {
        self.has_light_bar
    }

    /// Steps 1 and 2 under "Wallpaper" in `PROTOCOL.md`. Both pictures are good, or neither counts.
    pub(super) fn opened(mut self) -> Option<(PlainJpeg, Option<PlainJpeg>)> {
        let filling = self.bytes.get(self.size..)?;
        if filling.iter().any(|byte| *byte != 0) {
            return None;
        }
        self.bytes.truncate(self.size);
        if sha256(&[&self.bytes])[..] != self.fingerprint {
            return None;
        }
        let Some(sign) = self.sign else {
            return Some((PlainJpeg::new(self.bytes)?, None));
        };
        if !(1..=LARGEST_SIGN).contains(&sign) || sign >= self.size {
            return None;
        }
        let sign = PlainJpeg::new(self.bytes.split_off(self.size - sign))?;
        let fits = sign.size() == (SIGN_SIDE, SIGN_SIDE);
        fits.then_some((PlainJpeg::new(self.bytes)?, Some(sign)))
    }
}

/// It gets the device key and never the key that asks for a fingerprint, so it can't ask for one by mistake.
pub struct WallpaperVisitor {
    /// Only the public one.
    pub viewer_key: Vec<u8>,
    pub device_key: Arc<dyn SigningKey>,
    /// A visit notes there which system the computer runs, and nothing else.
    pub hosts: Arc<PeerStore>,
    /// Normally [`WallpaperVisitor::LONGEST`].
    pub timeout: Duration,
}

impl WallpaperVisitor {
    pub const LONGEST: Duration = super::visits::LONGEST;

    /// `host`: the key stored for that computer. `have` came from this same computer. Of what is stored about
    /// it, only its system changes.
    /// Dropping the future ends the visit at once.
    pub async fn visit<S>(
        &self,
        stream: S,
        host: &[u8],
        have: Option<Vec<u8>>,
    ) -> Result<WallpaperNews, Error>
    where
        S: AsyncRead + AsyncWrite + Send + 'static,
    {
        tokio::time::timeout(self.timeout, self.fetch(stream, host, have))
            .await
            .unwrap_or(Err(Error::TimedOut))
    }

    async fn fetch<S>(
        &self,
        stream: S,
        expected: &[u8],
        have: Option<Vec<u8>>,
    ) -> Result<WallpaperNews, Error>
    where
        S: AsyncRead + AsyncWrite + Send + 'static,
    {
        let (mut channel, (kind, payload)) = soon(async {
            let mut channel = Channel::connect(stream).await?;
            let hello = channel.receiver.receive().await?;
            Ok((channel, hello))
        })
        .await?;
        if kind != MessageType::HostAuth {
            return Err(Error::unexpected(kind));
        }
        let host: HostAuth = decode(&payload)?;
        if !is_valid(&host.signature, &proof::host(&channel), &host.key) {
            return Err(Error::HostNotGenuine);
        }
        if host.key != expected {
            return Err(Error::HostChanged);
        }
        self.hosts.note_system(&host.key, host.system);
        if host.wallpaper != Some(true) {
            return Ok(WallpaperNews::NotOffered);
        }

        let message = proof::wallpaper(&channel, &host.key);
        let request = WallpaperRequest {
            key: self.viewer_key.clone(),
            signature: (self.device_key)
                .sign(message, SignReason::Unattended)
                .await?,
            have,
        };
        channel
            .sender
            .send_json(MessageType::WallpaperRequest, &request)?;
        // Longer than the computer waits for a picture that isn't ready yet.
        let (kind, payload) = soon(channel.receiver.receive()).await?;
        let answer: WallpaperAnswer = match kind {
            MessageType::Wallpaper => decode(&payload)?,
            MessageType::Denied => {
                return match decode::<Denied>(&payload)?.reason {
                    DenialReason::UnknownDevice => Ok(WallpaperNews::UnknownHere),
                    reason => Err(Error::Denied { reason }),
                };
            }
            _ => return Err(Error::unexpected(kind)),
        };

        let sign = answer.sign.map(|sign| sign as usize);
        // Left out means light, as Windows itself has it.
        let has_light_bar = answer.light_bar != Some(false);
        let (fingerprint, size) = match (answer.fingerprint, answer.size) {
            // It belongs to a picture that follows, and the bar to a picture.
            (_, None) if sign.is_some() => return Err(malformed()),
            (None, _) if answer.light_bar.is_some() => return Err(malformed()),
            (None, None) => return Ok(WallpaperNews::Nothing),
            (Some(same), None) if request.have.as_ref() == Some(&same) => {
                return Ok(WallpaperNews::Same { has_light_bar });
            }
            (Some(new), Some(size)) if new.len() == 32 && request.have.as_ref() != Some(&new) => {
                (new, size as usize)
            }
            _ => return Err(malformed()),
        };
        let sign_fits = |sign| (1..=LARGEST_SIGN).contains(&sign) && sign < size;
        if !(1..=LARGEST).contains(&size) || !sign.is_none_or(sign_fits) {
            return Err(malformed());
        }

        let count = pieces(size);
        let mut bytes = Vec::with_capacity(count * PIECE);
        for piece in 1..=count {
            let (kind, payload) = soon(channel.receiver.receive()).await?;
            if kind != MessageType::WallpaperData {
                return Err(Error::unexpected(kind));
            }
            if payload.len() != PIECE {
                return Err(malformed());
            }
            bytes.extend_from_slice(&payload);
            let pieces = piece as u32;
            channel
                .sender
                .send_json(MessageType::WallpaperAck, &WallpaperAck { pieces })?;
        }
        Ok(WallpaperNews::Picture(Arrived {
            fingerprint,
            size,
            sign,
            has_light_bar,
            bytes,
        }))
    }
}

fn malformed() -> Error {
    Error::broken("malformed message")
}
