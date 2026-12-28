//! Rings the devices of an account through Apple and Google when a new device asks to be added.
//!
//! What is sent is the same for everybody and says nothing about anybody. No address, key or signature may get into a log or an error.
mod google;

use crate::{
    config::{PushService, PushServices},
    error::Result,
    store::{self, Reach, Service, Store},
};
use axum::{
    body::{Body, to_bytes},
    http::{HeaderValue, Method, Request, StatusCode, header::AUTHORIZATION},
};
use hyper::client::conn::http2::{Builder, SendRequest};
use hyper_util::rt::{TokioExecutor, TokioIo};
use jsonwebtoken::{Algorithm, Header};
use serde::Deserialize;
use serde_json::json;
use std::{
    collections::BTreeMap,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use tiptop_account::Id;
use tokio::{
    net::TcpStream,
    sync::mpsc,
    task::{JoinHandle, JoinSet},
    time::{Instant, timeout},
};
use tokio_rustls::{
    TlsConnector,
    rustls::{
        ClientConfig, RootCertStore,
        crypto::aws_lc_rs::default_provider,
        pki_types::{CertificateDer, ServerName},
    },
};

/// The app on the iPhone and the Mac. The words for the key are in the app.
const TOPIC: &str = "com.biskremer.tiptop";
const MESSAGE: &str = r#"{"aps":{"alert":{"loc-key":"SOMETHING_NEEDS_YOU"},"sound":"default"}}"#;
/// A new one takes the place of the last one, so they never pile up.
const ONE_AT_A_TIME: &str = "request";
/// Requests whose devices still have to be rung. More are dropped: they are in the app all the same.
const QUEUE: usize = 64;
/// A connection that rested longer may be dead without anybody noticing. Apple doesn't want to be asked before an hour, so the next
/// one is new.
const REST: Duration = Duration::from_secs(5 * 60);
const LARGEST_ANSWER: usize = 4 * 1024;
/// Apple refuses a signature older than an hour, and a new one more often than every 20 minutes.
const SIGNATURE_LIFETIME: Duration = Duration::from_secs(40 * 60);

/// A request to be added.
#[derive(Clone, Copy)]
pub struct Ring {
    pub account: Id,
    pub request: Id,
}

/// Takes what is to be sent, and never waits for Apple or Google.
pub struct Bell {
    /// One for each of the two, so that a slow one doesn't hold up the other.
    queues: Vec<mpsc::Sender<Ring>>,
    dropped: AtomicU64,
    pub reaches: Reaches,
}

/// Which services this server has a key for.
#[derive(Clone, Copy, Default)]
pub struct Reaches {
    pub production: bool,
    pub sandbox: bool,
    pub google: bool,
}

impl Reaches {
    pub fn has(self, service: Service) -> bool {
        match service {
            Service::Apple => self.production,
            Service::AppleSandbox => self.sandbox,
            Service::Google => self.google,
        }
    }
}

impl Bell {
    /// None without a key. Then nothing is rung. The tasks send until they are stopped.
    pub fn start(store: &Store, services: PushServices) -> (Option<Bell>, Vec<JoinHandle<()>>) {
        let PushServices {
            production,
            sandbox,
            google,
        } = services;
        let reaches = Reaches {
            production: production.is_some(),
            sandbox: sandbox.is_some(),
            google: google.is_some(),
        };
        let (mut queues, mut tasks) = (vec![], vec![]);
        if reaches.production || reaches.sandbox {
            let (queue, rings) = mpsc::channel(QUEUE);
            queues.push(queue);
            let to_apple = send_to_apple(store.clone(), production, sandbox, rings);
            tasks.push(tokio::spawn(to_apple));
        }
        if let Some(google) = google {
            let (queue, rings) = mpsc::channel(QUEUE);
            queues.push(queue);
            tasks.push(tokio::spawn(google::send(store.clone(), google, rings)));
        }
        let bell = Bell {
            queues,
            dropped: AtomicU64::new(0),
            reaches,
        };
        ((!tasks.is_empty()).then_some(bell), tasks)
    }

    pub fn ring(&self, ring: Ring) {
        for queue in &self.queues {
            if queue.try_send(ring).is_err() {
                let dropped = self.dropped.fetch_add(1, Ordering::Relaxed) + 1;
                tracing::warn!(dropped, "too many notifications wait, so one is dropped");
            }
        }
    }
}

/// When the request ends, and who is to be rung for it.
async fn read(store: &Store, ring: Ring, reaches: Reaches) -> Option<(i64, Vec<Reach>)> {
    let Ring { account, request } = ring;
    // Read only now: meanwhile the request may be answered or replaced by a newer one, or a device removed.
    let read = store.run(move |db| match store::open_request(db, request)? {
        Some(expires) => Ok((expires, store::reach(db, account, reaches)?)),
        None => Ok((0, vec![])),
    });
    read.await.ok().filter(|(_, reach)| !reach.is_empty())
}

async fn forget(store: &Store, gone: Vec<Reach>) {
    if !gone.is_empty() {
        let _ = store.run(move |db| store::forget_reach(db, &gone)).await;
    }
}

/// Sends what is in the queue, one request after the other, until the server stops.
async fn send_to_apple(
    store: Store,
    production: Option<PushService>,
    sandbox: Option<PushService>,
    mut rings: mpsc::Receiver<Ring>,
) {
    let reaches = Reaches {
        production: production.is_some(),
        sandbox: sandbox.is_some(),
        google: false,
    };
    let (mut production, mut sandbox) = (production.map(Apple::new), sandbox.map(Apple::new));
    while let Some(ring) = rings.recv().await {
        let Some((expires, reach)) = read(&store, ring, reaches).await else {
            continue;
        };
        let (to_sandbox, to_production): (Vec<_>, Vec<_>) =
            (reach.into_iter()).partition(|reach| reach.service == Service::AppleSandbox);
        for (apple, reach) in [(&mut production, to_production), (&mut sandbox, to_sandbox)] {
            if let (Some(apple), false) = (apple, reach.is_empty()) {
                forget(&store, apple.push(reach, expires).await).await;
            }
        }
    }
}

// MARK: A service

/// One host, with one connection.
struct Line {
    host: String,
    port: u16,
    patience: Duration,
    tls: TlsConnector,
    /// And when it was last used.
    connection: Option<(Instant, SendRequest<Body>)>,
}

/// Why there is no answer.
enum Lost {
    /// The connection ended before.
    Cut,
    Silent,
}

impl Line {
    fn new(host: &str, port: u16, patience: Duration, only_trust: Option<&Vec<u8>>) -> Self {
        let mut roots = RootCertStore::empty();
        match only_trust {
            Some(root) => {
                let _ = roots.add(CertificateDer::from(root.clone()));
            }
            None => roots.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned()),
        }
        let tls = ClientConfig::builder_with_provider(Arc::new(default_provider()))
            .with_safe_default_protocol_versions()
            .expect("the provider knows today's versions of TLS");
        let mut tls = tls.with_root_certificates(roots).with_no_client_auth();
        tls.alpn_protocols = vec![b"h2".to_vec()];
        Line {
            host: host.into(),
            port,
            patience,
            tls: TlsConnector::from(Arc::new(tls)),
            connection: None,
        }
    }

    fn url(&self, path: &str) -> String {
        format!("https://{}:{}{path}", self.host, self.port)
    }

    /// One notification for each of `left`. `judge` says what a refusal is called in the log, and whether the address is gone for
    /// good. Returns how many were taken, and those that are gone.
    async fn notify(
        &mut self,
        mut left: Vec<Reach>,
        request: impl Fn(&Reach) -> Option<Request<Body>>,
        mut judge: impl FnMut(StatusCode, &[u8], &Reach) -> (String, bool),
    ) -> (usize, Vec<Reach>) {
        let (mut sent, mut problems, mut gone) = (0, BTreeMap::new(), vec![]);
        // A connection may have ended since the last time, or not come about, so once more on a new one. Nothing that was refused or
        // had no answer is tried again: Apple wants 15 minutes before that and Google up to one, and a request lives 10.
        for last in [false, true] {
            let connection = match self.connection().await {
                Ok(connection) => connection,
                Err(_) if !last => continue,
                Err(problem) => {
                    *problems.entry(problem.to_owned()).or_insert(0) += left.len();
                    break;
                }
            };
            let mut under_way = JoinSet::new();
            for reach in std::mem::take(&mut left) {
                let request = request(&reach);
                let (connection, patience) = (connection.clone(), self.patience);
                under_way
                    .spawn(async move { (reach, ask(connection, request, patience, None).await) });
            }
            while let Some(Ok((reach, answer))) = under_way.join_next().await {
                let problem = match answer {
                    Ok((StatusCode::OK, _)) => {
                        sent += 1;
                        continue;
                    }
                    Ok((status, body)) => {
                        let (problem, is_gone) = judge(status, &body, &reach);
                        if is_gone {
                            gone.push(reach);
                        }
                        problem
                    }
                    Err(Lost::Cut) if !last => {
                        left.push(reach);
                        continue;
                    }
                    Err(Lost::Cut) => "connection ended".into(),
                    Err(Lost::Silent) => {
                        self.connection = None;
                        "no answer".into()
                    }
                };
                *problems.entry(problem).or_insert(0) += 1;
            }
            if left.is_empty() {
                break;
            }
            self.connection = None;
        }
        let service = &self.host;
        tracing::info!(service, sent, "notified");
        for (problem, count) in problems {
            tracing::warn!(service, problem, count, "not notified");
        }
        (sent, gone)
    }

    async fn connection(&mut self) -> Result<SendRequest<Body>, &'static str> {
        if let Some((used, connection)) = &mut self.connection
            && !connection.is_closed()
            && used.elapsed() < REST
        {
            *used = Instant::now();
            return Ok(connection.clone());
        }
        self.connection = None;
        let connection = timeout(self.patience, self.connect())
            .await
            .unwrap_or(Err("can't connect in time"))?;
        self.connection = Some((Instant::now(), connection.clone()));
        Ok(connection)
    }

    async fn connect(&self) -> Result<SendRequest<Body>, &'static str> {
        let name = ServerName::try_from(self.host.clone()).map_err(|_| "no such name")?;
        let stream = TcpStream::connect((self.host.as_str(), self.port)).await;
        let stream = stream.map_err(|_| "can't connect")?;
        let _ = stream.set_nodelay(true);
        // Also when the certificate isn't the right one. Then nothing was sent.
        let stream = self.tls.connect(name, stream).await;
        let stream = stream.map_err(|_| "no safe connection")?;
        if stream.get_ref().1.alpn_protocol() != Some(b"h2") {
            return Err("no HTTP/2");
        }
        let (connection, driver) = Builder::new(TokioExecutor::new())
            .handshake(TokioIo::new(stream))
            .await
            .map_err(|_| "no HTTP/2")?;
        tokio::spawn(async { drop(driver.await) });
        Ok(connection)
    }
}

/// What a yes says is only read if there is a size for it. More than allowed counts as nothing.
async fn ask(
    mut connection: SendRequest<Body>,
    request: Option<Request<Body>>,
    patience: Duration,
    largest_yes: Option<usize>,
) -> Result<(StatusCode, Vec<u8>), Lost> {
    let Some(request) = request else {
        return Ok((StatusCode::BAD_REQUEST, vec![]));
    };
    let asked = async {
        let Ok(answer) = connection.send_request(request).await else {
            return Err(Lost::Cut);
        };
        let status = answer.status();
        let largest = match (status, largest_yes) {
            (StatusCode::OK, None) => return Ok((status, vec![])),
            (StatusCode::OK, Some(largest)) => largest,
            _ => LARGEST_ANSWER,
        };
        let body = to_bytes(Body::new(answer.into_body()), largest).await;
        Ok((status, body.unwrap_or_default().into()))
    };
    timeout(patience, asked).await.unwrap_or(Err(Lost::Silent))
}

// MARK: Apple

/// One of Apple's two services.
struct Apple {
    service: PushService,
    line: Line,
    signature: Option<(SystemTime, HeaderValue)>,
}

/// Why Apple refuses one. Nothing else is read from it.
#[derive(Default, Deserialize)]
struct Answer {
    #[serde(default)]
    reason: String,
    /// Since when the address isn't good any more, in milliseconds.
    timestamp: Option<i64>,
}

impl Apple {
    fn new(service: PushService) -> Self {
        let trust = service.only_trust.as_ref();
        Apple {
            line: Line::new(&service.host, service.port, service.patience, trust),
            service,
            signature: None,
        }
    }

    /// Returns those that Apple says are gone for good.
    async fn push(&mut self, left: Vec<Reach>, expires: i64) -> Vec<Reach> {
        let Some(signature) = self.signature(SystemTime::now()) else {
            let service = &self.service.host;
            tracing::error!(service, "can't sign for Apple, so nobody is notified");
            return vec![];
        };
        let url = self.line.url("/3/device/");
        let request = |reach: &Reach| request(&url, &signature, &reach.address, expires);
        let judge = |status, body: &[u8], reach: &Reach| {
            let answer: Answer = serde_json::from_slice(body).unwrap_or_default();
            (answer.name(status), answer.is_gone(status, reach.since))
        };
        self.line.notify(left, request, judge).await.1
    }

    /// The same one for everybody, for 40 minutes.
    fn signature(&mut self, now: SystemTime) -> Option<HeaderValue> {
        if let Some((made, signature)) = &self.signature
            && now
                .duration_since(*made)
                .is_ok_and(|age| age < SIGNATURE_LIFETIME)
        {
            return Some(signature.clone());
        }
        let header = Header {
            kid: Some(self.service.key_id.clone()),
            ..Header::new(Algorithm::ES256)
        };
        let seconds = now.duration_since(UNIX_EPOCH).ok()?.as_secs();
        let claims = json!({ "iss": self.service.team_id, "iat": seconds });
        let token = jsonwebtoken::encode(&header, &claims, &self.service.key).ok()?;
        let mut signature = HeaderValue::try_from(format!("bearer {token}")).ok()?;
        signature.set_sensitive(true);
        self.signature = Some((now, signature.clone()));
        Some(signature)
    }
}

fn request(
    url: &str,
    signature: &HeaderValue,
    address: &[u8],
    expires: i64,
) -> Option<Request<Body>> {
    let address: String = address.iter().map(|byte| format!("{byte:02x}")).collect();
    Request::builder()
        .method(Method::POST)
        .uri(format!("{url}{address}"))
        .header(AUTHORIZATION, signature)
        .header("apns-topic", TOPIC)
        .header("apns-push-type", "alert")
        .header("apns-priority", "10")
        .header("apns-expiration", expires / 1000)
        .header("apns-collapse-id", ONE_AT_A_TIME)
        .body(Body::from(MESSAGE))
        .ok()
}

impl Answer {
    /// For the log. Only a word, whatever was sent.
    fn name(&self, status: StatusCode) -> String {
        let is_word = (1..=40).contains(&self.reason.len())
            && self.reason.bytes().all(|byte| byte.is_ascii_alphanumeric());
        let reason = if is_word { &self.reason } else { "no reason" };
        format!("{} {reason}", status.as_u16())
    }

    /// Whether the address will never work again. A wrong key or topic says nothing about it, or one mistake in the settings
    /// would delete everybody's. And one that the device sent again after Apple gave it up is good.
    fn is_gone(&self, status: StatusCode, since: i64) -> bool {
        match status {
            StatusCode::GONE => self.timestamp.is_some_and(|given_up| since < given_up),
            StatusCode::BAD_REQUEST => self.reason == "BadDeviceToken",
            _ => false,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use aws_lc_rs::{
        rand::SystemRandom,
        signature::{ECDSA_P256_SHA256_FIXED_SIGNING, EcdsaKeyPair},
    };
    use jsonwebtoken::EncodingKey;

    #[test]
    fn a_signature_is_used_for_40_minutes() {
        let random = SystemRandom::new();
        let key = EcdsaKeyPair::generate_pkcs8(&ECDSA_P256_SHA256_FIXED_SIGNING, &random).unwrap();
        let key = EncodingKey::from_ec_der(key.as_ref());
        let mut apple = Apple::new(PushService::sandbox("TEAM".into(), "KEY".into(), key));
        let start = SystemTime::now();
        let first = apple.signature(start).unwrap();
        assert!(first.is_sensitive());
        let mut at = |minutes: u64| apple.signature(start + Duration::from_secs(minutes * 60));
        assert_eq!(at(39).unwrap(), first);
        let second = at(40).unwrap();
        assert_ne!(second, first);
        assert_eq!(at(79).unwrap(), second);
        assert_ne!(at(80).unwrap(), second);
        // The clock was put back.
        assert_ne!(at(0).unwrap(), second);
    }

    #[test]
    fn only_apples_word_about_the_address_itself_deletes_it() {
        let is_gone = |status: u16, answer: &str| {
            let answer: Answer = serde_json::from_str(answer).unwrap();
            answer.is_gone(StatusCode::from_u16(status).unwrap(), 1000)
        };
        assert!(is_gone(
            410,
            r#"{"reason":"Unregistered","timestamp":1001}"#
        ));
        assert!(is_gone(400, r#"{"reason":"BadDeviceToken"}"#));
        for (status, answer) in [
            (410, r#"{"reason":"Unregistered","timestamp":1000}"#),
            (410, r#"{"reason":"Unregistered","timestamp":999}"#),
            (410, r#"{"reason":"Unregistered"}"#),
            (400, r#"{"reason":"BadTopic"}"#),
            (
                400,
                r#"{"reason":"DeviceTokenNotForTopic","timestamp":1001}"#,
            ),
            (400, "{}"),
            (403, r#"{"reason":"BadDeviceToken","timestamp":1001}"#),
            (403, r#"{"reason":"InvalidProviderToken"}"#),
            (429, r#"{"reason":"TooManyRequests"}"#),
            (500, r#"{"reason":"InternalServerError"}"#),
        ] {
            assert!(!is_gone(status, answer), "{status} {answer}");
        }
    }

    #[test]
    fn the_log_gets_a_word_and_nothing_else() {
        let name = |reason: &str| {
            let answer = Answer {
                reason: reason.into(),
                timestamp: None,
            };
            answer.name(StatusCode::FORBIDDEN)
        };
        assert_eq!(name("BadTopic"), "403 BadTopic");
        for odd in [
            "",
            "two words",
            "a\nnew line",
            &"a".repeat(41),
            "\u{e9}t\u{e9}",
        ] {
            assert_eq!(name(odd), "403 no reason");
        }
    }
}
