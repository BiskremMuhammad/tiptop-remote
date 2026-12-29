use std::{sync::Arc, time::Duration};

use crate::{
    Opened, PATIENCE,
    channel::{Channel, decode},
    error::{Error, PlatformError},
    keys::{SignReason, SigningKey, proof},
    message::{
        Accepted, Denied, HostAuth, MessageType, PairConfirm, PairRequest, PinChallenge, PinProof,
        PinRequest, PinWrong, Unlock,
    },
    peers::{Peer, PeerStore, device_name, id},
    pin::{PinRecord, PinStore},
    reach::Met,
};
use tokio::io::{AsyncRead, AsyncWrite};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum PinQuestion {
    First,
    /// The last one was wrong. `left`: tries before the PIN turns off on that computer.
    Wrong {
        left: u32,
    },
}

#[derive(Clone, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum PinAnswer {
    Pin {
        digits: String,
    },
    /// Show the biometric prompt again.
    Biometric,
    Cancel,
}

/// Questions for the person holding the viewer. When Rust gives up waiting it cancels the call; take the dialog away then.
#[cfg_attr(feature = "uniffi", uniffi::export(foreign))]
#[async_trait::async_trait]
pub trait ViewerPrompts: Send + Sync {
    /// Asked only after the biometric prompt went away without a yes. Never pre-fill or remember the PIN.
    async fn ask_pin(
        &self,
        host: String,
        question: PinQuestion,
    ) -> Result<PinAnswer, PlatformError>;

    /// Show the six digits. Returns whether the person says they match the other screen.
    async fn confirm_code(&self, host: String, code: String) -> Result<bool, PlatformError>;
}

/// What the person picked. Exactly that opens, or nothing does.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Picked {
    /// One on the list, by its key. Never pairs.
    Known(Vec<u8>),
    /// A new one, by the id it announced. Never unlocks.
    New(String),
}

/// Runs on the device in your hands.
pub struct ViewerAuthenticator {
    /// Must need a person for every signature.
    pub key: Arc<dyn SigningKey>,
    /// Signs without asking, and only proves which device this is.
    pub device_key: Arc<dyn SigningKey>,
    pub name: String,
    pub hosts: Arc<PeerStore>,
    /// Who may open this device. Here only to know who may have signed a PIN.
    pub devices: Arc<PeerStore>,
    pub pin: Arc<PinStore>,
    pub prompts: Arc<dyn ViewerPrompts>,
    /// For everything together. Normally [`crate::OPEN_TIMEOUT`].
    pub timeout: Duration,
}

impl ViewerAuthenticator {
    /// Whoever answers has to be the one that was `picked`, and that is settled before anybody is asked anything.
    /// Dropping the future cancels everything: prompts go away and the connection closes.
    pub async fn authenticate<S>(&self, stream: S, picked: &Picked) -> Result<Opened, Error>
    where
        S: AsyncRead + AsyncWrite + Send + 'static,
    {
        let all = async { self.go_on(Met::over(stream).await?, picked).await };
        tokio::time::timeout(self.timeout, all)
            .await
            .unwrap_or(Err(Error::TimedOut))
    }

    /// The same over a connection from [`crate::reach`].
    pub async fn open(&self, met: Met, picked: &Picked) -> Result<Opened, Error> {
        tokio::time::timeout(self.timeout, self.go_on(met, picked))
            .await
            .unwrap_or(Err(Error::TimedOut))
    }

    async fn go_on(&self, met: Met, picked: &Picked) -> Result<Opened, Error> {
        let Met { mut channel, host } = met;
        if matches!(picked, Picked::Known(key) if *key == host.key) {
            self.hosts.note_system(&host.key, host.system);
        }
        let known = self.hosts.peer(&host.key);
        let peer = match (picked, known) {
            (Picked::Known(key), Some(known)) if *key == host.key => {
                // By the name on the list, whatever it calls itself.
                self.unlock(&mut channel, &known.key, &known.name).await?;
                known
            }
            // Another one, or it was removed since.
            (Picked::Known(_), _) => return Err(Error::HostChanged),
            // Before the id, so that the person hears this wherever it is true.
            (Picked::New(_), Some(_)) => return Err(Error::AlreadyKnown),
            (Picked::New(announced), None) if id(&host.key).eq_ignore_ascii_case(announced) => {
                let host_name = device_name(&host.name);
                self.pair(&mut channel, &host, host_name).await?
            }
            (Picked::New(_), None) => return Err(Error::OtherHost),
        };
        // People take their time, and the device may have been removed meanwhile.
        self.check_trust(&peer.key)?;
        channel.allow_large_frames();
        Ok(Opened {
            channel,
            peer,
            offers_wallpaper: host.wallpaper == Some(true),
            trusted: self.hosts.clone(),
        })
    }

    fn check_trust(&self, host: &[u8]) -> Result<(), Error> {
        self.hosts.peer(host).map(|_| ()).ok_or(Error::HostChanged)
    }

    /// Only after a biometric signature. The word of a computer that was only paired by hand never counts here.
    fn adopt(&self, theirs: Option<PinRecord>) -> Result<(), Error> {
        self.pin.adopt(theirs, &self.devices, &*self.key, None)
    }

    async fn pair(
        &self,
        channel: &mut Channel,
        host: &HostAuth,
        host_name: String,
    ) -> Result<Peer, Error> {
        let request = PairRequest {
            name: self.name.clone(),
            key: self.key.public_key()?,
        };
        channel
            .sender
            .send_json(MessageType::PairRequest, &request)?;
        let mut answer = self
            .prompts
            .confirm_code(host_name.clone(), channel.code().into());
        let mut confirmed = false;
        // The host may refuse while the person here is still comparing the codes.
        let theirs = loop {
            tokio::select! {
                matches = &mut answer, if !confirmed => {
                    if !matches? {
                        return Err(Error::CodeRejected);
                    }
                    let reason = SignReason::Pair { device: host_name.clone() };
                    let signature = self.key.sign(proof::pair(channel, &host.key), reason).await?;
                    let confirm = PairConfirm { signature, device_key: Some(self.device_key.public_key()?), pin: self.pin.record() };
                    channel.sender.send_json(MessageType::PairConfirm, &confirm)?;
                    confirmed = true;
                }
                message = channel.receiver.receive() => {
                    let (kind, payload) = message?;
                    let theirs = check_accepted(kind, &payload)?;
                    // Nobody may be accepted before the person here has compared the codes.
                    if !confirmed {
                        return Err(Error::unexpected(kind));
                    }
                    break theirs;
                }
            }
        };
        self.adopt(theirs)?;
        let look = host
            .look
            .as_ref()
            .map(|look| look.chars().take(24).collect());
        self.hosts.trust(&host.key, host_name, None, look)?;
        self.hosts.note_system(&host.key, host.system);
        self.hosts.peer(&host.key).ok_or(Error::HostChanged)
    }

    /// Biometric first, straight away. The PIN is offered only when that prompt is dismissed.
    async fn unlock(
        &self,
        channel: &mut Channel,
        host: &[u8],
        host_name: &str,
    ) -> Result<(), Error> {
        let mut record: Option<PinRecord> = None;
        let mut question = PinQuestion::First;
        let mut try_biometric = true;
        loop {
            if try_biometric {
                try_biometric = false;
                let reason = SignReason::Open {
                    device: host_name.into(),
                };
                match self.key.sign(proof::unlock(channel, host), reason).await {
                    Ok(signature) => {
                        self.check_trust(host)?;
                        let unlock = Unlock {
                            key: self.key.public_key()?,
                            signature,
                            device_key: Some(self.device_key.public_key()?),
                            pin: self.pin.record(),
                        };
                        channel.sender.send_json(MessageType::Unlock, &unlock)?;
                        let (kind, payload) = soon(channel.receiver.receive()).await?;
                        let theirs = check_accepted(kind, &payload)?;
                        self.check_trust(host)?;
                        return self.adopt(theirs);
                    }
                    Err(PlatformError::Cancelled) => {}
                    Err(error) => return Err(error.into()),
                }
            }
            // No PIN to fall back on: dismissing the prompt simply means no.
            if !self.pin.is_set() {
                return Err(Error::Cancelled);
            }
            let own = match &record {
                Some(own) => own.clone(),
                // Settled before asking, so nobody types a PIN that can't work.
                None => record
                    .insert(self.request_pin(channel, host).await?)
                    .clone(),
            };
            let digits = match self.prompts.ask_pin(host_name.into(), question).await? {
                PinAnswer::Cancel => return Err(Error::Cancelled),
                PinAnswer::Biometric => {
                    try_biometric = true;
                    continue;
                }
                PinAnswer::Pin { digits } => digits,
            };
            let message = proof::pin(channel, host);
            let proof = tokio::task::spawn_blocking(move || own.proof(&digits, &message))
                .await
                .map_err(|error| Error::Platform {
                    why: error.to_string(),
                })??;
            channel
                .sender
                .send_json(MessageType::PinProof, &PinProof { proof })?;
            let (kind, payload) = soon(channel.receiver.receive()).await?;
            if kind != MessageType::PinWrong {
                // A PIN that came along with a PIN open is ignored.
                check_accepted(kind, &payload)?;
                return Ok(());
            }
            question = PinQuestion::Wrong {
                left: decode::<PinWrong>(&payload)?.left,
            };
        }
    }

    /// Asks the host whether a PIN can open it, and returns this device's own record if both know the same one.
    async fn request_pin(&self, channel: &mut Channel, host: &[u8]) -> Result<PinRecord, Error> {
        let signature = self
            .device_key
            .sign(proof::pin_request(channel, host), SignReason::Unattended)
            .await?;
        channel.sender.send_json(
            MessageType::PinRequest,
            &PinRequest {
                key: self.key.public_key()?,
                signature,
            },
        )?;
        let (kind, payload) = soon(channel.receiver.receive()).await?;
        if kind != MessageType::PinChallenge {
            check_accepted(kind, &payload)?;
            return Err(Error::unexpected(kind));
        }
        let challenge: PinChallenge = decode(&payload)?;
        // A proof only goes to a computer that already holds this same PIN's record, so it teaches it nothing new.
        self.pin
            .record()
            .filter(|own| own.salt == challenge.salt && own.rounds == challenge.rounds)
            .ok_or(Error::PinDiffers)
    }
}

/// For what the other computer answers by itself. Where a person is asked, on either side, there is more time.
pub(crate) async fn soon<T>(answer: impl Future<Output = Result<T, Error>>) -> Result<T, Error> {
    let answer = tokio::time::timeout(PATIENCE, answer).await;
    answer.unwrap_or(Err(Error::TimedOut))
}

/// The PIN record the host sent along, if any. Adopt it only after a biometric signature.
fn check_accepted(kind: MessageType, payload: &[u8]) -> Result<Option<PinRecord>, Error> {
    match kind {
        MessageType::Accepted => Ok(decode::<Accepted>(payload)?.pin),
        MessageType::Denied => Err(Error::Denied {
            reason: decode::<Denied>(payload)?.reason,
        }),
        _ => Err(Error::unexpected(kind)),
    }
}
