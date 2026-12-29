use std::{sync::Arc, time::Duration};

use tokio::{
    io::{AsyncRead, AsyncWrite},
    time::Instant,
};

use crate::{
    Opened,
    channel::{Channel, decode},
    error::{Error, PlatformError},
    keys::{SignReason, SigningKey, is_valid, proof},
    message::{
        Accepted, DenialReason, Denied, HostAuth, MessageType, PairConfirm, PairRequest,
        PinChallenge, PinProof, PinRequest, PinWrong, Unlock,
    },
    peers::{HostSystem, Peer, PeerStore, device_name},
    pin::{PinRecord, PinStore, Verdict},
    wallpaper::WallpaperVisits,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PairingAnswer {
    Allow,
    Decline,
    /// The owner didn't open pairing. Nobody was asked.
    Closed,
}

#[async_trait::async_trait]
pub trait HostPrompts: Send + Sync {
    /// Shows the name and the code. Allowing must need the owner's biometric or system password.
    /// When the viewer gives up or time runs out the future is dropped; take the dialog away then.
    async fn approve(&self, device: String, code: String) -> Result<PairingAnswer, PlatformError>;

    /// A device on the list has asked for the PIN, and its owner is typing now.
    fn is_typing_pin(&self, _device: &[u8]) {}

    /// A visit has shown that it comes from a device on the list. `false` ends it.
    fn visit_may_go_on(&self) -> bool {
        true
    }
}

/// Runs on the computer being opened. [`Opened`] from here is the ONLY path to a session.
pub struct HostAuthenticator {
    /// Signs unattended, and proves this is the same computer as before.
    pub key: Arc<dyn SigningKey>,
    /// The one with which this computer opens others. Only asked for its public half, to know a PIN that was set here.
    pub viewer_key: Arc<dyn SigningKey>,
    pub name: String,
    pub look: Option<String>,
    /// So that others can draw it with the right bar. Normally [`HostSystem::here`].
    pub system: Option<HostSystem>,
    pub devices: Arc<PeerStore>,
    pub pin: Arc<PinStore>,
    pub prompts: Arc<dyn HostPrompts>,
    /// `None` when others never get this computer's wallpaper.
    pub visits: Option<Arc<WallpaperVisits>>,
    /// For everything together. Normally [`crate::OPEN_TIMEOUT`].
    pub timeout: Duration,
}

impl HostAuthenticator {
    /// Dropping the future closes the connection and takes an open dialog away.
    pub async fn authenticate<S>(&self, stream: S) -> Result<Opened, Error>
    where
        S: AsyncRead + AsyncWrite + Send + 'static,
    {
        let deadline = Instant::now() + self.timeout;
        tokio::time::timeout_at(deadline, self.open(stream, deadline))
            .await
            .unwrap_or(Err(Error::TimedOut))
    }

    async fn open<S>(&self, stream: S, deadline: Instant) -> Result<Opened, Error>
    where
        S: AsyncRead + AsyncWrite + Send + 'static,
    {
        let mut channel = Channel::accept(stream).await?;
        let host = self.key.public_key()?;
        let signature = self
            .key
            .sign(proof::host(&channel), SignReason::Unattended)
            .await?;
        let auth = HostAuth {
            name: self.name.clone(),
            key: host.clone(),
            signature,
            look: self.look.clone(),
            wallpaper: self.visits.as_ref().map(|_| true),
            system: self.system,
        };
        channel.sender.send_json(MessageType::HostAuth, &auth)?;

        let mut asking: Option<Peer> = None; // someone we know who is typing a PIN
        loop {
            let message = match &asking {
                None => channel.receiver.receive().await,
                Some(peer) => tokio::select! {
                    biased;
                    // Its owner removed it while somebody types.
                    () = self.devices.removal(&peer.key) => return Err(deny(&channel, DenialReason::UnknownDevice)),
                    message = channel.receiver.receive() => message,
                },
            };
            let (kind, payload) = message?;
            match kind {
                MessageType::Unlock => {
                    let unlock: Unlock = decode(&payload)?;
                    let Some(known) = self.devices.peer(&unlock.key) else {
                        return Err(deny(&channel, DenialReason::UnknownDevice));
                    };
                    if !is_valid(
                        &unlock.signature,
                        &proof::unlock(&channel, &host),
                        &known.key,
                    ) {
                        return Err(deny(&channel, DenialReason::BadSignature));
                    }
                    self.devices.learn(unlock.device_key, &known.key)?;
                    return self.accept(channel, known, unlock.pin);
                }
                MessageType::PairRequest if asking.is_none() => {
                    let (peer, theirs) = self
                        .pair(&mut channel, decode(&payload)?, &host, deadline)
                        .await?;
                    return self.accept(channel, peer, theirs);
                }
                MessageType::PinRequest if asking.is_none() => {
                    let known = self.allow_pin(&channel, decode(&payload)?, &host)?;
                    self.prompts.is_typing_pin(&known.key);
                    asking = Some(known);
                }
                MessageType::WallpaperRequest if asking.is_none() => {
                    let Some(visits) = &self.visits else {
                        return Err(Error::unexpected(kind));
                    };
                    // The connection stays in there. It has no way back to a session.
                    let visit =
                        visits.serve(channel, &payload, &host, &self.devices, &*self.prompts);
                    return Err(visit.await.err().unwrap_or(Error::Closed));
                }
                MessageType::PinProof => {
                    let Some(peer) = &asking else {
                        return Err(Error::unexpected(kind));
                    };
                    match self.pin.check(
                        &decode::<PinProof>(&payload)?.proof,
                        &proof::pin(&channel, &host),
                    )? {
                        Verdict::Right => {
                            self.check_trust(&channel, peer)?;
                            channel.allow_large_frames();
                            channel
                                .sender
                                .send_json(MessageType::Accepted, &Accepted::default())?;
                            return Ok(Opened {
                                peer: peer.clone(),
                                channel,
                                offers_wallpaper: false,
                                trusted: self.devices.clone(),
                            });
                        }
                        Verdict::Wrong { left } => channel
                            .sender
                            .send_json(MessageType::PinWrong, &PinWrong { left })?,
                        Verdict::Locked => return Err(deny(&channel, DenialReason::PinLocked)),
                    }
                }
                _ => return Err(Error::unexpected(kind)),
            }
        }
    }

    /// Only after a biometric signature: turns the PIN back on and settles which PIN is newest.
    fn accept(
        &self,
        mut channel: Channel,
        peer: Peer,
        theirs: Option<PinRecord>,
    ) -> Result<Opened, Error> {
        self.check_trust(&channel, &peer)?;
        self.pin.forgive()?;
        self.pin
            .adopt(theirs, &self.devices, &*self.viewer_key, Some(&peer.key))?;
        channel.allow_large_frames();
        channel.sender.send_json(
            MessageType::Accepted,
            &Accepted {
                pin: self.pin.record(),
            },
        )?;
        Ok(Opened {
            channel,
            peer,
            offers_wallpaper: false,
            trusted: self.devices.clone(),
        })
    }

    /// People take their time, and the device may have been removed meanwhile.
    fn check_trust(&self, channel: &Channel, peer: &Peer) -> Result<(), Error> {
        match self.devices.peer(&peer.key) {
            Some(_) => Ok(()),
            None => Err(deny(channel, DenialReason::UnknownDevice)),
        }
    }

    /// A PIN alone is never enough: the request must be signed by a device this one already trusts.
    fn allow_pin(
        &self,
        channel: &Channel,
        request: PinRequest,
        host: &[u8],
    ) -> Result<Peer, Error> {
        let Some(known) = self.devices.peer(&request.key) else {
            return Err(deny(channel, DenialReason::UnknownDevice));
        };
        let (Some(device_key), Some(record)) = (&known.device_key, self.pin.record()) else {
            return Err(deny(channel, DenialReason::PinNotSet));
        };
        if !is_valid(
            &request.signature,
            &proof::pin_request(channel, host),
            device_key,
        ) {
            return Err(deny(channel, DenialReason::BadSignature));
        }
        if self.pin.is_locked() {
            return Err(deny(channel, DenialReason::PinLocked));
        }
        channel.sender.send_json(
            MessageType::PinChallenge,
            &PinChallenge {
                salt: record.salt,
                rounds: record.rounds,
            },
        )?;
        Ok(known)
    }

    async fn pair(
        &self,
        channel: &mut Channel,
        request: PairRequest,
        host: &[u8],
        deadline: Instant,
    ) -> Result<(Peer, Option<PinRecord>), Error> {
        let name = device_name(&request.name);
        let mut answer = self.prompts.approve(name.clone(), channel.code().into());
        let mut allowed = false;
        let mut confirm: Option<PairConfirm> = None;
        // Both sides must agree, in either order. If one gives up, the other's dialog goes away.
        let confirm = loop {
            if allowed && let Some(confirm) = confirm.take() {
                break confirm;
            }
            tokio::select! {
                answer = &mut answer, if !allowed => match answer? {
                    PairingAnswer::Allow => allowed = true,
                    PairingAnswer::Decline => return Err(deny(channel, DenialReason::Declined)),
                    PairingAnswer::Closed => return Err(deny(channel, DenialReason::PairingClosed)),
                },
                message = channel.receiver.receive() => match message? {
                    (MessageType::PairConfirm, payload) if confirm.is_none() => confirm = Some(decode(&payload)?),
                    (kind, _) => return Err(Error::unexpected(kind)),
                },
            }
        };
        // A late "Allow" must not add the device.
        if Instant::now() >= deadline {
            return Err(Error::TimedOut);
        }
        if !is_valid(
            &confirm.signature,
            &proof::pair(channel, host),
            &request.key,
        ) {
            return Err(deny(channel, DenialReason::BadSignature));
        }
        Ok((
            self.devices
                .trust(&request.key, name, confirm.device_key, None)?,
            confirm.pin,
        ))
    }
}

pub(crate) fn deny(channel: &Channel, reason: DenialReason) -> Error {
    match channel
        .sender
        .send_json(MessageType::Denied, &Denied { reason })
    {
        Ok(()) => Error::Denied { reason },
        Err(error) => error,
    }
}
