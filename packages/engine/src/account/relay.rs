//! Bytes through the server's relay, for devices that can't reach each other directly.
//! The server passes them on and can't read them: the whole protocol, encryption included, runs inside.

use std::{pin::pin, time::Duration};

use bytes::BytesMut;
use futures_util::{SinkExt, StreamExt};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt, DuplexStream, duplex, split},
    time::timeout,
};
use tokio_tungstenite::tungstenite::Message;

use super::server::{LARGEST_MESSAGE, Socket};

/// Use it like a TCP connection.
pub type RelayStream = DuplexStream;

/// The network took nothing for this long, so it is gone.
const STUCK: Duration = Duration::from_secs(30);
/// How long the other side gets to say goodbye too.
const GOODBYE: Duration = Duration::from_secs(2);

/// Reads the socket on its own, because the server closes one that doesn't answer its pings, and people take their time.
/// Neither direction holds more than one buffer: a slow receiver slows the sender down.
pub(super) fn open(socket: Socket) -> RelayStream {
    let (near, far) = duplex(LARGEST_MESSAGE);
    let (mut from_app, mut to_app) = split(far);
    let (mut to_server, mut from_server) = socket.split();
    tokio::spawn(async move {
        let out = async {
            let mut buffer = BytesMut::new();
            while let Ok(1..) = from_app.read_buf(&mut buffer).await {
                while !buffer.is_empty() {
                    let part = buffer.split_to(buffer.len().min(LARGEST_MESSAGE)).freeze();
                    let sent = timeout(STUCK, to_server.send(Message::Binary(part))).await;
                    if !matches!(sent, Ok(Ok(()))) {
                        return;
                    }
                }
            }
            // The app is done. Everything it sent goes out before this.
            let _ = timeout(GOODBYE, to_server.close()).await;
        };
        let mut into = pin!(async {
            while let Some(Ok(message)) = from_server.next().await {
                match message {
                    Message::Binary(bytes) if to_app.write_all(&bytes).await.is_ok() => {}
                    Message::Ping(_) | Message::Pong(_) => {}
                    _ => break,
                }
            }
        });
        tokio::select! {
            () = &mut into => {}
            () = out => { let _ = timeout(GOODBYE, into).await; }
        }
    });
    near
}
