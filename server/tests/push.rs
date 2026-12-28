//! Ringing the devices of an account when a new one asks. With an Apple of our own on this computer: nothing here ever calls the real one.
mod common;
use aws_lc_rs::{
    rand::SystemRandom,
    signature::{ECDSA_P256_SHA256_FIXED_SIGNING, EcdsaKeyPair},
};
use axum::body::{Body, Bytes, to_bytes};
use common::*;
use hyper::{Request, Response, service::service_fn};
use hyper_util::rt::{TokioExecutor, TokioIo};
use jsonwebtoken::EncodingKey;
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, HashMap},
    io::Write,
    path::PathBuf,
    pin::Pin,
    sync::{
        Arc, Mutex, Once,
        atomic::{AtomicU64, Ordering},
    },
    task::{Context, Poll},
    time::Duration,
};
use tiptop_account::*;
use tiptop_server::{Config, PushService};
use tokio::{
    io::{AsyncRead, AsyncWrite, ReadBuf},
    net::TcpListener,
    sync::{Notify, mpsc, watch},
    time::{sleep, timeout},
};
use tokio_rustls::{
    TlsAcceptor,
    rustls::{
        ServerConfig,
        crypto::aws_lc_rs::default_provider,
        pki_types::{CertificateDer, PrivateKeyDer},
    },
};

const MINUTE: i64 = 60 * 1000;
const DAY: i64 = 24 * 60 * MINUTE;
/// As many wait for Apple at most.
const QUEUE: usize = 64;
const TEAM: &str = "TEAM000001";
const KEY: &str = "KEY0000001";

/// Everything all servers here have logged.
static LOGGED: Mutex<Vec<u8>> = Mutex::new(vec![]);
struct Logged;
impl Write for Logged {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        LOGGED.lock().unwrap().extend_from_slice(bytes);
        Ok(bytes.len())
    }
    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

fn logged() -> String {
    String::from_utf8(LOGGED.lock().unwrap().clone()).unwrap()
}

// MARK: Our own Apple

/// Everything the server says on one connection, as it is inside the encryption.
type Said = Arc<Mutex<Vec<u8>>>;

/// Keeps what comes in.
struct Listening<S>(S, Said);

impl<S: AsyncRead + Unpin> AsyncRead for Listening<S> {
    fn poll_read(
        mut self: Pin<&mut Self>,
        context: &mut Context,
        buffer: &mut ReadBuf,
    ) -> Poll<std::io::Result<()>> {
        let before = buffer.filled().len();
        let polled = Pin::new(&mut self.0).poll_read(context, buffer);
        self.1
            .lock()
            .unwrap()
            .extend_from_slice(&buffer.filled()[before..]);
        polled
    }
}

impl<S: AsyncWrite + Unpin> AsyncWrite for Listening<S> {
    fn poll_write(
        mut self: Pin<&mut Self>,
        context: &mut Context,
        bytes: &[u8],
    ) -> Poll<std::io::Result<usize>> {
        Pin::new(&mut self.0).poll_write(context, bytes)
    }
    fn poll_flush(mut self: Pin<&mut Self>, context: &mut Context) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.0).poll_flush(context)
    }
    fn poll_shutdown(mut self: Pin<&mut Self>, context: &mut Context) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.0).poll_shutdown(context)
    }
}

/// How many frames of each kind of HTTP/2 were said.
fn frames(said: &Said) -> BTreeMap<u8, usize> {
    let (said, mut kinds) = (said.lock().unwrap(), BTreeMap::new());
    let mut rest = said
        .strip_prefix(b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")
        .unwrap();
    while let [a, b, c, kind, _, _, _, _, _, after @ ..] = rest {
        *kinds.entry(*kind).or_default() += 1;
        let length = u32::from_be_bytes([0, *a, *b, *c]) as usize;
        rest = after.get(length..).unwrap_or_default();
    }
    kinds
}

#[derive(Clone)]
enum Does {
    Answer(u16, String),
    /// Never answers.
    Silent,
    /// Ends the connection in the middle.
    Cut,
    /// Begins an answer that has no end.
    Endless,
    /// Answers only once the test says so.
    Held(u16, String),
}

fn refuse(status: u16, reason: &str) -> Does {
    Does::Answer(status, json!({ "reason": reason }).to_string())
}

/// One notification, as Apple gets it.
#[derive(Clone, Debug)]
struct Rang {
    address: String,
    headers: BTreeMap<String, String>,
    body: String,
    connection: usize,
}

struct Apple {
    port: u16,
    certificate: Vec<u8>,
    signing_key: EncodingKey,
    rang: mpsc::UnboundedReceiver<Rang>,
    /// A device of our own that rings last, and the one that asks there. See `all`.
    last: Option<(App, App)>,
    /// For each address, one after the other. The last one stays. Without any it says yes.
    does: Arc<Mutex<HashMap<String, Vec<Does>>>>,
    /// For each connection.
    said: Arc<Mutex<Vec<Said>>>,
    /// How many connections the server gave up before they were safe.
    given_up: Arc<AtomicU64>,
    /// Whether held answers may go.
    go: watch::Sender<bool>,
    /// As many connections it ends before anything is said.
    refuses: Arc<AtomicU64>,
}

fn signing_key() -> (EncodingKey, Vec<u8>) {
    let random = SystemRandom::new();
    let key = EcdsaKeyPair::generate_pkcs8(&ECDSA_P256_SHA256_FIXED_SIGNING, &random).unwrap();
    (EncodingKey::from_ec_der(key.as_ref()), key.as_ref().into())
}

impl Apple {
    async fn start() -> Self {
        static ONCE: Once = Once::new();
        ONCE.call_once(|| tracing_subscriber::fmt().with_writer(|| Logged).init());
        let made = rcgen::generate_simple_self_signed(vec!["localhost".into()]).unwrap();
        let certificate = made.cert.der().to_vec();
        let private = PrivateKeyDer::Pkcs8(made.signing_key.serialize_der().into());
        let mut tls = ServerConfig::builder_with_provider(Arc::new(default_provider()))
            .with_safe_default_protocol_versions()
            .unwrap()
            .with_no_client_auth()
            .with_single_cert(vec![CertificateDer::from(certificate.clone())], private)
            .unwrap();
        tls.alpn_protocols = vec![b"h2".to_vec()];
        let tls = TlsAcceptor::from(Arc::new(tls));
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let (heard, rang) = mpsc::unbounded_channel();
        let does: Arc<Mutex<HashMap<String, Vec<Does>>>> = Arc::default();
        let script = does.clone();
        let (given_up, refuses) = (Arc::new(AtomicU64::new(0)), Arc::new(AtomicU64::new(0)));
        let (failed, refused) = (given_up.clone(), refuses.clone());
        let said: Arc<Mutex<Vec<Said>>> = Arc::default();
        let everything = said.clone();
        let (go, may_go) = watch::channel(false);
        tokio::spawn(async move {
            let mut connection = 0;
            loop {
                let (stream, _) = listener.accept().await.unwrap();
                connection += 1;
                let one_less = |left: u64| left.checked_sub(1);
                if refused
                    .try_update(Ordering::Relaxed, Ordering::Relaxed, one_less)
                    .is_ok()
                {
                    continue;
                }
                let (tls, heard, script) = (tls.clone(), heard.clone(), script.clone());
                let (failed, everything, may_go) =
                    (failed.clone(), everything.clone(), may_go.clone());
                tokio::spawn(async move {
                    let Ok(stream) = tls.accept(stream).await else {
                        failed.fetch_add(1, Ordering::Relaxed);
                        return;
                    };
                    let said = Said::default();
                    everything.lock().unwrap().push(said.clone());
                    let stream = Listening(stream, said);
                    let cut = Arc::new(Notify::new());
                    let end = cut.clone();
                    let service = service_fn(move |request| {
                        reply(
                            request,
                            connection,
                            heard.clone(),
                            script.clone(),
                            cut.clone(),
                            may_go.clone(),
                        )
                    });
                    let http = hyper::server::conn::http2::Builder::new(TokioExecutor::new());
                    tokio::select! {
                        _ = http.serve_connection(TokioIo::new(stream), service) => {}
                        _ = end.notified() => {}
                    }
                });
            }
        });
        Apple {
            port,
            certificate,
            signing_key: signing_key().0,
            rang,
            last: None,
            does,
            said,
            given_up,
            go,
            refuses,
        }
    }

    fn service(&self) -> PushService {
        PushService {
            host: "localhost".into(),
            port: self.port,
            only_trust: Some(self.certificate.clone()),
            // However slow this computer is.
            patience: Duration::from_secs(3600),
            ..PushService::production(TEAM.into(), KEY.into(), self.signing_key.clone())
        }
    }

    async fn server(&self) -> Server {
        self.server_with(|_| {}).await
    }

    async fn server_with(&self, change: impl FnOnce(&mut Config)) -> Server {
        Server::start_with(|config| {
            config.loose_limits = true;
            config.push.production = Some(self.service());
            change(config);
        })
        .await
    }

    /// The same database after a restart.
    async fn again(&self, server: Server) -> Server {
        let database: PathBuf = server.stop().await;
        self.server_with(|config| config.database = database).await
    }

    fn will(&self, address: &[u8], does: &[Does]) {
        self.does.lock().unwrap().insert(hex(address), does.into());
    }

    async fn next(&mut self) -> Rang {
        let next = timeout(DEADLINE, self.rang.recv()).await;
        next.expect("nothing rang").unwrap()
    }

    /// The addresses of all that rang until now. The server sends one after the other, so an account of our own asks last: when that
    /// rings, all from before is done, and nothing more comes.
    async fn all(&mut self, server: &Server) -> Vec<String> {
        const LAST: [u8; 32] = [0xEE; 32];
        if self.last.is_none() {
            let mut mac = App::new("Last", Platform::Mac);
            mac.start(server, "last").await;
            let mut new = App::new("Last", Platform::Mac);
            new.sign_in(server, "last").await;
            self.last = Some((mac, new));
        }
        let (mac, new) = self.last.as_ref().unwrap();
        if put(server, mac, &LAST, false).await.0 != OK {
            assert_eq!(put(server, mac, &LAST, true).await.0, OK);
        }
        new.ask_to_join(server, &random()).await;
        let mut all = vec![];
        loop {
            let rang = timeout(DEADLINE, self.rang.recv()).await;
            let rang = rang.expect("the last one never rang").unwrap();
            if rang.address == hex(&LAST) {
                break;
            }
            all.push(rang.address);
        }
        // It leaves nothing that a test could count, and can ring again at once.
        let deleted = server.send("DELETE", "push", &mac.token, None).await;
        assert_eq!(deleted.0, OK);
        let account = hex(&mac.log.account().0);
        server.sql(&format!("DELETE FROM rings WHERE account = x'{account}'"));
        all.sort();
        all
    }

    async fn is_quiet(&mut self, server: &Server) -> bool {
        self.all(server).await.is_empty()
    }
}

/// Only for what has to happen. A test that gets here has failed.
const DEADLINE: Duration = Duration::from_secs(120);

async fn until(what: impl Fn() -> bool) {
    let happens = async {
        while !what() {
            sleep(Duration::from_millis(5)).await;
        }
    };
    timeout(DEADLINE, happens).await.expect("it never happened");
}

async fn reply(
    request: Request<hyper::body::Incoming>,
    connection: usize,
    heard: mpsc::UnboundedSender<Rang>,
    script: Arc<Mutex<HashMap<String, Vec<Does>>>>,
    cut: Arc<Notify>,
    mut may_go: watch::Receiver<bool>,
) -> Result<Response<Body>, std::convert::Infallible> {
    let (parts, body) = request.into_parts();
    assert_eq!(parts.method, "POST");
    let address = parts.uri.path().strip_prefix("/3/device/").unwrap();
    let body = to_bytes(Body::new(body), 10_000).await.unwrap();
    let text = |value: &hyper::header::HeaderValue| value.to_str().unwrap().to_owned();
    let headers = parts.headers.iter();
    let _ = heard.send(Rang {
        address: address.into(),
        headers: headers
            .map(|(name, value)| (name.to_string(), text(value)))
            .collect(),
        body: String::from_utf8(body.to_vec()).unwrap(),
        connection,
    });
    let does = {
        let mut script = script.lock().unwrap();
        match script.get_mut(address) {
            Some(steps) if steps.len() > 1 => steps.remove(0),
            Some(steps) => steps[0].clone(),
            None => Does::Answer(200, String::new()),
        }
    };
    let (status, body) = match does {
        Does::Answer(status, body) => (status, Body::from(body)),
        Does::Silent => std::future::pending().await,
        Does::Held(status, body) => {
            let _ = may_go.wait_for(|go| *go).await;
            (status, Body::from(body))
        }
        Does::Cut => {
            cut.notify_one();
            std::future::pending().await
        }
        Does::Endless => {
            let more = futures_util::stream::unfold((), async |()| {
                Some((Ok::<_, std::io::Error>(Bytes::from(vec![b' '; 10_000])), ()))
            });
            (400, Body::from_stream(more))
        }
    };
    Ok(Response::builder().status(status).body(body).unwrap())
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

// MARK: Apps

async fn put(server: &Server, app: &App, address: &[u8], sandbox: bool) -> (u16, Value) {
    let body = json!({ "address": base64(address), "sandbox": sandbox });
    server.send("PUT", "push", &app.token, Some(body)).await
}

async fn rings_at(server: &Server, app: &App, address: &[u8]) {
    assert_eq!(put(server, app, address, false).await, (OK, json!({})));
}

/// The first device of somebody's account, which rings at this address.
async fn owner(server: &Server, person: &str, address: &[u8]) -> App {
    let mut mac = App::new("Mac", Platform::Mac);
    mac.start(server, person).await;
    rings_at(server, &mac, address).await;
    mac
}

/// A new device that asks. The request is there, whether it rings or not.
async fn asks(server: &Server, owner: &App, person: &str) -> (App, String) {
    let mut new = App::new("New", Platform::Windows);
    new.sign_in(server, person).await;
    let join = ask_again(server, owner, &new).await;
    (new, join)
}

async fn ask_again(server: &Server, owner: &App, new: &App) -> String {
    let join = new.ask_to_join(server, &random()).await;
    assert_eq!(owner.join(server, &join).await["id"], json!(join));
    join
}

async fn decline(server: &Server, app: &App, join: &str) {
    let path = format!("joins/{join}/decline");
    assert_eq!(app.post(server, &path, json!({})).await.0, OK);
}

async fn yes(server: &Server, owner: &mut App, new: &App) {
    let record = new.record.clone();
    owner.change(server, Change::Add { record: &record }).await;
}

/// With the recovery code. Only this device is on the list afterwards.
async fn recover(server: &Server, phone: &App, code: &RecoveryCode) {
    let (_, head) = phone.get(server, "head").await;
    let entry = write_recover(
        phone.log.account(),
        head["sequence"].as_u64().unwrap(),
        &bytes(&head["previous"]),
        &phone.record,
        &RecoveryCode::new(&random()).key().public(),
        0,
    );
    let entry = Entry {
        signature: code.key().sign(&entry_message(&entry)),
        signer: code.key().public(),
        body: entry,
    };
    let recovered = phone.post(server, "entries", json!(entry)).await;
    assert_eq!(recovered, (OK, json!({})));
}

async fn remove(server: &Server, owner: &mut App, device: Id) {
    owner.change(server, Change::Remove { device }).await;
}

/// Lets time pass for the limits.
fn later(server: &Server, time: i64) {
    server.sql(&format!("UPDATE rings SET at = at - {time}"));
}

fn count(server: &Server, what: &str) -> i64 {
    let db = rusqlite::Connection::open(&server.database).unwrap();
    let count = format!("SELECT count(*) FROM {what}");
    db.query_row(&count, [], |row| row.get(0)).unwrap()
}

// MARK: What is sent

#[tokio::test]
async fn everybody_gets_the_same_and_it_says_nothing() {
    let mut apple = Apple::start().await;
    let server = apple.server().await;
    let mut seen = vec![];
    for (person, address) in [("sam", [0xA1; 32].as_slice()), ("kim", &[0x0B; 200])] {
        let mac = owner(&server, person, address).await;
        let (new, join) = asks(&server, &mac, person).await;
        let mut rang = apple.next().await;
        assert_eq!(rang.address, hex(address));
        let db = rusqlite::Connection::open(&server.database).unwrap();
        let join: Id = join.parse().unwrap();
        let query = "SELECT expires / 1000 FROM joins WHERE id = ?1";
        let expires: i64 = db.query_row(query, [join.0], |row| row.get(0)).unwrap();
        let sent = rang.headers.remove("apns-expiration");
        assert_eq!(sent, Some(expires.to_string()));
        let everything = format!("{rang:?}");
        for own in [mac.id(), new.id(), mac.log.account(), join] {
            assert!(!everything.contains(&own.to_string()));
        }
        seen.push((rang.headers, rang.body, rang.connection));
    }
    assert_eq!(seen[0], seen[1], "also the signature and the connection");
    let (mut headers, body, _) = seen.remove(0);
    assert_eq!(
        body,
        r#"{"aps":{"alert":{"loc-key":"SOMETHING_NEEDS_YOU"},"sound":"default"}}"#
    );
    let signature = headers.remove("authorization").unwrap();
    let wanted = [
        ("apns-collapse-id", "request"),
        ("apns-priority", "10"),
        ("apns-push-type", "alert"),
        ("apns-topic", "com.biskremer.tiptop"),
        ("content-length", "69"),
    ];
    let wanted = wanted.map(|(name, value)| (name.to_owned(), value.to_owned()));
    assert_eq!(headers, wanted.into());

    let token = signature.strip_prefix("bearer ").unwrap();
    let header = jsonwebtoken::decode_header(token).unwrap();
    assert_eq!(header.alg, jsonwebtoken::Algorithm::ES256);
    assert_eq!(header.kid.as_deref(), Some(KEY));
    let public = common::keys::public(&apple.signing_key, header.alg, KEY);
    let public = jsonwebtoken::DecodingKey::from_jwk(&public).unwrap();
    let mut checks = jsonwebtoken::Validation::new(header.alg);
    checks.required_spec_claims.clear();
    checks.validate_exp = false;
    let claims = jsonwebtoken::decode::<Value>(token, &public, &checks).unwrap();
    let claims = claims.claims.as_object().unwrap().clone();
    assert_eq!(claims.keys().collect::<Vec<_>>(), ["iat", "iss"]);
    assert_eq!(claims["iss"], TEAM);
    let age = jsonwebtoken::get_current_timestamp() - claims["iat"].as_u64().unwrap();
    assert!(age < 60);
}

#[tokio::test]
async fn an_answered_request_isnt_sent_any_more() {
    let mut apple = Apple::start().await;
    let server = apple.server().await;
    // Somebody else's device holds up the queue.
    let slow = owner(&server, "slow", &[1; 32]).await;
    apple.will(&[1; 32], &[Does::Held(200, String::new())]);
    asks(&server, &slow, "slow").await;
    assert_eq!(apple.next().await.address, hex(&[1; 32]));

    let answered = owner(&server, "sam", &[2; 32]).await;
    let (_, join) = asks(&server, &answered, "sam").await;
    assert_eq!(answered.answer(&server, &join, &random()).await.0, OK);
    let declined = owner(&server, "kim", &[3; 32]).await;
    let (_, join) = asks(&server, &declined, "kim").await;
    decline(&server, &declined, &join).await;
    // Asked anew meanwhile: that one still waits, so it rings.
    let waiting = owner(&server, "lee", &[4; 32]).await;
    let (new, _) = asks(&server, &waiting, "lee").await;
    ask_again(&server, &waiting, &new).await;
    apple.go.send_replace(true);
    assert_eq!(apple.all(&server).await, [hex(&[4; 32])]);
}

// MARK: Who rings

#[tokio::test]
async fn only_devices_on_the_list_ring() {
    let mut apple = Apple::start().await;
    let server = apple.server().await;
    let mut mac = owner(&server, "sam", &[1; 32]).await;
    let mut phone = App::new("Phone", Platform::Ios);
    mac.add(&server, &mut phone, "sam").await;
    rings_at(&server, &phone, &[2; 32]).await;
    let mut without = App::new("PC", Platform::Windows);
    mac.add(&server, &mut without, "sam").await;

    // The one that asks can't have an address, and neither can one that was removed.
    let (new, _) = asks(&server, &mac, "sam").await;
    assert_eq!(apple.all(&server).await, [hex(&[1; 32]), hex(&[2; 32])]);
    let not_on_list = (403, json!({ "error": "notOnList" }));
    assert_eq!(put(&server, &new, &[3; 32], false).await, not_on_list);
    let deleted = server.send("DELETE", "push", &new.token, None).await;
    assert_eq!(deleted, not_on_list);
    remove(&server, &mut mac, phone.id()).await;
    assert_eq!(count(&server, "push_addresses"), 1);
    assert_eq!(put(&server, &phone, &[2; 32], false).await.0, 401);
    phone.sign_in(&server, "sam").await;
    assert_eq!(put(&server, &phone, &[2; 32], false).await, not_on_list);
    // Even with an address that was left behind.
    server.sql(&format!(
        "INSERT INTO push_addresses VALUES (x'{}', x'0202', 0, 1)",
        hex(&phone.id().0)
    ));
    later(&server, DAY);
    ask_again(&server, &mac, &new).await;
    assert_eq!(apple.all(&server).await, [hex(&[1; 32])]);
}

#[tokio::test]
async fn an_address_goes_with_its_device() {
    let mut apple = Apple::start().await;
    let server = apple.server().await;
    let mut mac = owner(&server, "sam", &[1; 32]).await;
    let mut phone = App::new("Phone", Platform::Ios);
    mac.add(&server, &mut phone, "sam").await;
    let addresses = || count(&server, "push_addresses");

    // Another one takes its place, and the same one again changes only the time.
    rings_at(&server, &phone, &[2; 32]).await;
    rings_at(&server, &phone, &[3; 32]).await;
    server.sql("UPDATE push_addresses SET since = 1");
    rings_at(&server, &phone, &[3; 32]).await;
    assert_eq!(addresses(), 2);
    assert_eq!(count(&server, "push_addresses WHERE since > 1"), 1);

    // It belongs to the device that sent it last, also in another account.
    let kim = owner(&server, "kim", &[3; 32]).await;
    assert_eq!(addresses(), 2);
    asks(&server, &mac, "sam").await;
    assert_eq!(apple.all(&server).await, [hex(&[1; 32])]);
    asks(&server, &kim, "kim").await;
    assert_eq!(apple.all(&server).await, [hex(&[3; 32])]);

    // Taken back, and that twice.
    for _ in 0..2 {
        let deleted = server.send("DELETE", "push", &mac.token, None).await;
        assert_eq!(deleted, (OK, json!({})));
    }
    assert_eq!(addresses(), 1);
    // Moving to another account.
    rings_at(&server, &phone, &[4; 32]).await;
    phone.sign_in(&server, "lee").await;
    assert_eq!(addresses(), 1);
    // Deleting the account, with what the limits count.
    kim.delete_account(&server).await;
    assert_eq!(addresses(), 0);
    assert_eq!(count(&server, "rings WHERE what = 'rang'"), 1, "sam's");
}

#[tokio::test]
async fn odd_addresses_and_too_many_are_refused() {
    let apple = Apple::start().await;
    let server = apple
        .server_with(|config| config.loose_limits = false)
        .await;
    let mac = owner(&server, "sam", &[1; 32]).await;
    let malformed = [
        json!({}),
        json!({ "address": "?", "sandbox": false }),
        json!({ "address": base64([1]) }),
        json!({ "address": base64([1]), "sandbox": "no" }),
    ];
    for body in malformed {
        let sent = server.send("PUT", "push", &mac.token, Some(body.clone()));
        assert_eq!(sent.await.0, 400, "{body}");
    }
    for length in [0, 201] {
        let sent = put(&server, &mac, &vec![1; length], false).await;
        assert_eq!(sent, (400, json!({ "error": "address" })));
    }
    for _ in 0..9 {
        rings_at(&server, &mac, &[1]).await;
    }
    assert_eq!(put(&server, &mac, &[1], false).await.0, 429);
}

// MARK: How often

#[tokio::test]
async fn one_device_rings_once_in_ten_minutes_and_an_account_every_two_minutes() {
    let mut apple = Apple::start().await;
    let mut server = apple.server().await;
    let mac = owner(&server, "sam", &[1; 32]).await;
    let kim = owner(&server, "kim", &[2; 32]).await;
    let mut rings = 0;
    let (new, _) = asks(&server, &mac, "sam").await;
    assert_eq!(apple.all(&server).await.len(), 1);
    rings += 1;
    // The same device again and again.
    for time in [0, 2 * MINUTE + 1, 7 * MINUTE] {
        later(&server, time);
        ask_again(&server, &mac, &new).await;
        assert!(apple.is_quiet(&server).await, "after {time}");
    }
    later(&server, MINUTE);
    ask_again(&server, &mac, &new).await;
    assert_eq!(apple.all(&server).await.len(), 1);
    rings += 1;

    // Many new devices: two minutes between two, and no other limit. All of this is within one day.
    asks(&server, &mac, "sam").await;
    assert!(apple.is_quiet(&server).await);
    for _ in 0..6 {
        later(&server, 2 * MINUTE + 1);
        // A restart doesn't begin anew.
        server = apple.again(server).await;
        asks(&server, &mac, "sam").await;
        rings += apple.all(&server).await.len();
        asks(&server, &mac, "sam").await;
        assert!(apple.is_quiet(&server).await, "right after {rings}");
    }
    assert_eq!(rings, 8);
    // It is nobody else's limit.
    asks(&server, &kim, "kim").await;
    assert_eq!(apple.all(&server).await, [hex(&[2; 32])]);

    // However often it rang, two noes still make it silent.
    for _ in 0..2 {
        later(&server, 2 * MINUTE + 1);
        let (_, join) = asks(&server, &mac, "sam").await;
        assert_eq!(apple.all(&server).await.len(), 1);
        decline(&server, &mac, &join).await;
    }
    later(&server, DAY);
    asks(&server, &mac, "sam").await;
    assert!(apple.is_quiet(&server).await);
}

#[tokio::test]
async fn after_two_noes_it_is_silent_for_a_week() {
    let mut apple = Apple::start().await;
    let mut server = apple.server().await;
    let mac = owner(&server, "sam", &[1; 32]).await;

    // After one no, only the device that got it is silent, for a day.
    let (first, join) = asks(&server, &mac, "sam").await;
    assert_eq!(apple.all(&server).await.len(), 1);
    decline(&server, &mac, &join).await;
    later(&server, DAY - MINUTE);
    ask_again(&server, &mac, &first).await;
    assert!(apple.is_quiet(&server).await);
    let (_, join) = asks(&server, &mac, "sam").await;
    assert_eq!(apple.all(&server).await.len(), 1);

    // The second no came five days after the first. It counts from the second.
    later(&server, 5 * DAY);
    decline(&server, &mac, &join).await;
    for days in [0, 3, 3] {
        later(&server, days * DAY);
        server = apple.again(server).await;
        asks(&server, &mac, "sam").await;
        assert!(apple.is_quiet(&server).await, "{days} days later");
    }
    later(&server, DAY + MINUTE);
    asks(&server, &mac, "sam").await;
    assert_eq!(apple.all(&server).await.len(), 1);
}

#[tokio::test]
async fn a_yes_or_the_recovery_code_ends_the_silence() {
    let mut apple = Apple::start().await;
    let server = apple.server().await;
    let mut mac = App::new("Mac", Platform::Mac);
    let code = mac.start(&server, "sam").await;
    rings_at(&server, &mac, &[1; 32]).await;
    let two_noes = async |mac: &App| {
        for _ in 0..2 {
            let (_, join) = asks(&server, mac, "sam").await;
            decline(&server, mac, &join).await;
        }
        later(&server, DAY + MINUTE);
    };
    two_noes(&mac).await;
    apple.all(&server).await;
    let (new, _) = asks(&server, &mac, "sam").await;
    assert!(apple.is_quiet(&server).await);
    yes(&server, &mut mac, &new).await;
    let (_, join) = asks(&server, &mac, "sam").await;
    assert_eq!(apple.all(&server).await.len(), 1, "after the yes");
    // The noes from before the yes don't count with the ones after it.
    decline(&server, &mac, &join).await;
    later(&server, 3 * MINUTE);
    asks(&server, &mac, "sam").await;
    assert_eq!(apple.all(&server).await.len(), 1);

    two_noes(&mac).await;
    apple.all(&server).await;
    let mut phone = App::new("Phone", Platform::Ios);
    phone.sign_in(&server, "sam").await;
    ask_again(&server, &mac, &phone).await;
    assert!(apple.is_quiet(&server).await);
    recover(&server, &phone, &code).await;
    rings_at(&server, &phone, &[2; 32]).await;
    asks(&server, &phone, "sam").await;
    assert_eq!(
        apple.all(&server).await,
        [hex(&[2; 32])],
        "only the new one is left"
    );
}

#[tokio::test]
async fn a_device_that_stops_asking_by_itself_is_not_a_no() {
    let mut apple = Apple::start().await;
    let server = apple.server().await;
    let mac = owner(&server, "sam", &[1; 32]).await;
    let mut last = None;
    for _ in 0..3 {
        let (new, join) = asks(&server, &mac, "sam").await;
        assert_eq!(apple.all(&server).await.len(), 1);
        decline(&server, &new, &join).await;
        later(&server, 11 * MINUTE);
        last = Some(new);
    }
    ask_again(&server, &mac, &last.unwrap()).await;
    assert_eq!(apple.all(&server).await.len(), 1);
    assert_eq!(count(&server, "rings WHERE what = 'no'"), 0);
}

#[tokio::test]
async fn a_no_counts_only_while_the_new_device_waits() {
    let mut apple = Apple::start().await;
    let server = apple.server().await;
    let noes = || count(&server, "rings WHERE what IN ('no', 'silent')");

    // The Mac says yes, and the phone a moment later no.
    let mut mac = owner(&server, "sam", &[1; 32]).await;
    let mut phone = App::new("Phone", Platform::Ios);
    mac.add(&server, &mut phone, "sam").await;
    let (new, join) = asks(&server, &mac, "sam").await;
    yes(&server, &mut mac, &new).await;
    decline(&server, &phone, &join).await;
    assert_eq!(noes(), 0);

    // The app takes back its own request after it came in with the recovery code.
    let mut old = App::new("Mac", Platform::Mac);
    let code = old.start(&server, "kim").await;
    let (new, join) = asks(&server, &old, "kim").await;
    recover(&server, &new, &code).await;
    decline(&server, &new, &join).await;
    assert_eq!(noes(), 0);

    // So one real no doesn't make either of them silent.
    apple.all(&server).await;
    rings_at(&server, &new, &[2; 32]).await;
    for app in [&mac, &new] {
        let person = if app.id() == mac.id() { "sam" } else { "kim" };
        later(&server, 3 * MINUTE);
        let (_, join) = asks(&server, app, person).await;
        // It has to ring before the no, or it doesn't ring at all.
        apple.next().await;
        decline(&server, app, &join).await;
        later(&server, 3 * MINUTE);
        asks(&server, app, person).await;
        assert_eq!(apple.all(&server).await.len(), 1, "{person}");
    }
    assert_eq!(noes(), 2);
}

#[tokio::test]
async fn a_yes_to_one_device_does_not_let_a_declined_one_ring() {
    let mut apple = Apple::start().await;
    let server = apple.server().await;
    let mut mac = owner(&server, "sam", &[1; 32]).await;
    let (declined, join) = asks(&server, &mac, "sam").await;
    decline(&server, &mac, &join).await;
    let (new, _) = asks(&server, &mac, "sam").await;
    yes(&server, &mut mac, &new).await;
    apple.all(&server).await;
    later(&server, 11 * MINUTE);
    ask_again(&server, &mac, &declined).await;
    assert!(apple.is_quiet(&server).await);
    later(&server, DAY);
    ask_again(&server, &mac, &declined).await;
    assert_eq!(apple.all(&server).await.len(), 1);
}

#[tokio::test]
async fn without_a_key_nothing_is_kept_about_answers() {
    let apple = Apple::start().await;
    let server = Server::start_with(|config| config.loose_limits = true).await;
    let mut mac = App::new("Mac", Platform::Mac);
    mac.start(&server, "sam").await;
    for _ in 0..2 {
        let (_, join) = asks(&server, &mac, "sam").await;
        decline(&server, &mac, &join).await;
    }
    let (new, _) = asks(&server, &mac, "sam").await;
    yes(&server, &mut mac, &new).await;
    assert_eq!(count(&server, "rings"), 0);

    // With one, a yes adds nothing either. It only settles the no.
    let server = apple.again(server).await;
    let (_, join) = asks(&server, &mac, "sam").await;
    decline(&server, &mac, &join).await;
    let (new, _) = asks(&server, &mac, "sam").await;
    yes(&server, &mut mac, &new).await;
    assert_eq!(count(&server, "rings"), 1);
    assert_eq!(count(&server, "rings WHERE what = 'settled'"), 1);
}

#[tokio::test]
async fn what_the_limits_count_is_kept_for_seven_days() {
    let mut apple = Apple::start().await;
    let server = apple.server().await;
    for (person, address) in [("sam", [1; 32]), ("kim", [2; 32])] {
        let mac = owner(&server, person, &address).await;
        let (_, join) = asks(&server, &mac, person).await;
        // It has to ring before the no, or it doesn't ring at all.
        assert_eq!(apple.next().await.address, hex(&address));
        decline(&server, &mac, &join).await;
    }
    assert!(apple.is_quiet(&server).await);
    assert_eq!(count(&server, "rings"), 4);
    let sams =
        "account = (SELECT min(account) FROM push_addresses JOIN devices ON devices.id = device)";
    later(&server, 7 * DAY - 60 * MINUTE);
    server.sql(&format!(
        "UPDATE rings SET at = at - {} WHERE {sams}",
        61 * MINUTE
    ));
    // It is cleaned at every start. The requests go in the same step, so once they are gone, it was done.
    server.sql("UPDATE joins SET expires = 1");
    let server = apple.again(server).await;
    until(|| count(&server, "joins") == 0).await;
    assert_eq!(count(&server, &format!("rings WHERE {sams}")), 0);
    assert_eq!(count(&server, "rings"), 2);
}

// MARK: What Apple says

#[tokio::test]
async fn only_an_address_that_apple_gave_up_is_deleted() {
    let mut apple = Apple::start().await;
    let server = apple.server().await;
    let mut mac = owner(&server, "sam", &[1; 32]).await;
    let far = 4_000_000_000_000_i64;
    let unregistered = |timestamp: i64| {
        let body = json!({ "reason": "Unregistered", "timestamp": timestamp });
        Does::Answer(410, body.to_string())
    };
    let answers = [
        (unregistered(far), false),
        (unregistered(1), true),
        (Does::Answer(410, "{}".into()), true),
        (refuse(400, "BadDeviceToken"), false),
        (refuse(400, "BadTopic"), true),
        (refuse(400, "DeviceTokenNotForTopic"), true),
        (refuse(403, "InvalidProviderToken"), true),
        (refuse(403, "BadEnvironmentKeyInToken"), true),
        (refuse(429, "TooManyRequests"), true),
        (refuse(500, "InternalServerError"), true),
        (Does::Answer(503, "<html>zoe-odd</html>".into()), true),
    ];
    let mut wanted = vec![hex(&[1; 32])];
    for (number, (does, stays)) in answers.into_iter().enumerate() {
        let address = [0x20 + number as u8; 32];
        let mut phone = App::new("Phone", Platform::Ios);
        mac.add(&server, &mut phone, "sam").await;
        rings_at(&server, &phone, &address).await;
        apple.will(&address, &[does]);
        if stays {
            wanted.push(hex(&address));
        }
    }
    asks(&server, &mac, "sam").await;
    assert_eq!(apple.all(&server).await.len(), 12, "each of them once");
    let db = rusqlite::Connection::open(&server.database).unwrap();
    let mut query = db
        .prepare("SELECT address FROM push_addresses ORDER BY 1")
        .unwrap();
    let left = query.query_map([], |row| row.get::<_, Vec<u8>>(0)).unwrap();
    let left: Vec<String> = left.map(|address| hex(&address.unwrap())).collect();
    assert_eq!(left, wanted);
    let logged = logged();
    assert!(logged.contains("403 InvalidProviderToken"));
    assert!(logged.contains("503 no reason") && !logged.contains("zoe-odd"));
}

#[tokio::test]
async fn an_address_that_was_sent_again_meanwhile_stays() {
    let mut apple = Apple::start().await;
    let server = apple.server().await;
    let mac = owner(&server, "sam", &[1; 32]).await;
    server.sql("UPDATE push_addresses SET since = 1");
    let gone = json!({ "reason": "Unregistered", "timestamp": 2 }).to_string();
    apple.will(&[1; 32], &[Does::Held(410, gone)]);
    asks(&server, &mac, "sam").await;
    apple.next().await;
    rings_at(&server, &mac, &[1; 32]).await;
    apple.go.send_replace(true);
    assert!(apple.is_quiet(&server).await);
    assert_eq!(count(&server, "push_addresses"), 1);
}

#[tokio::test]
async fn a_connection_that_ended_is_made_again_once() {
    let mut apple = Apple::start().await;
    let server = apple.server().await;
    let mac = owner(&server, "sam", &[1; 32]).await;
    let yes = Does::Answer(200, String::new());
    apple.will(&[1; 32], &[yes.clone(), Does::Cut, yes, Does::Cut]);
    let mut connections = vec![];
    for rings in [1, 2, 2] {
        asks(&server, &mac, "sam").await;
        for _ in 0..rings {
            connections.push(apple.next().await.connection);
        }
        assert!(apple.is_quiet(&server).await);
        later(&server, 3 * MINUTE);
    }
    // The first two on one, then a new one, which lasts until the next cut.
    assert_eq!(connections, [1, 1, 2, 2, 3]);
}

#[tokio::test]
async fn apple_hears_nothing_while_nothing_happens() {
    let mut apple = Apple::start().await;
    let server = apple.server().await;
    let mac = owner(&server, "sam", &[1; 32]).await;
    let mut connections = vec![];
    // Minutes between two notifications. The clock jumps, all else is real.
    for minutes in [0, 2, 2, 6, 59] {
        tokio::time::pause();
        for _ in 0..minutes * 6 {
            tokio::time::advance(Duration::from_secs(10)).await;
            // Whoever wants to say something now does it, before the next notification.
            for _ in 0..5 {
                tokio::task::yield_now().await;
            }
        }
        tokio::time::resume();
        asks(&server, &mac, "sam").await;
        connections.push(apple.next().await.connection);
        later(&server, DAY);
    }
    assert_eq!(connections, [1, 1, 1, 2, 3], "a new one after five minutes");
    const HEADERS: u8 = 1;
    const PING: u8 = 6;
    let kinds: Vec<_> = apple.said.lock().unwrap().iter().map(frames).collect();
    let asked: Vec<_> = kinds.iter().map(|kinds| kinds[&HEADERS]).collect();
    assert_eq!(asked, [3, 1, 1], "or the next line proves nothing");
    assert!(kinds.iter().all(|kinds| !kinds.contains_key(&PING)));
}

#[tokio::test]
async fn a_connection_that_does_not_come_about_is_tried_twice() {
    // The second try works. A third is never made: the next request begins anew.
    for (refuses, rings, connection) in [(1, true, 2), (2, false, 3)] {
        let mut apple = Apple::start().await;
        let server = apple.server().await;
        apple.refuses.store(refuses, Ordering::Relaxed);
        let mac = owner(&server, "sam", &[1; 32]).await;
        asks(&server, &mac, "sam").await;
        if rings {
            assert_eq!(apple.next().await.connection, connection);
        }
        assert!(apple.is_quiet(&server).await);
        later(&server, 3 * MINUTE);
        asks(&server, &mac, "sam").await;
        assert_eq!(apple.next().await.connection, connection);
    }
}

#[tokio::test]
async fn a_slow_apple_holds_up_nobody() {
    let mut apple = Apple::start().await;
    let server = apple.server().await;
    let slow = owner(&server, "slow", &[1; 32]).await;
    apple.will(&[1; 32], &[Does::Held(200, String::new())]);
    asks(&server, &slow, "slow").await;
    assert_eq!(apple.next().await.address, hex(&[1; 32]));
    // Apple answers nobody now. Meanwhile more sign in and ask than fit in the queue, and all of them get their answer.
    let mut wanted = vec![];
    for number in 0..QUEUE + 6 {
        let person = format!("person-{number}");
        let address = [100 + number as u8; 16];
        let mac = owner(&server, &person, &address).await;
        asks(&server, &mac, &person).await;
        wanted.push(hex(&address));
    }
    assert!(apple.rang.try_recv().is_err());
    assert!(logged().contains("too many notifications wait"));
    apple.go.send_replace(true);
    // The first ones get theirs, in order, and those that didn't fit never.
    for address in &wanted[..QUEUE] {
        assert_eq!(apple.next().await.address, *address);
    }
    assert!(apple.is_quiet(&server).await);
}

#[tokio::test]
async fn a_silent_or_endless_answer_is_given_up() {
    let mut apple = Apple::start().await;
    let usual =
        PushService::production(TEAM.into(), KEY.into(), apple.signing_key.clone()).patience;
    assert_eq!(usual, Duration::from_secs(10));
    // Shorter than a connection may rest, or the end of the test would prove nothing.
    let patience = Duration::from_secs(60);
    let server = apple
        .server_with(|config| config.push.production.as_mut().unwrap().patience = patience)
        .await;
    let endless = owner(&server, "sam", &[1; 32]).await;
    apple.will(&[1; 32], &[Does::Endless]);
    asks(&server, &endless, "sam").await;
    assert_eq!(apple.all(&server).await, [hex(&[1; 32])]);

    let silent = owner(&server, "kim", &[2; 32]).await;
    apple.will(&[2; 32], &[Does::Silent]);
    asks(&server, &silent, "kim").await;
    let connection = apple.next().await.connection;
    // The next one waits behind it, until the patience is over. The clock jumps there.
    let next = owner(&server, "lee", &[3; 32]).await;
    asks(&server, &next, "lee").await;
    tokio::time::pause();
    tokio::time::advance(patience).await;
    tokio::time::resume();
    let rang = apple.next().await;
    assert_eq!(rang.address, hex(&[3; 32]));
    assert_eq!(
        rang.connection,
        connection + 1,
        "a silent one isn't used again"
    );
    assert!(logged().contains("no answer"));
}

// MARK: Keys

#[tokio::test]
async fn without_the_right_key_nothing_rings_and_all_else_works() {
    let mut apple = Apple::start().await;
    let no_push = (404, json!({ "error": "noPush" }));

    // No key at all, although there is an address from before.
    let server = apple.server().await;
    let mac = owner(&server, "sam", &[1; 32]).await;
    let database = server.stop().await;
    let mut server = Server::start_with(|config| {
        config.loose_limits = true;
        config.database = database;
    })
    .await;
    assert_eq!(put(&server, &mac, &[1; 32], false).await, no_push);
    asks(&server, &mac, "sam").await;
    assert_eq!(count(&server, "rings WHERE what = 'rang'"), 0);

    // Only the one for the App Store.
    server = apple.again(server).await;
    assert_eq!(put(&server, &mac, &[2; 32], true).await, no_push);
    assert_eq!(put(&server, &mac, &[1; 32], false).await.0, OK);
    // Only the other one: the address from before is for the wrong service, so it rests.
    let database = server.stop().await;
    let server = Server::start_with(|config| {
        config.loose_limits = true;
        config.database = database;
        config.push.sandbox = Some(apple.service());
    })
    .await;
    asks(&server, &mac, "sam").await;
    assert!(apple.is_quiet(&server).await);
    assert_eq!(put(&server, &mac, &[1; 32], false).await, no_push);
    assert_eq!(put(&server, &mac, &[2; 32], true).await.0, OK);
    asks(&server, &mac, "sam").await;
    assert_eq!(apple.all(&server).await, [hex(&[2; 32])]);
}

#[tokio::test]
async fn nothing_goes_to_somebody_who_isnt_apple() {
    let mut thief = Apple::start().await;
    let real = Apple::start().await;
    let trusts = [Some(real.certificate.clone()), None];
    let mut tries = 0;
    for trust in trusts {
        let server = thief
            .server_with(|config| {
                config.push.production.as_mut().unwrap().only_trust = trust;
            })
            .await;
        let mac = owner(&server, "sam", &[1; 32]).await;
        asks(&server, &mac, "sam").await;
        // Both tries.
        tries += 2;
        until(|| thief.given_up.load(Ordering::Relaxed) == tries).await;
        assert!(thief.rang.try_recv().is_err());
    }
}

#[tokio::test]
async fn no_address_key_or_signature_is_logged() {
    let mut apple = Apple::start().await;
    let (key, der) = signing_key();
    apple.signing_key = key;
    let server = apple.server().await;
    let mac = owner(&server, "sam", &[0xC7; 32]).await;
    apple.will(&[0xC7; 32], &[refuse(403, "BadTopic")]);
    let (new, _) = asks(&server, &mac, "sam").await;
    let rang = apple.next().await;
    // What happened to it is in the log by then.
    assert!(apple.is_quiet(&server).await);
    let logged = logged().to_ascii_lowercase();
    assert!(
        logged.contains("403 badtopic"),
        "or the next lines prove nothing"
    );
    let signature = rang.headers["authorization"].replace("bearer ", "");
    for secret in [
        hex(&[0xC7; 32]),
        base64([0xC7; 32]),
        "c7c7".into(),
        "199, 199".into(),
        base64(&der),
        signature.split('.').next_back().unwrap().into(),
        signature,
        mac.log.account().to_string(),
        new.id().to_string(),
    ] {
        assert!(!logged.contains(&secret.to_ascii_lowercase()), "{secret}");
    }
}
