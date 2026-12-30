//! A real server on a random port, and apps that use it the way ours do.
#![allow(dead_code, reason = "each test file uses its own part of this")]
pub mod keys;

use base64::{Engine, prelude::BASE64_STANDARD};
use futures_util::{SinkExt, StreamExt};
use http_body_util::{BodyExt, Full};
use hyper::{HeaderMap, Request, body::Bytes};
use hyper_util::rt::TokioIo;
use p256::ecdsa::{self, SigningKey, signature::Signer};
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    collections::VecDeque,
    net::SocketAddr,
    path::PathBuf,
    sync::atomic::{AtomicU32, Ordering},
    time::Duration,
};
use tiptop_account::*;
use tiptop_server::{Config, serve};
use tokio::{
    net::{TcpListener, TcpStream},
    sync::oneshot,
    task::JoinHandle,
    time::timeout,
};
use tokio_tungstenite::{
    WebSocketStream, client_async,
    tungstenite::{Message, client::IntoClientRequest},
};

pub const HOST: &str = "accounts.test";
pub const OK: u16 = 200;

pub fn base64(bytes: impl AsRef<[u8]>) -> String {
    BASE64_STANDARD.encode(bytes)
}

pub fn bytes<const N: usize>(value: &Value) -> [u8; N] {
    BASE64_STANDARD
        .decode(value.as_str().unwrap())
        .unwrap()
        .try_into()
        .unwrap()
}

pub fn random<const N: usize>() -> [u8; N] {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).unwrap();
    bytes
}

// MARK: Server

pub struct Server {
    pub address: SocketAddr,
    pub database: PathBuf,
    stop: Option<oneshot::Sender<()>>,
    task: Option<JoinHandle<Result<(), String>>>,
}

/// An address for a server that is started a moment later. Not one that the system picks: it could give the same port to another test
/// before the server has it. It never picks from here: Linux starts at 32768, macOS and Windows at 49152.
#[allow(dead_code)]
pub fn free_address() -> std::net::SocketAddr {
    static TRIED: std::sync::atomic::AtomicU16 = std::sync::atomic::AtomicU16::new(0);
    loop {
        let next = TRIED.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        assert!(next < 1000, "no port is free");
        let port = 20000 + (std::process::id() % 10) as u16 * 1000 + next;
        let address = std::net::SocketAddr::from(([127, 0, 0, 1], port));
        if std::net::TcpListener::bind(address).is_ok() {
            return address;
        }
    }
}

pub fn new_database() -> PathBuf {
    static COUNT: AtomicU32 = AtomicU32::new(0);
    let name = format!(
        "tiptop-test-{}-{}.db",
        std::process::id(),
        COUNT.fetch_add(1, Ordering::Relaxed)
    );
    std::env::temp_dir().join(name)
}

impl Server {
    pub async fn start() -> Self {
        Self::start_with(|_| {}).await
    }

    pub async fn start_with(change: impl FnOnce(&mut Config)) -> Self {
        let mut config = Config::new(vec![HOST.into(), "also.test".into()], new_database());
        config.test_provider = true;
        // A busy computer is no reason to fail.
        config.answer_within = Duration::from_secs(600);
        change(&mut config);
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let database = config.database.clone();
        let (stop, stopped) = oneshot::channel::<()>();
        let task = tokio::spawn(serve(listener, config, async { drop(stopped.await) }));
        Server {
            address,
            database,
            stop: Some(stop),
            task: Some(task),
        }
    }

    pub async fn stop(mut self) -> PathBuf {
        drop(self.stop.take());
        self.task.take().unwrap().await.unwrap().unwrap();
        std::mem::take(&mut self.database)
    }

    pub async fn send(
        &self,
        method: &str,
        path: &str,
        token: &str,
        body: Option<Value>,
    ) -> (u16, Value) {
        let body = body.map(|body| body.to_string()).unwrap_or_default();
        self.send_raw(
            method,
            path,
            &[("authorization", &format!("Bearer {token}"))],
            body,
        )
        .await
    }

    pub async fn send_raw(
        &self,
        method: &str,
        path: &str,
        headers: &[(&str, &str)],
        body: String,
    ) -> (u16, Value) {
        let (status, _, body) = self
            .send_anywhere(method, &format!("/v1/{path}"), headers, body)
            .await;
        (status, serde_json::from_str(&body).unwrap_or(Value::Null))
    }

    /// Any path, and the answer with its headers, as text.
    pub async fn send_anywhere(
        &self,
        method: &str,
        path: &str,
        headers: &[(&str, &str)],
        body: String,
    ) -> (u16, HeaderMap, String) {
        let stream = TcpStream::connect(self.address).await.unwrap();
        let (mut client, connection) = hyper::client::conn::http1::handshake(TokioIo::new(stream))
            .await
            .unwrap();
        tokio::spawn(connection);
        let mut request = Request::builder()
            .method(method)
            .uri(path)
            .header("host", HOST);
        for (name, value) in headers {
            request = request.header(*name, *value);
        }
        let answer = client
            .send_request(request.body(Full::new(Bytes::from(body))).unwrap())
            .await
            .unwrap();
        let (status, headers) = (answer.status().as_u16(), answer.headers().clone());
        let body = answer.into_body().collect().await.unwrap().to_bytes();
        (status, headers, String::from_utf8_lossy(&body).into())
    }

    pub async fn challenge(&self) -> Nonce {
        let (status, answer) = self.send("POST", "challenge", "", None).await;
        assert_eq!(status, OK);
        bytes(&answer["nonce"])
    }

    /// Changes the database behind the server's back, for example to let time pass.
    pub fn sql(&self, sql: &str) {
        rusqlite::Connection::open(&self.database)
            .unwrap()
            .execute_batch(sql)
            .unwrap();
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        if !self.database.as_os_str().is_empty() {
            for end in ["", "-wal", "-shm"] {
                let _ = std::fs::remove_file(format!("{}{end}", self.database.display()));
            }
        }
    }
}

// MARK: Devices

pub struct Pair(pub SigningKey);

impl Pair {
    pub fn new() -> Self {
        Pair(SigningKey::from_slice(&random::<32>()).unwrap())
    }
    pub fn public(&self) -> Key {
        self.0
            .verifying_key()
            .to_sec1_point(false)
            .as_bytes()
            .try_into()
            .unwrap()
    }
    pub fn sign(&self, message: &[u8]) -> Signature {
        let signature: ecdsa::Signature = self.0.sign(message);
        signature.to_bytes().into()
    }
}

pub struct App {
    pub viewer: Pair,
    pub key: Pair,
    pub record: Vec<u8>,
    pub token: String,
    pub state: String,
    pub log: AccountLog,
}

impl App {
    pub fn new(name: &str, platform: Platform) -> Self {
        let (viewer, key) = (Pair::new(), Pair::new());
        let record = Record {
            viewer_key: viewer.public(),
            device_key: key.public(),
            name: name.into(),
            platform,
            look: None,
        };
        let record = record.write().unwrap();
        let log = AccountLog::new(Id([0; 16]));
        App {
            viewer,
            key,
            record,
            token: String::new(),
            state: String::new(),
            log,
        }
    }

    pub fn id(&self) -> Id {
        Id::of(&self.key.public())
    }

    pub fn sign_in_request(&self, host: &str, person: &str, nonce: &Nonce) -> Value {
        json!({
            "provider": "test",
            "idToken": json!({ "sub": person, "nonce": base64(nonce) }).to_string(),
            "nonce": base64(nonce),
            "device": base64(&self.record),
            "signature": base64(self.key.sign(&signin_message(host, nonce, &self.record))),
        })
    }

    pub async fn sign_in(&mut self, server: &Server, person: &str) {
        let nonce = server.challenge().await;
        let request = self.sign_in_request(HOST, person, &nonce);
        let (status, answer) = server.send("POST", "signin", "", Some(request)).await;
        assert_eq!(status, OK, "{answer}");
        assert_eq!(answer["deviceId"], self.id().to_string());
        self.token = answer["token"].as_str().unwrap().into();
        self.state = answer["state"].as_str().unwrap().into();
        self.log = AccountLog::new(Id::deserialize(&answer["account"]).unwrap());
    }

    pub async fn ask_token(&self, server: &Server) -> (u16, Value) {
        let nonce = server.challenge().await;
        let signature = self.key.sign(&token_message(HOST, &nonce));
        let request = json!({ "deviceId": self.id(), "nonce": base64(nonce), "signature": base64(signature) });
        server.send("POST", "token", "", Some(request)).await
    }

    pub async fn get(&self, server: &Server, path: &str) -> (u16, Value) {
        server.send("GET", path, &self.token, None).await
    }

    pub async fn post(&self, server: &Server, path: &str, body: Value) -> (u16, Value) {
        server.send("POST", path, &self.token, Some(body)).await
    }

    pub fn entry(&self, change: Change) -> Entry {
        let body = self.log.write(&change, 0);
        Entry {
            signature: self.viewer.sign(&entry_message(&body)),
            signer: self.viewer.public(),
            body,
        }
    }

    /// Writes an entry the way an app does, and expects it to be accepted.
    pub async fn change(&mut self, server: &Server, change: Change<'_>) {
        self.read(server).await;
        let entry = self.entry(change);
        self.log.append(entry.clone()).unwrap();
        assert_eq!(
            self.post(server, "entries", json!(entry)).await,
            (OK, json!({}))
        );
    }

    /// Fetches what is new and checks it.
    pub async fn read(&mut self, server: &Server) {
        if self.state == "new" {
            return;
        }
        let after = self.log.entries().len() as i64 - 1;
        let (status, answer) = self.get(server, &format!("entries?after={after}")).await;
        assert_eq!(status, OK, "{answer}");
        for entry in Vec::<Entry>::deserialize(&answer["entries"]).unwrap() {
            self.log.append(entry).unwrap();
        }
    }

    /// The first device of an account. Returns the recovery code.
    pub async fn start(&mut self, server: &Server, person: &str) -> RecoveryCode {
        self.sign_in(server, person).await;
        assert_eq!(self.state, "new");
        let code = RecoveryCode::new(&random());
        let record = self.record.clone();
        self.change(
            server,
            Change::Start {
                record: &record,
                recovery_key: &code.key().public(),
            },
        )
        .await;
        self.state = "active".into();
        code
    }

    pub async fn delete_account(&self, server: &Server) {
        let nonce = server.challenge().await;
        let message = delete_message(HOST, &nonce, self.log.account());
        let signature = self.viewer.sign(&message);
        let request = json!({ "nonce": base64(nonce), "signature": base64(signature) });
        let deleted = server.send("DELETE", "account", &self.token, Some(request));
        assert_eq!(deleted.await, (OK, json!({})));
    }

    pub async fn ask_to_join(&self, server: &Server, nonce: &Nonce) -> String {
        let commit = join_commit(nonce, &self.record);
        let (status, answer) = self
            .post(server, "joins", json!({ "commit": base64(commit) }))
            .await;
        assert_eq!(status, OK, "{answer}");
        answer["id"].as_str().unwrap().into()
    }

    pub async fn answer(&self, server: &Server, join: &str, nonce: &Nonce) -> (u16, Value) {
        let answer = json!({ "nonce": base64(nonce), "head": base64(self.log.head()) });
        self.post(server, &format!("joins/{join}/answer"), answer)
            .await
    }

    pub async fn reveal(&self, server: &Server, join: &str, nonce: &Nonce) -> (u16, Value) {
        let reveal = json!({ "nonce": base64(nonce), "device": base64(&self.record) });
        self.post(server, &format!("joins/{join}/reveal"), reveal)
            .await
    }

    pub async fn join(&self, server: &Server, id: &str) -> Value {
        let (status, answer) = self.get(server, "joins").await;
        assert_eq!(status, OK);
        answer["joins"]
            .as_array()
            .unwrap()
            .iter()
            .find(|join| join["id"] == id)
            .cloned()
            .unwrap_or(Value::Null)
    }

    /// Signs `new` in to the same account and approves it, without looking at codes.
    pub async fn add(&mut self, server: &Server, new: &mut App, person: &str) {
        new.sign_in(server, person).await;
        assert_eq!(new.state, "pending");
        let record = new.record.clone();
        self.change(server, Change::Add { record: &record }).await;
        new.state = "active".into();
        new.read(server).await;
    }

    pub async fn socket(&self, server: &Server, path: &str) -> Result<Socket, u16> {
        Socket::open(server, path, &self.token).await
    }

    /// Connects, and waits until the server has noted it. It says "connected" a moment before that, and a hint in between
    /// goes to nobody. Our apps don't miss one: they wait for the answer to a ping, and look at everything then.
    pub async fn live(&self, server: &Server) -> Socket {
        self.try_live(server).await.expect("not let in")
    }

    /// Or the close code, when the server doesn't let it in.
    pub async fn try_live(&self, server: &Server) -> Result<Socket, u16> {
        let mut live = self.socket(server, "live").await.unwrap();
        loop {
            let message = timeout(SOON, live.0.next()).await.expect("never let in");
            match message.expect("closed").unwrap() {
                // The first one comes once the server has let it in.
                Message::Ping(_) => return Ok(live),
                Message::Close(frame) => return Err(frame.map_or(0, |frame| frame.code.into())),
                message => live.1.push_back(message),
            }
        }
    }

    /// Connects and says that it can be opened.
    pub async fn host(&self, server: &Server) -> Socket {
        let mut live = self.live(server).await;
        live.send(Message::text(r#"{"hosting":true}"#)).await;
        for _ in 0..200 {
            let (_, answer) = self.get(server, "devices").await;
            let devices = answer["devices"].as_array().unwrap();
            if devices
                .iter()
                .any(|device| device["id"] == self.id().to_string() && device["hosting"] == true)
            {
                return live;
            }
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
        panic!("never became a host");
    }
}

// MARK: WebSockets

/// And what came while it waited to be let in.
pub struct Socket(pub WebSocketStream<TcpStream>, VecDeque<Message>);

const SOON: Duration = Duration::from_secs(5);

impl Socket {
    pub async fn open(server: &Server, path: &str, token: &str) -> Result<Self, u16> {
        let mut request = format!("ws://{}/v1/{path}", server.address)
            .into_client_request()
            .unwrap();
        request
            .headers_mut()
            .insert("authorization", format!("Bearer {token}").parse().unwrap());
        let stream = TcpStream::connect(server.address).await.unwrap();
        match client_async(request, stream).await {
            Ok((socket, _)) => Ok(Socket(socket, VecDeque::new())),
            Err(tokio_tungstenite::tungstenite::Error::Http(answer)) => {
                Err(answer.status().as_u16())
            }
            Err(error) => panic!("{error}"),
        }
    }

    pub async fn send(&mut self, message: Message) {
        self.0.send(message).await.unwrap();
    }

    /// The next message that isn't a ping or pong. None once closed.
    pub async fn next(&mut self) -> Option<Message> {
        if let Some(message) = self.1.pop_front() {
            return Some(message);
        }
        loop {
            let message = timeout(SOON, self.0.next()).await.expect("nothing came");
            match message? {
                Ok(Message::Ping(_) | Message::Pong(_)) => {}
                Ok(message) => return Some(message),
                Err(_) => return None,
            }
        }
    }

    /// Skips other hints until this one.
    pub async fn hint(&mut self, changed: &str) {
        loop {
            let message = self.next().await.expect("closed");
            let hint: Value = serde_json::from_str(message.to_text().unwrap()).unwrap();
            if hint["changed"] == changed {
                return;
            }
        }
    }

    pub async fn call(&mut self) -> String {
        loop {
            let message = self.next().await.expect("closed");
            let hint: Value = serde_json::from_str(message.to_text().unwrap()).unwrap();
            if let Some(call) = hint["call"].as_str() {
                return call.into();
            }
        }
    }

    /// Everything that comes until the server closes, and its close code.
    pub async fn closed(&mut self) -> (Vec<Message>, u16) {
        let mut messages = vec![];
        loop {
            match self.next().await {
                Some(Message::Close(frame)) => {
                    return (messages, frame.map_or(0, |frame| frame.code.into()));
                }
                Some(message) => messages.push(message),
                None => return (messages, 0),
            }
        }
    }

    /// Hints that come within a moment.
    pub async fn quiet(&mut self) -> Vec<String> {
        let early = self.1.drain(..);
        let mut hints: Vec<_> = early.map(|message| message.to_string()).collect();
        while let Ok(Some(Ok(message))) = timeout(Duration::from_millis(150), self.0.next()).await {
            if let Message::Text(text) = message {
                hints.push(text.to_string());
            }
        }
        hints
    }
}
