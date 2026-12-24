//! Bytes through the server's relay, for devices that can't reach each other directly.
//! The server passes them on and can't read them: the whole protocol, encryption included, runs inside.

use std::{pin::pin, time::Duration};

use bytes::BytesMut;
use futures_util::{SinkExt, StreamExt};
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, DuplexStream, duplex, split},
    time::timeout,
};
use tokio_tungstenite::{WebSocketStream, tungstenite::Message};

use super::server::LARGEST_MESSAGE;

/// Use it like a TCP connection.
pub type RelayStream = DuplexStream;

/// The network took nothing for this long, so it is gone.
const STUCK: Duration = Duration::from_secs(30);
/// How long the other side gets to say goodbye too.
const GOODBYE: Duration = Duration::from_secs(2);

/// Reads the socket on its own, because the server closes one that doesn't answer its pings, and people take their time.
/// Neither direction holds more than this and one message: a slow receiver slows the sender down. That is less than the 128 KiB
/// that `ACCOUNT.md` allows a stranger, so it needs no other limit for them.
pub(super) fn open<S>(socket: WebSocketStream<S>) -> RelayStream
where
    S: AsyncRead + AsyncWrite + Unpin + Send + 'static,
{
    let (near, far) = duplex(LARGEST_MESSAGE / 2);
    let (mut from_app, mut to_app) = split(far);
    let (mut to_server, mut from_server) = socket.split();
    tokio::spawn(async move {
        let out = async {
            let mut buffer = BytesMut::new();
            // Reading takes as much as there is room for, and an empty buffer makes room for only 64 bytes by itself.
            while let Ok(1..) = {
                buffer.reserve(LARGEST_MESSAGE);
                from_app.read_buf(&mut buffer).await
            } {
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

#[cfg(test)]
mod tests {
    use tokio_tungstenite::tungstenite::protocol::Role;

    use super::*;
    use crate::account::server::socket_config;

    /// Our end, and whatever sits at the other one. The wire between them holds almost nothing.
    async fn relay() -> (RelayStream, WebSocketStream<DuplexStream>) {
        let (near, far) = duplex(1024);
        let near = WebSocketStream::from_raw_socket(near, Role::Client, Some(socket_config()));
        let far = WebSocketStream::from_raw_socket(far, Role::Server, None);
        (open(near.await), far.await)
    }

    #[tokio::test]
    async fn only_a_little_waits_until_it_is_read() {
        let (mut near, mut far) = relay().await;
        let (piece, mut sent) = (vec![7; 8 * 1024], 0);
        while let Ok(result) = timeout(
            Duration::from_millis(500),
            far.send(Message::binary(piece.clone())),
        )
        .await
        {
            result.unwrap();
            sent += piece.len();
            assert!(sent <= 128 * 1024, "it takes everything it is given");
        }
        assert!(sent >= 32 * 1024);
        // Nothing was lost, and it goes on.
        let mut all = vec![0; sent];
        near.read_exact(&mut all).await.unwrap();
        assert!(all.iter().all(|byte| *byte == 7));
    }

    /// The server counts every message as somewhat larger than it is.
    #[tokio::test]
    async fn a_picture_goes_out_in_few_messages() {
        let (mut near, mut far) = relay().await;
        let sending = tokio::spawn(async move {
            near.write_all(&vec![7; 200_000]).await.unwrap();
            near
        });
        let (mut messages, mut size) = (0, 0);
        while size < 200_000 {
            size += far.next().await.unwrap().unwrap().into_data().len();
            messages += 1;
        }
        assert!(messages <= 10, "{messages}");
        drop(sending.await);
    }

    #[tokio::test]
    async fn what_was_sent_before_leaving_still_arrives() {
        let (mut near, mut far) = relay().await;
        far.send(Message::binary(b"denied".to_vec())).await.unwrap();
        let leaving = tokio::spawn(async move { far.close(None).await });
        let mut last = vec![];
        near.read_to_end(&mut last).await.unwrap();
        assert_eq!(last, b"denied");
        drop(near);
        let _ = leaving.await;
    }
}
