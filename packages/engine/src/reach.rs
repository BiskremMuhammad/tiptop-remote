//! The way to another device: straight over this network when possible, else through the server's relay.

use std::time::Duration;

use tokio::io::{AsyncRead, AsyncWrite};

use crate::{AccountService, error::Error, tcp};

/// How long the local network gets when there is another way.
const LOCAL: Duration = Duration::from_secs(3);

pub trait Stream: AsyncRead + AsyncWrite + Send + Unpin {}
impl<S: AsyncRead + AsyncWrite + Send + Unpin> Stream for S {}

/// `address`: where the device was found on this network. `relay`: the account it is on, and its id.
/// Whoever answers still has to prove who it is.
pub async fn reach(
    address: Option<(&str, u16)>,
    relay: Option<(&AccountService, &str)>,
) -> Result<Box<dyn Stream>, Error> {
    let relay = relay.filter(|(account, id)| account.is_ready(id));
    if let Some((address, port)) = address {
        let direct = match relay {
            Some(_) => tcp::connect_within(LOCAL, address, port).await,
            None => tcp::connect(address, port).await,
        };
        match direct {
            Ok(stream) => return Ok(Box::new(stream)),
            Err(error) if relay.is_none() => return Err(error),
            Err(_) => {}
        }
    }
    let (account, id) = relay.ok_or(Error::Away)?;
    Ok(Box::new(account.relay(id).await?))
}
