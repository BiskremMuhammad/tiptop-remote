//! TCP, set up for low delay and for noticing a dead network. Same settings as `NetworkStream` in Swift.

use std::{
    io::{ErrorKind, Result},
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

/// Listens on IPv6 and IPv4 at once, or only on IPv4 where this computer has no IPv6. Must run inside a tokio runtime.
pub(crate) fn listen(port: u16) -> Result<TcpListener> {
    let open = |socket: Socket, address: SocketAddr| {
        // Lets it start again right after it was turned off. On Windows it would let other programs take the port. `SO_EXCLUSIVEADDRUSE`
        // there would do the opposite: whoever keeps an old connection from ending also keeps this from starting again.
        #[cfg(not(windows))]
        socket.set_reuse_address(true)?;
        socket.set_nonblocking(true)?;
        socket.bind(&address.into())?;
        socket.listen(16)?;
        TcpListener::from_std(socket.into())
    };
    let socket = |domain| Socket::new(domain, Type::STREAM, Some(Protocol::TCP));
    let both = socket(Domain::IPV6).and_then(|socket| socket.set_only_v6(false).map(|()| socket));
    if let Ok(both) = both {
        match open(both, (Ipv6Addr::UNSPECIFIED, port).into()) {
            Err(error) if error.kind() == ErrorKind::AddrNotAvailable => {}
            // When the port is taken, Windows would still give it to us for IPv4, and nobody would ever arrive.
            result => return result,
        }
    }
    open(socket(Domain::IPV4)?, (Ipv4Addr::UNSPECIFIED, port).into())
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

#[cfg(test)]
mod tests {
    use super::*;

    /// Otherwise the app says that this computer can be opened while another program gets the visitors.
    #[tokio::test]
    async fn a_port_is_only_given_once() {
        let first = listen(0).unwrap();
        let port = first.local_addr().unwrap().port();
        for _ in 0..3 {
            assert!(listen(port).is_err());
        }
        drop(first);
        assert!(listen(port).is_ok());
    }
}
