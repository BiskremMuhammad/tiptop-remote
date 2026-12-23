//! TCP, set up for low delay and for noticing a dead network. Same settings as `NetworkStream` in Swift.

use std::{io::Result, time::Duration};

use socket2::{SockRef, TcpKeepalive};
use tokio::{net::TcpStream, time::timeout};

use crate::error::Error;

pub async fn connect(address: &str, port: u16) -> std::result::Result<TcpStream, Error> {
    connect_within(Duration::from_secs(10), address, port).await
}

pub(crate) async fn connect_within(
    limit: Duration,
    address: &str,
    port: u16,
) -> std::result::Result<TcpStream, Error> {
    let unreachable = |why: String| Error::Unreachable { why };
    let stream = timeout(limit, TcpStream::connect((address, port)))
        .await
        .map_err(|_| unreachable("it didn't answer".into()))?
        .map_err(|error| unreachable(error.to_string()))?;
    prepare(&stream).map_err(|error| unreachable(error.to_string()))?;
    Ok(stream)
}

/// For connections a host accepted. [`connect`] does it by itself.
pub fn prepare(stream: &TcpStream) -> Result<()> {
    stream.set_nodelay(true)?;
    let keepalive = TcpKeepalive::new()
        .with_time(Duration::from_secs(5))
        .with_interval(Duration::from_secs(2))
        .with_retries(4);
    SockRef::from(stream).set_tcp_keepalive(&keepalive)
}
