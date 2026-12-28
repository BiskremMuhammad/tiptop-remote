//! Ringing Android devices. With a Google of our own on this computer: nothing here ever calls the real one.
mod common;
use axum::body::{Body, Bytes, to_bytes};
use common::*;
use hyper::{Request, Response, service::service_fn};
use hyper_util::rt::{TokioExecutor, TokioIo};
use jsonwebtoken::EncodingKey;
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, HashMap, VecDeque},
    convert::Infallible,
    io::Write,
    sync::{
        Arc, Mutex, Once,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};
use tiptop_account::*;
use tiptop_server::{Config, GooglePush, PushService};
use tokio::{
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

const PROJECT: &str = "our-project";
const ACCOUNT: &str = "ringer@our-project.iam.gserviceaccount.com";
const KEY: &str = "key-0001";
/// As many wait for Google at most.
const QUEUE: usize = 64;
/// Only for what has to happen. A test that gets here has failed.
const DEADLINE: Duration = Duration::from_secs(120);
/// Rings last, so that all from before is done.
const LAST: &str = "last";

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
    String::from_utf8_lossy(&LOGGED.lock().unwrap()).into_owned()
}

#[derive(Clone)]
enum Does {
    Answer(u16, String),
    Silent,
    /// Ends the connection in the middle.
    Cut,
    /// Begins an answer that has no end.
    Endless(u16),
    /// Answers only once the test says so.
    Held(u16, String),
}

fn refuse(status: u16, word: &str) -> Does {
    let kind = "type.googleapis.com/google.firebase.fcm.v1.FcmError";
    let details =
        json!([{ "@type": "type.googleapis.com/other" }, { "@type": kind, "errorCode": word }]);
    let error = json!({ "code": status, "message": "zoe-odd", "details": details });
    Does::Answer(status, json!({ "error": error }).to_string())
}

fn gives(token: &str, seconds: u64) -> Does {
    let token = json!({ "access_token": token, "expires_in": seconds, "token_type": "Bearer" });
    Does::Answer(200, token.to_string())
}

/// What Google gets. The id is that of a message, and "token" when a token is asked for. Apple's addresses look like Apple's.
#[derive(Clone, Debug)]
struct Heard {
    id: String,
    path: String,
    headers: BTreeMap<String, String>,
    body: String,
}

struct Google {
    port: u16,
    certificate: Vec<u8>,
    key: EncodingKey,
    /// As in Google's file, but without its first and last line.
    text: String,
    heard: mpsc::UnboundedReceiver<Heard>,
    last: Option<(App, App)>,
    /// One after the other. The last one stays. Without any it says yes.
    does: Arc<Mutex<HashMap<String, VecDeque<Does>>>>,
    given_up: Arc<AtomicU64>,
    go: watch::Sender<bool>,
}

impl Google {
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
        let (hears, heard) = mpsc::unbounded_channel();
        let does: Arc<Mutex<HashMap<String, VecDeque<Does>>>> = Arc::default();
        let (go, may_go) = watch::channel(false);
        let given_up = Arc::new(AtomicU64::new(0));
        let (script, failed) = (does.clone(), given_up.clone());
        tokio::spawn(async move {
            loop {
                let (stream, _) = listener.accept().await.unwrap();
                let (tls, hears, script) = (tls.clone(), hears.clone(), script.clone());
                let (may_go, failed) = (may_go.clone(), failed.clone());
                tokio::spawn(async move {
                    let Ok(stream) = tls.accept(stream).await else {
                        failed.fetch_add(1, Ordering::Relaxed);
                        return;
                    };
                    let cut = Arc::new(Notify::new());
                    let end = cut.clone();
                    let service = service_fn(move |request| {
                        reply(
                            request,
                            hears.clone(),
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
        let (key, wrapped) = common::keys::google();
        Google {
            port,
            certificate,
            key,
            text: base64(wrapped),
            heard,
            last: None,
            does,
            given_up,
            go,
        }
    }

    fn service(&self) -> GooglePush {
        GooglePush {
            token_host: "localhost".into(),
            message_host: "localhost".into(),
            port: self.port,
            only_trust: Some(self.certificate.clone()),
            // However slow this computer is.
            patience: Duration::from_secs(3600),
            ..GooglePush::new(PROJECT.into(), ACCOUNT.into(), KEY.into(), self.key.clone())
        }
    }

    async fn server(&self) -> Server {
        self.server_with(|_| {}).await
    }

    async fn server_with(&self, change: impl FnOnce(&mut Config)) -> Server {
        Server::start_with(|config| {
            config.loose_limits = true;
            config.push.google = Some(self.service());
            change(config);
        })
        .await
    }

    fn will(&self, id: &str, does: &[Does]) {
        let does = does.iter().cloned().collect();
        self.does.lock().unwrap().insert(id.into(), does);
    }

    async fn next(&mut self) -> Heard {
        let next = timeout(DEADLINE, self.heard.recv()).await;
        next.expect("nothing was heard").unwrap()
    }

    /// The ids of all that was heard until now, in order.
    async fn all(&mut self, server: &Server) -> Vec<String> {
        if self.last.is_none() {
            let phone = owner(server, "last", LAST).await;
            let mut new = App::new("Last", Platform::Mac);
            new.sign_in(server, "last").await;
            self.last = Some((phone, new));
        }
        let (phone, new) = self.last.as_ref().unwrap();
        let account = hex(&phone.log.account().0);
        server.sql(&format!("DELETE FROM rings WHERE account = x'{account}'"));
        new.ask_to_join(server, &random()).await;
        let mut all = vec![];
        loop {
            match self.next().await.id {
                id if id == LAST => return all,
                id => all.push(id),
            }
        }
    }
}

async fn reply(
    request: Request<hyper::body::Incoming>,
    hears: mpsc::UnboundedSender<Heard>,
    script: Arc<Mutex<HashMap<String, VecDeque<Does>>>>,
    cut: Arc<Notify>,
    mut may_go: watch::Receiver<bool>,
) -> Result<Response<Body>, Infallible> {
    let (parts, body) = request.into_parts();
    assert_eq!(parts.method, "POST");
    let body = to_bytes(Body::new(body), 10_000).await.unwrap();
    let body = String::from_utf8(body.to_vec()).unwrap();
    let path = parts.uri.path().to_owned();
    let id = match path.strip_prefix("/3/device/") {
        Some(address) => address.to_owned(),
        None if path == "/token" => "token".into(),
        None => {
            let message: Value = serde_json::from_str(&body).unwrap();
            message["message"]["fid"].as_str().unwrap().to_owned()
        }
    };
    let text = |value: &hyper::header::HeaderValue| value.to_str().unwrap().to_owned();
    let headers = parts.headers.iter();
    let _ = hears.send(Heard {
        id: id.clone(),
        path,
        headers: headers
            .map(|(name, value)| (name.to_string(), text(value)))
            .collect(),
        body,
    });
    let does = {
        let mut script = script.lock().unwrap();
        match script.get_mut(&id) {
            Some(steps) if steps.len() > 1 => steps.pop_front().unwrap(),
            Some(steps) => steps[0].clone(),
            None if id == "token" => gives("token-1", 3600),
            None => Does::Answer(200, json!({ "name": "projects/x/messages/1" }).to_string()),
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
        Does::Endless(status) => {
            let more = futures_util::stream::unfold((), async |()| {
                Some((Ok::<_, std::io::Error>(Bytes::from(vec![b' '; 10_000])), ()))
            });
            (status, Body::from_stream(more))
        }
    };
    Ok(Response::builder().status(status).body(body).unwrap())
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

async fn put(server: &Server, app: &App, body: Value) -> (u16, Value) {
    server.send("PUT", "push", &app.token, Some(body)).await
}

async fn put_id(server: &Server, app: &App, id: &str) -> (u16, Value) {
    let body = json!({ "address": base64(id), "service": "google" });
    put(server, app, body).await
}

/// The first device of somebody's account, a phone with this id.
async fn owner(server: &Server, person: &str, id: &str) -> App {
    let mut phone = App::new("Phone", Platform::Android);
    phone.start(server, person).await;
    assert_eq!(put_id(server, &phone, id).await, (OK, json!({})));
    phone
}

/// A new device that asks. The request is there, whether it rings or not.
async fn asks(server: &Server, owner: &App, person: &str) -> (App, String) {
    let mut new = App::new("New", Platform::Windows);
    new.sign_in(server, person).await;
    let join = new.ask_to_join(server, &random()).await;
    assert_eq!(owner.join(server, &join).await["id"], json!(join));
    (new, join)
}

/// As if nothing had rung yet.
fn later(server: &Server) {
    server.sql("DELETE FROM rings");
}

fn count(server: &Server, what: &str) -> i64 {
    let db = rusqlite::Connection::open(&server.database).unwrap();
    let count = format!("SELECT count(*) FROM {what}");
    db.query_row(&count, [], |row| row.get(0)).unwrap()
}

// MARK: What is sent

#[tokio::test]
async fn everybody_gets_the_same_and_it_says_nothing() {
    let mut google = Google::start().await;
    let server = google.server().await;
    let mut seen = vec![];
    let long = "x".repeat(200);
    for (person, id) in [("sam", "fJv_9-abcdefghijklmnoP"), ("kim", &long)] {
        let phone = owner(&server, person, id).await;
        let (new, join) = asks(&server, &phone, person).await;
        if seen.is_empty() {
            let asked = google.next().await;
            assert_eq!(
                (asked.id.as_str(), asked.path.as_str()),
                ("token", "/token")
            );
            is_our_note(&google, &asked);
        }
        // The second time with the token from before.
        let heard = google.next().await;
        assert_eq!(heard.id, id);
        for own in [
            phone.id(),
            new.id(),
            phone.log.account(),
            join.parse().unwrap(),
        ] {
            assert!(!format!("{heard:?}").contains(&own.to_string()));
        }
        let body: Value = serde_json::from_str(&heard.body).unwrap();
        let ttl = body["message"]["android"]["ttl"]
            .as_str()
            .unwrap()
            .to_owned();
        let seconds: u64 = ttl.strip_suffix('s').unwrap().parse().unwrap();
        assert!((1..=600).contains(&seconds), "{ttl}");
        let mut headers = heard.headers;
        headers.remove("content-length");
        let body = heard.body.replace(id, "ID").replace(&ttl, "TTL");
        seen.push((headers, heard.path, body));
    }
    assert_eq!(seen[0], seen[1]);
    let (headers, path, body) = seen.remove(0);
    let wanted = [
        ("authorization", "Bearer token-1"),
        ("content-type", "application/json"),
    ];
    let wanted = wanted.map(|(name, value)| (name.to_owned(), value.to_owned()));
    assert_eq!(headers, wanted.into());
    assert_eq!(path, "/v1/projects/our-project/messages:send");
    let notification = r#"{"body_loc_key":"something_needs_you","channel_id":"requests","sound":"default","tag":"request"}"#;
    let android = format!(
        r#"{{"collapse_key":"request","notification":{notification},"priority":"HIGH","ttl":"TTL"}}"#
    );
    assert_eq!(
        body,
        format!(r#"{{"message":{{"android":{android},"fid":"ID"}}}}"#)
    );
}

fn is_our_note(google: &Google, asked: &Heard) {
    assert_eq!(
        asked.headers["content-type"],
        "application/x-www-form-urlencoded"
    );
    let begins = "grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Ajwt-bearer&assertion=";
    let note = asked.body.strip_prefix(begins).unwrap();
    let header = jsonwebtoken::decode_header(note).unwrap();
    assert_eq!(header.alg, jsonwebtoken::Algorithm::RS256);
    assert_eq!(header.kid.as_deref(), Some(KEY));
    let public = common::keys::public(&google.key, header.alg, KEY);
    let public = jsonwebtoken::DecodingKey::from_jwk(&public).unwrap();
    let mut checks = jsonwebtoken::Validation::new(header.alg);
    checks.set_audience(&["https://oauth2.googleapis.com/token"]);
    checks.set_issuer(&[ACCOUNT]);
    let claims = jsonwebtoken::decode::<Value>(note, &public, &checks).unwrap();
    let claims = claims.claims.as_object().unwrap().clone();
    let names: Vec<_> = claims.keys().collect();
    assert_eq!(names, ["aud", "exp", "iat", "iss", "scope"]);
    let scope = "https://www.googleapis.com/auth/firebase.messaging";
    assert_eq!(claims["scope"], scope);
    let (from, to) = (
        claims["iat"].as_u64().unwrap(),
        claims["exp"].as_u64().unwrap(),
    );
    assert_eq!(to - from, 3600);
}

#[tokio::test]
async fn odd_requests_are_refused_and_apples_go_on() {
    let google = Google::start().await;
    let server = google
        .server_with(|config| config.push.production = Some(apple(&google)))
        .await;
    let phone = owner(&server, "sam", "id").await;
    let id = base64("id");
    let bad = |word: &str| (400, json!({ "error": word }));
    for (body, answer) in [
        (
            json!({ "address": base64("a:b"), "service": "google" }),
            bad("address"),
        ),
        (
            json!({ "address": base64("a b"), "service": "google" }),
            bad("address"),
        ),
        (
            json!({ "address": base64("\u{e9}"), "service": "google" }),
            bad("address"),
        ),
        (
            json!({ "address": "", "service": "google" }),
            bad("address"),
        ),
        (
            json!({ "address": base64("x".repeat(201)), "service": "google" }),
            bad("address"),
        ),
        (
            json!({ "address": id, "service": "microsoft" }),
            bad("service"),
        ),
        (
            json!({ "address": id, "service": "apple", "sandbox": false }),
            bad("service"),
        ),
        (
            json!({ "address": id, "service": "google", "sandbox": false }),
            bad("malformed"),
        ),
        (json!({ "address": id }), bad("malformed")),
    ] {
        assert_eq!(put(&server, &phone, body.clone()).await, answer, "{body}");
    }
    assert_eq!(
        count(
            &server,
            "push_addresses WHERE address = x'6964' AND sandbox = 2"
        ),
        1
    );
    // Bytes that aren't text are fine for Apple. The device has one address, so this one takes its place.
    let body = json!({ "address": base64([0xFF; 32]), "sandbox": false });
    assert_eq!(put(&server, &phone, body).await, (OK, json!({})));
    assert_eq!(count(&server, "push_addresses WHERE sandbox = 0"), 1);
    assert_eq!(count(&server, "push_addresses"), 1);
}

/// An Apple at the same place.
fn apple(google: &Google) -> PushService {
    let random = aws_lc_rs::rand::SystemRandom::new();
    let kind = &aws_lc_rs::signature::ECDSA_P256_SHA256_FIXED_SIGNING;
    let key = aws_lc_rs::signature::EcdsaKeyPair::generate_pkcs8(kind, &random).unwrap();
    PushService {
        host: "localhost".into(),
        port: google.port,
        only_trust: Some(google.certificate.clone()),
        patience: Duration::from_secs(3600),
        ..PushService::production(
            "TEAM000001".into(),
            "KEY0000001".into(),
            EncodingKey::from_ec_der(key.as_ref()),
        )
    }
}

// MARK: Google's answers

#[tokio::test]
async fn only_an_id_that_google_gave_up_is_deleted() {
    let mut google = Google::start().await;
    let server = google.server().await;
    let mut first = owner(&server, "sam", "first").await;
    let other_kind =
        json!({ "error": { "details": [{ "@type": "x", "errorCode": "UNREGISTERED" }] } });
    let answers = [
        (refuse(404, "UNREGISTERED"), false),
        (refuse(404, "INTERNAL"), true),
        (Does::Answer(404, "{}".into()), true),
        (Does::Answer(404, other_kind.to_string()), true),
        (Does::Answer(404, "<html>zoe-odd</html>".into()), true),
        (Does::Endless(404), true),
        (refuse(400, "INVALID_ARGUMENT"), true),
        (refuse(400, "UNREGISTERED"), true),
        (refuse(403, "SENDER_ID_MISMATCH"), true),
        (refuse(403, "zoe-odd"), true),
        (refuse(429, "QUOTA_EXCEEDED"), true),
        (refuse(500, "INTERNAL"), true),
        (refuse(503, "UNAVAILABLE"), true),
    ];
    let mut wanted = vec!["first".to_owned()];
    for (number, (does, stays)) in answers.into_iter().enumerate() {
        let id = format!("id-{number:02}");
        let mut phone = App::new("Phone", Platform::Android);
        first.add(&server, &mut phone, "sam").await;
        assert_eq!(put_id(&server, &phone, &id).await.0, OK);
        google.will(&id, &[does]);
        if stays {
            wanted.push(id);
        }
    }
    asks(&server, &first, "sam").await;
    assert_eq!(
        google.all(&server).await.len(),
        1 + 14,
        "the token, and each of them once"
    );
    let db = rusqlite::Connection::open(&server.database).unwrap();
    let query =
        "SELECT CAST(address AS TEXT) FROM push_addresses WHERE address <> x'6c617374' ORDER BY 1";
    let mut query = db.prepare(query).unwrap();
    let left = query.query_map([], |row| row.get::<_, String>(0)).unwrap();
    assert_eq!(left.map(Result::unwrap).collect::<Vec<_>>(), {
        wanted.sort();
        wanted
    });
    let logged = logged();
    assert!(logged.contains("404 UNREGISTERED") && logged.contains("404 no reason"));
    assert!(logged.contains("Google refuses the key"));
    assert!(!logged.contains("zoe-odd"));
}

#[tokio::test]
async fn an_id_that_was_sent_again_meanwhile_stays() {
    let mut google = Google::start().await;
    let server = google.server().await;
    let phone = owner(&server, "sam", "id").await;
    // Google has to take one first, or nothing would be deleted anyway.
    assert_eq!(google.all(&server).await, ["token"]);
    server.sql("UPDATE push_addresses SET since = since - 1000");
    let gone = refuse(404, "UNREGISTERED");
    let Does::Answer(status, body) = gone.clone() else {
        unreachable!()
    };
    google.will("id", &[Does::Held(status, body), gone]);
    asks(&server, &phone, "sam").await;
    assert_eq!(google.next().await.id, "id");
    assert_eq!(put_id(&server, &phone, "id").await.0, OK);
    google.go.send_replace(true);
    assert!(google.all(&server).await.is_empty());
    let left = "push_addresses WHERE address = x'6964'";
    assert_eq!(count(&server, left), 1);
    later(&server);
    asks(&server, &phone, "sam").await;
    assert_eq!(google.all(&server).await, ["id"]);
    assert_eq!(count(&server, left), 0);
}

/// As with the key of another project, which knows none of our addresses.
#[tokio::test]
async fn until_google_took_a_message_no_id_is_deleted() {
    const WARNING: &str = "Google took no notification since the start";
    let mut google = Google::start().await;
    let server = google.server().await;
    let mut first = owner(&server, "sam", "kept-0").await;
    for number in 1..4 {
        let mut phone = App::new("Phone", Platform::Android);
        first.add(&server, &mut phone, "sam").await;
        let id = format!("kept-{number}");
        assert_eq!(put_id(&server, &phone, &id).await.0, OK);
    }
    let gone = || refuse(404, "UNREGISTERED");
    let left = "push_addresses WHERE CAST(address AS TEXT) LIKE 'kept-%'";
    let warnings = || logged().matches(WARNING).count();
    let before = warnings();

    // Not even all of them, twice. Nor when Google only refused others, before or beside them.
    let refused = [
        refuse(403, "SENDER_ID_MISMATCH"),
        refuse(400, "INVALID_ARGUMENT"),
    ];
    google.will(
        "kept-0",
        &[gone(), gone(), refused[0].clone(), gone(), gone()],
    );
    google.will(
        "kept-1",
        &[gone(), gone(), refused[1].clone(), gone(), gone()],
    );
    google.will(
        "kept-2",
        &[
            gone(),
            gone(),
            refused[0].clone(),
            refused[1].clone(),
            gone(),
        ],
    );
    let taken = Does::Held(200, "{}".into());
    google.will(
        "kept-3",
        &[gone(), gone(), refused[1].clone(), gone(), taken],
    );
    for round in 0..4 {
        later(&server);
        asks(&server, &first, "sam").await;
        for _ in 0..4 + usize::from(round == 0) {
            google.next().await;
        }
    }
    // The next one is only sent when the round before is done. One of it is taken, and that counts for all of it.
    later(&server);
    asks(&server, &first, "sam").await;
    let first_of_the_round = google.next().await.id;
    assert!(first_of_the_round.starts_with("kept-"));
    assert_eq!(count(&server, left), 4);
    assert_eq!(warnings(), before + 1);
    google.go.send_replace(true);
    assert_eq!(google.all(&server).await.len(), 3);
    assert_eq!(count(&server, left), 1);
    assert_eq!(
        count(&server, "push_addresses WHERE address = x'6b6570742d33'"),
        1
    );
}

#[tokio::test]
async fn a_connection_that_ended_is_made_again_once() {
    let mut google = Google::start().await;
    let server = google.server().await;
    let phone = owner(&server, "sam", "id").await;
    google.will("token", &[Does::Cut, gives("token-1", 3600)]);
    google.will(
        "id",
        &[Does::Cut, Does::Cut, Does::Answer(200, String::new())],
    );
    asks(&server, &phone, "sam").await;
    assert_eq!(google.all(&server).await, ["token", "token", "id", "id"]);
    later(&server);
    asks(&server, &phone, "sam").await;
    assert_eq!(google.all(&server).await, ["id"]);
}

// MARK: The token

#[tokio::test]
async fn a_token_is_used_until_shortly_before_its_end() {
    let mut google = Google::start().await;
    let server = google.server().await;
    let phone = owner(&server, "sam", "id").await;
    // One is too short to be used again.
    let tokens = [
        gives("a", 300),
        gives("b", 3600),
        gives("c", 999_999),
        gives("d", 3600),
    ];
    google.will("token", &tokens);
    let mut seen = vec![];
    for minutes in [0, 0, 54, 2, 54, 2] {
        tokio::time::pause();
        tokio::time::advance(Duration::from_secs(minutes * 60)).await;
        tokio::time::resume();
        later(&server);
        asks(&server, &phone, "sam").await;
        loop {
            let heard = google.next().await;
            if heard.id == "id" {
                seen.push(heard.headers["authorization"].replace("Bearer ", ""));
                break;
            }
        }
    }
    // However long Google says it is good, never longer than an hour.
    assert_eq!(seen, ["a", "b", "b", "c", "c", "d"]);
}

#[tokio::test]
async fn a_token_that_is_refused_is_thrown_away() {
    let mut google = Google::start().await;
    let server = google.server().await;
    let phone = owner(&server, "sam", "id").await;
    google.will("token", &[gives("a", 3600), gives("b", 3600)]);
    let yes = Does::Answer(200, String::new());
    google.will("id", &[refuse(401, "UNSPECIFIED_ERROR"), yes]);
    for wanted in [["token", "id"].as_slice(), &["token", "id"], &["id"]] {
        later(&server);
        asks(&server, &phone, "sam").await;
        for id in wanted {
            assert_eq!(google.next().await.id, *id);
        }
    }
    assert_eq!(count(&server, "push_addresses"), 1);
}

#[tokio::test]
async fn without_a_token_nothing_is_sent_and_the_next_request_tries_again() {
    let mut google = Google::start().await;
    let patience = Duration::from_secs(60);
    let server = google
        .server_with(|config| config.push.google.as_mut().unwrap().patience = patience)
        .await;
    let phone = owner(&server, "sam", "id").await;
    let grant = json!({ "error": "invalid_grant", "error_description": "zoe-odd" });
    let line = json!({ "access_token": "a\nb", "expires_in": 3600 });
    google.will(
        "token",
        &[
            Does::Answer(400, grant.to_string()),
            Does::Answer(200, "{}".into()),
            Does::Answer(200, line.to_string()),
            Does::Endless(200),
            Does::Silent,
            gives("token-1", 3600),
        ],
    );
    for _ in 0..5 {
        later(&server);
        asks(&server, &phone, "sam").await;
        assert_eq!(google.next().await.id, "token");
    }
    later(&server);
    asks(&server, &phone, "sam").await;
    // It waits behind the silent one.
    tokio::time::pause();
    tokio::time::advance(patience).await;
    tokio::time::resume();
    assert_eq!(google.next().await.id, "token");
    assert_eq!(google.next().await.id, "id");
    let logged = logged();
    assert!(logged.contains("400 invalid_grant") && !logged.contains("zoe-odd"));
    assert_eq!(count(&server, "push_addresses"), 1);
}

// MARK: Others

#[tokio::test]
async fn a_silent_google_holds_up_neither_a_sign_in_nor_apple() {
    let mut google = Google::start().await;
    let server = google
        .server_with(|config| config.push.production = Some(apple(&google)))
        .await;
    google.will("token", &[Does::Silent]);
    let phone = owner(&server, "sam", "id").await;
    asks(&server, &phone, "sam").await;
    assert_eq!(google.next().await.id, "token");
    // Google says nothing from now on. More ask than fit in its queue, all get their answer, and each Mac rings.
    for number in 0..QUEUE + 6 {
        let person = format!("person-{number}");
        let mut mac = App::new("Mac", Platform::Mac);
        mac.start(&server, &person).await;
        let address = [number as u8; 32];
        let body = json!({ "address": base64(address), "sandbox": false });
        assert_eq!(put(&server, &mac, body).await.0, OK);
        asks(&server, &mac, &person).await;
        assert_eq!(google.next().await.id, hex(&address));
    }
    assert!(logged().contains("too many notifications wait"));
}

#[tokio::test]
async fn without_a_key_an_id_rests_and_uses_up_nothing() {
    let mut google = Google::start().await;
    let no_push = (404, json!({ "error": "noPush" }));
    let server = google.server().await;
    let phone = owner(&server, "sam", "id").await;
    let database = server.stop().await;
    // Only Apple's two keys. As true or false, Google's number would be for the second one.
    let both = apple(&google);
    let server = Server::start_with(|config| {
        config.loose_limits = true;
        config.database = database;
        config.push.production = Some(both.clone());
        config.push.sandbox = Some(both);
    })
    .await;
    assert_eq!(put_id(&server, &phone, "id").await, no_push);
    asks(&server, &phone, "sam").await;
    assert_eq!(count(&server, "rings WHERE what = 'rang'"), 0);
    // A number from a later version is nobody's, whatever keys there are.
    let database = server.stop().await;
    let server = google
        .server_with(|config| {
            config.database = database;
            config.push.production = Some(apple(&google));
            config.push.sandbox = Some(apple(&google));
        })
        .await;
    for number in [3, -1, 256] {
        server.sql(&format!("UPDATE push_addresses SET sandbox = {number}"));
        asks(&server, &phone, "sam").await;
        assert_eq!(count(&server, "rings WHERE what = 'rang'"), 0, "{number}");
    }
    assert!(google.heard.try_recv().is_err());
    // With the key it rings again.
    server.sql("UPDATE push_addresses SET sandbox = 2");
    asks(&server, &phone, "sam").await;
    assert_eq!(google.all(&server).await, ["token", "id"]);
}

#[tokio::test]
async fn nothing_goes_to_somebody_who_isnt_google() {
    let mut thief = Google::start().await;
    let real = Google::start().await;
    let mut tries = 0;
    for trust in [Some(real.certificate.clone()), None] {
        let server = thief
            .server_with(|config| config.push.google.as_mut().unwrap().only_trust = trust)
            .await;
        let phone = owner(&server, "sam", "id").await;
        asks(&server, &phone, "sam").await;
        tries += 2;
        let gives_up = async {
            while thief.given_up.load(Ordering::Relaxed) < tries {
                sleep(Duration::from_millis(5)).await;
            }
        };
        timeout(DEADLINE, gives_up).await.unwrap();
        assert!(thief.heard.try_recv().is_err());
    }
}

#[tokio::test]
async fn no_id_key_or_token_is_logged() {
    let mut google = Google::start().await;
    let server = google.server().await;
    let id = "sEcReT-id_0123456789ab";
    let phone = owner(&server, "sam", id).await;
    google.will("token", &[gives("sEcReT-token", 3600)]);
    google.will(id, &[refuse(403, "SENDER_ID_MISMATCH")]);
    let (new, _) = asks(&server, &phone, "sam").await;
    let note = google.next().await.body;
    google.all(&server).await;
    let logged = logged().to_ascii_lowercase();
    assert!(
        logged.contains("403 sender_id_mismatch"),
        "or the next lines prove nothing"
    );
    for secret in [
        id.to_owned(),
        base64(id),
        hex(id.as_bytes()),
        "sEcReT".into(),
        google.text[40..80].into(),
        note.split('.').next_back().unwrap().into(),
        phone.log.account().to_string(),
        new.id().to_string(),
    ] {
        assert!(!logged.contains(&secret.to_ascii_lowercase()), "{secret}");
    }
}
