//! How to reach the account server. Nothing it says is believed without a signature: see `packages/protocol/ACCOUNT.md`.

use std::{
    future::poll_fn,
    net::IpAddr,
    sync::{Mutex, MutexGuard, PoisonError},
    time::{Duration, Instant},
};

use bytes::{Bytes, BytesMut};
use http_body_util::{BodyExt, Full, Limited};
use hyper::{
    Method, Request, Uri,
    header::{AUTHORIZATION, CONTENT_TYPE, HeaderValue},
};
use hyper_rustls::{HttpsConnector, HttpsConnectorBuilder, MaybeHttpsStream};
use hyper_util::{
    client::legacy::{Client, connect::HttpConnector},
    rt::{TokioExecutor, TokioIo},
};
use serde::{Deserialize, de::DeserializeOwned};
use serde_json::Value;
use tiptop_account::Platform;
use tokio::{net::TcpStream, time::timeout};
use tokio_tungstenite::{
    WebSocketStream, client_async_with_config,
    tungstenite::{Error as SocketError, client::IntoClientRequest, protocol::WebSocketConfig},
};
use tower_service::Service;

use super::{AccountProblem, Fault};

pub(super) type Socket = WebSocketStream<TokioIo<MaybeHttpsStream<TokioIo<TcpStream>>>>;

/// The largest message either WebSocket carries.
pub(super) const LARGEST_MESSAGE: usize = 64 * 1024;
/// The list comes in pages of about 64 KiB.
const LARGEST_REPLY: usize = 1024 * 1024;
const APP: &str = "tiptop-app";
const PATIENCE: Duration = Duration::from_secs(15);
/// Tokens last an hour.
const TOKEN_LIFE: Duration = Duration::from_secs(45 * 60);

pub(super) fn socket_config() -> WebSocketConfig {
    WebSocketConfig::default()
        // Whatever is in here waits unread, so it is small.
        .read_buffer_size(LARGEST_MESSAGE / 4)
        // Every message leaves at once.
        .write_buffer_size(0)
        .max_write_buffer_size(4 * LARGEST_MESSAGE)
        .max_message_size(Some(LARGEST_MESSAGE))
        .max_frame_size(Some(LARGEST_MESSAGE))
}

pub(super) struct Server {
    /// Such as `https://api.example.com`, without a slash at the end.
    pub url: String,
    /// Its name as signatures give it: without a port.
    pub host: String,
    connector: HttpsConnector<HttpConnector>,
    client: Client<HttpsConnector<HttpConnector>, Full<Bytes>>,
    token: Mutex<Option<(String, Instant)>>,
    /// What this app says about itself, see [`app_name`].
    app: Option<HeaderValue>,
}

/// Whether this address can only be this device or its own network.
pub(super) fn is_local(host: &str) -> bool {
    match host.parse() {
        Ok(IpAddr::V4(v4)) => v4.is_loopback() || v4.is_private(),
        Ok(IpAddr::V6(v6)) => v6.is_loopback(),
        Err(_) => host == "localhost" || host.ends_with(".local"),
    }
}

/// The host in a server's address, if the address is one we may use: plain HTTP is only for development.
pub(crate) fn safe_host(url: &str) -> Option<String> {
    let uri: Uri = url.parse().ok()?;
    if uri.authority()?.as_str().contains('@') || uri.query().is_some() {
        return None;
    }
    let host = uri.host()?.trim_matches(['[', ']']).to_owned();
    match uri.scheme_str()? {
        "https" => Some(host),
        "http" if is_local(&host) => Some(host),
        _ => None,
    }
}

impl Server {
    /// `None` if the address isn't safe to use.
    pub fn new(url: &str, app: Option<HeaderValue>) -> Option<Self> {
        let url = url.trim_end_matches('/');
        let host = safe_host(url)?;
        let mut tcp = HttpConnector::new();
        tcp.enforce_http(false);
        tcp.set_nodelay(true);
        tcp.set_connect_timeout(Some(Duration::from_secs(10)));
        let tls = HttpsConnectorBuilder::new()
            .with_provider_and_webpki_roots(rustls::crypto::aws_lc_rs::default_provider())
            .ok()?;
        let tls = if url.starts_with("https") {
            tls.https_only()
        } else {
            tls.https_or_http()
        };
        let connector = tls.enable_http1().wrap_connector(tcp);
        let client = Client::builder(TokioExecutor::new())
            // Shorter than any network in between forgets a silent connection.
            .pool_idle_timeout(Duration::from_secs(20))
            .pool_timer(hyper_util::rt::TokioTimer::new())
            .build(connector.clone());
        Some(Self {
            url: url.into(),
            host,
            connector,
            client,
            token: Mutex::new(None),
            app,
        })
    }

    pub fn use_token(&self, token: Option<String>) {
        *self.lock() = token.map(|token| (token, Instant::now()));
    }

    pub fn token(&self) -> Option<String> {
        self.lock().as_ref().map(|(token, _)| token.clone())
    }

    pub fn token_is_fresh(&self) -> bool {
        self.lock()
            .as_ref()
            .is_some_and(|(_, since)| since.elapsed() < TOKEN_LIFE)
    }

    fn lock(&self) -> MutexGuard<'_, Option<(String, Instant)>> {
        self.token.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Whether the server knows this address.
    pub async fn has(&self, path: &str) -> Result<bool, Fault> {
        match self.send(Method::GET, path, None, None).await {
            Ok(_) => Ok(true),
            Err(fault) if fault.is_refusal(404) => Ok(false),
            Err(fault) => Err(fault),
        }
    }

    /// One request. `path` is what follows `/v1/`.
    pub async fn call<T: DeserializeOwned>(
        &self,
        method: Method,
        path: &str,
        body: Option<&Value>,
        token: Option<String>,
    ) -> Result<T, Fault> {
        let reply = self.send(method, path, body, token).await?;
        serde_json::from_slice(&reply).map_err(|_| Fault::server("reply"))
    }

    async fn send(
        &self,
        method: Method,
        path: &str,
        body: Option<&Value>,
        token: Option<String>,
    ) -> Result<BytesMut, Fault> {
        let mut request = Request::builder()
            .method(method)
            .uri(format!("{}/v1/{path}", self.url));
        if let Some(token) = token {
            request = request.header(AUTHORIZATION, bearer(&token)?);
        }
        // Nowhere else: a token lasts an hour, so the server never needs it more often.
        if let ("signin" | "token", Some(app)) = (path, &self.app) {
            request = request.header(APP, app);
        }
        if body.is_some() {
            request = request.header(CONTENT_TYPE, "application/json");
        }
        let body = body.map(Value::to_string).unwrap_or_default();
        let request = request
            .body(Full::new(body.into()))
            .map_err(|_| Fault::server("request"))?;

        let reply = timeout(PATIENCE, self.client.request(request))
            .await
            .map_err(|_| Fault::Lost)?
            .map_err(|error| match error.is_connect() {
                true => Fault::OFFLINE,
                false => Fault::Lost,
            })?;
        let status = reply.status().as_u16();
        let (mut body, mut bytes) = (reply.into_body(), BytesMut::new());
        while let Some(part) = timeout(PATIENCE, body.frame())
            .await
            .map_err(|_| Fault::Lost)?
        {
            if let Ok(part) = part.map_err(|_| Fault::Lost)?.into_data() {
                if bytes.len() + part.len() > LARGEST_REPLY {
                    return Err(Fault::server("reply"));
                }
                bytes.extend_from_slice(&part);
            }
        }
        if (200..300).contains(&status) {
            Ok(bytes)
        } else {
            Err(refusal(status, &bytes))
        }
    }

    /// A picture from somewhere else, without telling them anything. `None` if it isn't there or too large.
    pub async fn picture(&self, address: &str, largest: usize) -> Option<Vec<u8>> {
        let request = Request::get(address).body(Full::default()).ok()?;
        let fetch = async {
            let reply = self.client.request(request).await.ok()?;
            if !reply.status().is_success() {
                return None;
            }
            let body = Limited::new(reply.into_body(), largest);
            Some(body.collect().await.ok()?.to_bytes().to_vec())
        };
        timeout(PATIENCE, fetch).await.ok()?
    }

    /// Opens a WebSocket with the current token, such as `live`.
    pub async fn socket(&self, path: &str) -> Result<Socket, Fault> {
        let address = format!("{}/v1/{path}", self.url);
        let uri: Uri = address.parse().map_err(|_| Fault::server("request"))?;
        // http becomes ws, and https becomes wss.
        let mut request = address
            .replacen("http", "ws", 1)
            .into_client_request()
            .map_err(|_| Fault::server("request"))?;
        if let Some(token) = self.token() {
            request.headers_mut().insert(AUTHORIZATION, bearer(&token)?);
        }
        let config = socket_config();
        let mut connector = self.connector.clone();
        let open = async move {
            poll_fn(|context| connector.poll_ready(context))
                .await
                .map_err(|_| Fault::OFFLINE)?;
            let stream = connector.call(uri).await.map_err(|_| Fault::OFFLINE)?;
            client_async_with_config(request, TokioIo::new(stream), Some(config))
                .await
                .map(|(socket, _)| socket)
                .map_err(|error| match error {
                    SocketError::Http(reply) => refusal(
                        reply.status().as_u16(),
                        reply.body().as_deref().unwrap_or_default(),
                    ),
                    _ => Fault::OFFLINE,
                })
        };
        timeout(PATIENCE, open).await.map_err(|_| Fault::OFFLINE)?
    }
}

/// The version of this app, as `ACCOUNT.md` has it: `android 0.26.1229 1061`. `None` if that isn't a version.
pub(super) fn app_name(platform: Platform, version: &str, build: u64) -> Option<HeaderValue> {
    let is_version = (1..=20).contains(&version.len())
        && version
            .bytes()
            .all(|byte| byte.is_ascii_digit() || byte == b'.');
    if !is_version {
        return None;
    }
    let platform = match platform {
        Platform::Mac => "mac",
        Platform::Windows => "windows",
        Platform::Linux => "linux",
        Platform::Ios => "ios",
        Platform::Android => "android",
    };
    HeaderValue::from_str(&format!("{platform} {version} {build}")).ok()
}

fn bearer(token: &str) -> Result<HeaderValue, Fault> {
    let mut value =
        HeaderValue::from_str(&format!("Bearer {token}")).map_err(|_| Fault::server("token"))?;
    value.set_sensitive(true);
    Ok(value)
}

fn refusal(status: u16, body: &[u8]) -> Fault {
    #[derive(Deserialize)]
    struct Failure {
        error: String,
    }
    if status == 429 {
        return Fault::Problem(AccountProblem::Busy);
    }
    let code = serde_json::from_slice(body).map(|Failure { error }| error);
    Fault::Refused {
        status,
        code: code.unwrap_or_default().chars().take(40).collect(),
    }
}

#[cfg(test)]
mod tests {
    use tokio::{
        io::{AsyncReadExt, AsyncWriteExt},
        net::TcpListener,
    };

    use super::*;

    #[tokio::test]
    async fn an_answer_without_end_is_cut_off() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let endless = tokio::spawn(async move {
            let (mut app, _) = listener.accept().await.unwrap();
            let _ = app.read(&mut [0; 4096]).await;
            let head = b"HTTP/1.1 200 OK\r\ncontent-type: application/json\r\n\r\n";
            app.write_all(head).await.unwrap();
            let (part, mut sent) = (vec![b' '; 64 * 1024], 0);
            while app.write_all(&part).await.is_ok() {
                sent += part.len();
            }
            sent
        });
        let server = Server::new(&url, None).unwrap();
        let answer = server.call::<Value>(Method::GET, "joins", None, None).await;
        assert_eq!(answer, Err(Fault::server("reply")));
        // What it got rid of beyond that was only on its way, in the system's buffers.
        let sent = timeout(PATIENCE, endless)
            .await
            .expect("it hung up")
            .unwrap();
        assert!(sent < 16 * LARGEST_REPLY, "{sent}");
    }

    #[test]
    fn an_app_says_its_version_and_nothing_else() {
        let says = |version| app_name(Platform::Android, version, 1061);
        assert_eq!(says("0.26.1229").unwrap(), "android 0.26.1229 1061");
        for wrong in ["", "0.26 beta", "0.26\r\nHost: a", "123456789.123456789.1"] {
            assert_eq!(says(wrong), None, "{wrong}");
        }
    }

    #[test]
    fn plain_http_stays_on_this_network() {
        for (url, host) in [
            ("https://api.example.com", "api.example.com"),
            ("https://api.example.com:8443/", "api.example.com"),
            ("http://127.0.0.1:8080", "127.0.0.1"),
            ("http://[::1]:8080", "::1"),
            ("http://localhost", "localhost"),
            ("http://studio.local:8080", "studio.local"),
            ("http://10.0.2.2:8080", "10.0.2.2"),
            ("http://172.31.0.1", "172.31.0.1"),
        ] {
            assert_eq!(safe_host(url).as_deref(), Some(host), "{url}");
        }
        for url in [
            "http://api.example.com",
            "http://172.32.0.1",
            "http://8.8.8.8",
            "http://127.0.0.1.example.com",
            "https://me@api.example.com",
            "ftp://127.0.0.1",
            "api.example.com",
            "/",
            "",
        ] {
            assert_eq!(safe_host(url), None, "{url}");
        }
    }
}
