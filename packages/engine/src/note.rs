//! Brings the weekly note to the account server. What is in it and when it goes, the app decides: `packages/protocol/NOTE.md`.
//!
//! On a connection of its own, because the server must not see whose it is. So nothing here is shared with the account's: no
//! token, no cookie, no open connection. And nothing says which app or system this is.

use std::time::Duration;

use bytes::Bytes;
use http_body_util::Full;
use hyper::{Request, header::CONTENT_TYPE};
use tokio::time::timeout;

use crate::{account::safe_host, newest::client};

const PATIENCE: Duration = Duration::from_secs(15);
/// The server takes no more.
const LARGEST: usize = 1024;

/// Once. Whatever the answer is, or if there is none, it doesn't matter. `server`: as for the account, so plain HTTP only
/// reaches one on this network.
pub(crate) async fn send(server: &str, note: String) {
    let server = server.trim_end_matches('/');
    if note.len() > LARGEST || safe_host(server).is_none() {
        return;
    }
    let Some(client) = client(server.starts_with("https")) else {
        return;
    };
    let request = Request::post(format!("{server}/v1/note"))
        .header(CONTENT_TYPE, "application/json")
        .body(Full::new(Bytes::from(note)));
    if let Ok(request) = request {
        // The client follows no redirect, and with it the connection ends.
        let _ = timeout(PATIENCE, client.request(request)).await;
    }
}

#[cfg(test)]
mod tests {
    use tokio::{
        io::{AsyncReadExt, AsyncWriteExt},
        net::TcpListener,
    };

    use super::*;

    const SHORT: Duration = Duration::from_millis(200);

    #[tokio::test]
    async fn the_request_says_nothing_about_the_person_and_comes_once() {
        for status in ["200 OK", "307 Away", "429 Too Many", "503 Closed"] {
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let host = listener.local_addr().unwrap().to_string();
            let server = tokio::spawn(async move {
                let (mut app, _) = listener.accept().await.unwrap();
                let mut asked = Vec::new();
                while !asked.ends_with(b"{}") {
                    assert_ne!(app.read_buf(&mut asked).await.unwrap(), 0);
                }
                let answer = format!(
                    "HTTP/1.1 {status}\r\nlocation: /elsewhere\r\nset-cookie: a=b\r\ncontent-length: 0\r\n\r\n"
                );
                app.write_all(answer.as_bytes()).await.unwrap();
                // Nothing more comes, neither here nor on another connection, and this one ends.
                assert_eq!(app.read_buf(&mut asked).await.unwrap_or(0), 0);
                assert!(timeout(SHORT, listener.accept()).await.is_err());
                String::from_utf8(asked).unwrap()
            });
            send(&format!("http://{host}/"), "{}".into()).await;
            let asked = server.await.unwrap();
            let (head, body) = asked.split_once("\r\n\r\n").unwrap();
            let mut lines: Vec<&str> = head.split("\r\n").collect();
            assert_eq!(lines.remove(0), "POST /v1/note HTTP/1.1");
            lines.sort_unstable();
            let host = format!("host: {host}");
            let all = ["content-length: 2", "content-type: application/json", &host];
            assert_eq!((lines.as_slice(), body), (all.as_slice(), "{}"));
        }
    }

    #[tokio::test]
    async fn nothing_goes_to_a_wrong_address_and_nothing_too_large() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let host = listener.local_addr().unwrap();
        send(&format!("http://me@{host}"), "{}".into()).await;
        send(&format!("http://{host}?a=b"), "{}".into()).await;
        send(&format!("http://{host}"), " ".repeat(LARGEST + 1)).await;
        send("http://example.com", "{}".into()).await;
        send("", "{}".into()).await;
        assert!(timeout(SHORT, listener.accept()).await.is_err());
    }
}
