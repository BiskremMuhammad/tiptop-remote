//! TCP, set up for low delay and for noticing a dead network. Same settings as `NetworkStream` in Swift.

use std::{
    io::Result,
    net::{Ipv4Addr, Ipv6Addr, SocketAddr},
    time::Duration,
};

use socket2::{Domain, Protocol, SockRef, Socket, TcpKeepalive, Type};
use tokio::{
    net::{TcpListener, TcpStream},
    time::timeout,
};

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

/// Listens on IPv6 and IPv4 at once, or only on IPv4 where the other is turned off. Must run inside a tokio runtime.
pub(crate) fn listen(port: u16) -> Result<TcpListener> {
    let open = |domain, address: SocketAddr| {
        let socket = Socket::new(domain, Type::STREAM, Some(Protocol::TCP))?;
        if domain == Domain::IPV6 {
            socket.set_only_v6(false)?;
        }
        // Lets it start again right after it was turned off. On Windows it would let other programs take the port.
        #[cfg(not(windows))]
        socket.set_reuse_address(true)?;
        socket.set_nonblocking(true)?;
        socket.bind(&address.into())?;
        socket.listen(16)?;
        TcpListener::from_std(socket.into())
    };
    open(Domain::IPV6, (Ipv6Addr::UNSPECIFIED, port).into())
        .or_else(|_| open(Domain::IPV4, (Ipv4Addr::UNSPECIFIED, port).into()))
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
