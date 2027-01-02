//! The way to another device: straight over this network when possible, else through the server's relay.

use std::time::Duration;

use tokio::{
    io::{AsyncRead, AsyncWrite},
    time::timeout,
};

use crate::{
    AccountService,
    channel::{Channel, decode},
    error::Error,
    keys::{is_valid, proof},
    message::{HostAuth, MessageType},
    tcp,
    viewer::soon,
};

/// How long the direct way gets when there is another one: from the call until the computer has proved its key.
const DIRECT: Duration = Duration::from_secs(3);

pub trait Stream: AsyncRead + AsyncWrite + Send + Unpin {}
impl<S: AsyncRead + AsyncWrite + Send + Unpin> Stream for S {}

/// A connection on which the computer has proved that it holds the key it names. Nobody was asked anything yet.
pub struct Met {
    pub(crate) channel: Channel,
    pub(crate) host: HostAuth,
}

impl Met {
    /// Whose key it is, the caller has to settle.
    pub async fn over<S>(stream: S) -> Result<Self, Error>
    where
        S: AsyncRead + AsyncWrite + Send + 'static,
    {
        let (channel, (kind, payload)) = soon(async {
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
        Ok(Self { channel, host })
    }

    /// Only the computer with this stored key counts.
    async fn known<S>(stream: S, key: &[u8]) -> Result<Self, Error>
    where
        S: AsyncRead + AsyncWrite + Send + 'static,
    {
        match Self::over(stream).await {
            Ok(met) if met.host.key == key => Ok(met),
            Err(error @ (Error::WrongVersion | Error::Platform { .. })) => Err(error),
            // Whatever else came instead, or nothing: it wasn't confirmed.
            _ => Err(Error::HostNotGenuine),
        }
    }
}

/// `key`: the one stored for that computer. `address`: where it was found on this network. `relay`: the account it is on, and
/// its id. A connection counts only once the key is proved on it. Until then the direct one gives way to the relay, which
/// starts from the beginning. What is returned is final: nobody may take another way after it.
pub async fn reach(
    key: &[u8],
    address: Option<(&str, u16)>,
    relay: Option<(&AccountService, &str)>,
) -> Result<Met, Error> {
    let relay = relay.filter(|(account, id)| account.is_ready(id));
    if let Some((address, port)) = address {
        let direct = async { Met::known(tcp::connect(address, port).await?, key).await };
        if relay.is_none() {
            return direct.await;
        }
        if let Ok(Ok(met)) = timeout(DIRECT, direct).await {
            return Ok(met);
        }
    }
    let (account, id) = relay.ok_or(Error::Away)?;
    let met = Met::known(account.relay(id).await?, key).await?;
    met.channel.sender.set_relayed();
    Ok(met)
}
