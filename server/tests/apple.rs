//! Apple's sign-in in a browser, with a key of our own as Apple's.
mod common;
use common::{keys::*, *};
use hyper::HeaderMap;
use jsonwebtoken::{Algorithm, EncodingKey, encode, get_current_timestamp};
use serde_json::{Value, json};
use tiptop_account::{Nonce, Platform, sha256};
use tiptop_server::{Config, ProviderConfig};

const WEB: &str = "com.example.app.web";
const PHONE: &str = "com.example.app";
/// Put into every field that comes from outside. No answer may ever contain it.
const MARK: &str = "zqzq";

struct Apple {
    key: EncodingKey,
    url: String,
}

impl Apple {
    async fn new() -> Self {
        let key = rsa_key();
        let (_, url) = Keys::serve(&[public(&key, Algorithm::RS256, "a")]).await;
        Apple { key, url }
    }

    fn config(&self, id: &str) -> ProviderConfig {
        ProviderConfig {
            keys_url: self.url.clone(),
            ..ProviderConfig::apple(vec![id.into()])
        }
    }

    async fn server(&self, change: impl FnOnce(&mut Config)) -> Server {
        let (phone, web) = (self.config(PHONE), self.config(WEB));
        Server::start_with(|config| {
            config.providers = vec![phone];
            config.apple_web = Some(web);
            config.loose_limits = true;
            change(config);
        })
        .await
    }

    fn claims(nonce: &Nonce) -> Value {
        json!({
            "iss": "https://appleid.apple.com",
            "aud": WEB,
            "sub": "001234.abcdef",
            "exp": get_current_timestamp() + 3600,
            "iat": get_current_timestamp(),
            "nonce": base64(nonce),
            "email": "zqzq@example.com",
        })
    }

    fn sign(&self, claims: &Value) -> String {
        encode(&header(Algorithm::RS256, "a"), claims, &self.key).unwrap()
    }

    fn token(&self, nonce: &Nonce) -> String {
        self.sign(&Self::claims(nonce))
    }
}

/// What the app keeps for itself while the browser is open.
struct Start {
    random: [u8; 32],
    secret: [u8; 32],
}

impl Start {
    fn new() -> Self {
        Start {
            random: random(),
            secret: random(),
        }
    }
    fn state(&self, way: &str) -> String {
        format!(
            "{way}.{}.{}",
            hex(&self.random),
            hex(&sha256(&[&self.secret]))
        )
    }
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

fn form(fields: &[(&str, &str)]) -> String {
    let escape = |text: &str| -> String { text.bytes().map(|b| format!("%{b:02X}")).collect() };
    let fields = fields
        .iter()
        .map(|(name, value)| format!("{name}={}", escape(value)));
    fields.collect::<Vec<_>>().join("&")
}

async fn post(server: &Server, body: String) -> (u16, HeaderMap, String) {
    let kind = [("content-type", "application/x-www-form-urlencoded")];
    let answer = server
        .send_anywhere("POST", "/v1/apple/return", &kind, body)
        .await;
    // True for every answer, good or bad.
    let of = |name: &str| answer.1[name].to_str().unwrap();
    assert_eq!(of("cache-control"), "no-store");
    assert_eq!(of("referrer-policy"), "no-referrer");
    assert_eq!(of("x-content-type-options"), "nosniff");
    let policy = of("content-security-policy");
    assert!(
        policy.starts_with("default-src 'none'; style-src 'sha256-")
            && policy.contains("frame-ancestors 'none'")
    );
    assert!(
        !policy.contains("script") && !policy.contains("unsafe") && !answer.2.contains("<script")
    );
    assert!(!answer.2.contains(MARK) && !format!("{:?}", answer.1).contains(MARK));
    answer
}

async fn finish(
    server: &Server,
    start: &Start,
    way: &str,
    token: &str,
) -> (u16, HeaderMap, String) {
    let state = start.state(way);
    let user = r#"{"name":{"firstName":"Sam","lastName":"Doe"},"email":"zqzq@example.com"}"#;
    post(
        server,
        form(&[
            ("state", &state),
            ("code", "zqzq"),
            ("id_token", token),
            ("user", user),
        ]),
    )
    .await
}

/// The pickup code and the random value from an address.
fn read(address: &str) -> (String, String) {
    let (_, end) = address.split_once("?code=").unwrap();
    let (code, state) = end.split_once("&state=").unwrap();
    assert!(
        [code, state]
            .iter()
            .all(|text| text.len() == 64 && text.bytes().all(|b| b.is_ascii_hexdigit()))
    );
    (code.into(), state.into())
}

async fn collect(server: &Server, code: &str, secret: &[u8]) -> (u16, Value) {
    let request = json!({ "code": code, "secret": base64(secret) });
    server
        .send("POST", "apple/collect", "", Some(request))
        .await
}

fn refused() -> (u16, Value) {
    (401, json!({ "error": "signIn" }))
}

/// A page that says to try again, and nothing that leads anywhere.
fn assert_page(answer: &(u16, HeaderMap, String), status: u16, about: &str) {
    assert_eq!(answer.0, status, "{about}");
    assert!(!answer.1.contains_key("location"), "{about}");
    assert!(
        answer.2.contains("Try again in Tiptop") && !answer.2.contains("href"),
        "{about}"
    );
}

#[tokio::test]
async fn each_app_gets_its_answer_back_and_signs_in() {
    let apple = Apple::new().await;
    let server = apple.server(|_| {}).await;
    let mut accounts = vec![];
    for (way, begins) in [
        ("mac", "com.biskremer.tiptop:/apple?"),
        ("windows.49152", "http://127.0.0.1:49152/?"),
        ("linux.1024", "http://127.0.0.1:1024/?"),
        ("android", "https://accounts.test/v1/apple/app?"),
    ] {
        let (start, nonce) = (Start::new(), server.challenge().await);
        let token = apple.token(&nonce);
        let (status, headers, page) = finish(&server, &start, way, &token).await;
        let address = if way == "android" {
            // Android switches to the app only when the person taps.
            assert_eq!(status, OK);
            assert!(!headers.contains_key("location") && page.contains("Back to Tiptop"));
            let link = page.split_once("href=\"").unwrap().1;
            link.split_once('"').unwrap().0.replace("&amp;", "&")
        } else {
            assert_eq!((status, page.as_str()), (303, ""));
            headers["location"].to_str().unwrap().to_owned()
        };
        assert!(address.starts_with(begins), "{address}");
        assert!(!address.contains(&token));
        let (code, state) = read(&address);
        assert_eq!(state, hex(&start.random));

        let picked = collect(&server, &code, &start.secret).await;
        assert_eq!(picked, (OK, json!({ "idToken": token, "name": "Sam Doe" })));
        assert_eq!(
            collect(&server, &code, &start.secret).await,
            refused(),
            "only once"
        );

        let mut request = App::new("Mac", Platform::Mac).sign_in_request(HOST, "", &nonce);
        request["provider"] = json!("apple");
        request["idToken"] = picked.1["idToken"].clone();
        let (status, answer) = server.send("POST", "signin", "", Some(request)).await;
        assert_eq!(status, OK, "{answer}");
        accounts.push(answer["account"].clone());
        // The nonce is used up now, so the same answer from Apple is worth nothing any more.
        assert_page(
            &finish(&server, &start, way, &token).await,
            400,
            "used nonce",
        );
    }
    // The iPhone's own button leads the same person to the same account.
    let nonce = server.challenge().await;
    let mut claims = Apple::claims(&nonce);
    claims["aud"] = json!(PHONE);
    let mut request = App::new("Phone", Platform::Ios).sign_in_request(HOST, "", &nonce);
    request["provider"] = json!("apple");
    request["idToken"] = json!(apple.sign(&claims));
    let (status, answer) = server.send("POST", "signin", "", Some(request)).await;
    assert_eq!(status, OK, "{answer}");
    assert!(accounts.iter().all(|account| *account == answer["account"]));
}

#[tokio::test]
async fn only_apples_word_for_our_services_id_counts() {
    let apple = Apple::new().await;
    let server = apple.server(|_| {}).await;
    let start = Start::new();
    let nonce = server.challenge().await;
    for (name, value, status) in [
        ("aud", json!(PHONE), 401),
        ("aud", json!([WEB]), 401),
        ("aud", json!("zqzq"), 401),
        ("iss", json!("https://accounts.google.com"), 401),
        ("exp", json!(get_current_timestamp() - 120), 401),
        ("sub", Value::Null, 401),
        ("nonce", Value::Null, 401),
        ("nonce", json!(""), 400),
        ("nonce", json!("zqzq"), 400),
        ("nonce", json!(base64(random::<32>())), 400), // looks like ours, but we never gave it out
        ("nonce", json!(hex(&nonce)), 400),
    ] {
        let mut claims = Apple::claims(&nonce);
        claims[name] = value.clone();
        let answer = finish(&server, &start, "mac", &apple.sign(&claims)).await;
        assert_page(&answer, status, &format!("{name} = {value}"));
    }
    let stranger = encode(
        &header(Algorithm::RS256, "a"),
        &Apple::claims(&nonce),
        &rsa_key(),
    )
    .unwrap();
    assert_page(
        &finish(&server, &start, "mac", &stranger).await,
        401,
        "another key",
    );
    assert_page(
        &finish(&server, &start, "mac", "zqzq").await,
        401,
        "no token",
    );
    let right = finish(&server, &start, "mac", &apple.token(&nonce)).await;
    assert_eq!(right.0, 303, "or the refusals above prove nothing");
}

#[tokio::test]
async fn it_leads_only_to_our_apps() {
    let apple = Apple::new().await;
    let server = apple.server(|_| {}).await;
    let (start, nonce) = (Start::new(), server.challenge().await);
    let token = apple.token(&nonce);
    for way in [
        "ios",
        "zqzq",
        "",
        "windows",
        "windows.80",
        "windows.1023",
        "windows.65536",
        "windows.0x1F90",
        "windows.8080@zqzq.test",
        "windows.8080/zqzq",
        "mac.8080",
        "https://zqzq.test/",
        "mac\r\nlocation: https://zqzq.test",
    ] {
        assert_page(&finish(&server, &start, way, &token).await, 400, way);
    }
    let state = start.state("mac");
    let more = format!("{state}zqzq");
    let post = async |fields: &[(&str, &str)]| post(&server, form(fields)).await;
    for (about, answer) in [
        (
            "a longer state",
            post(&[("state", &more), ("id_token", &token)]).await,
        ),
        ("no state", post(&[("id_token", &token)]).await),
        (
            "no token",
            post(&[("state", &state), ("code", "zqzq")]).await,
        ),
        (
            "two states",
            post(&[("state", &state), ("state", &state), ("id_token", &token)]).await,
        ),
        (
            "another error",
            post(&[("state", &state), ("error", "zqzq")]).await,
        ),
        (
            "a no to nobody",
            post(&[("state", "zqzq"), ("error", "user_cancelled_authorize")]).await,
        ),
        (
            "a no without a state",
            post(&[("error", "user_cancelled_authorize")]).await,
        ),
        ("nothing", post(&[]).await),
    ] {
        assert!((400..=422).contains(&answer.0));
        assert_page(&answer, answer.0, about);
    }
    // Only a form, and not a big one.
    let body = form(&[("state", &state), ("id_token", &token)]);
    let as_json = [("content-type", "application/json")];
    let json = server
        .send_anywhere("POST", "/v1/apple/return", &as_json, body)
        .await;
    assert_page(&json, 400, "not a form");
    let query = format!("/v1/apple/return?state={state}&id_token={token}");
    assert_eq!(
        server
            .send_anywhere("GET", &query, &[], String::new())
            .await
            .0,
        405
    );
    let big = "zqzq".repeat(5000);
    assert_page(
        &post(&[("state", &state), ("id_token", &token), ("user", &big)]).await,
        413,
        "too large",
    );
    // An address that no app took leads nowhere either, and repeats nothing.
    let link = server
        .send_anywhere(
            "GET",
            "/v1/apple/app?code=zqzq&state=zqzq",
            &[],
            String::new(),
        )
        .await;
    assert_page(&link, OK, "no app");
    assert!(!link.2.contains(MARK));
}

#[tokio::test]
async fn whoever_says_no_comes_back_without_a_code() {
    let apple = Apple::new().await;
    let server = apple.server(|_| {}).await;
    for (way, begins) in [
        ("mac", "com.biskremer.tiptop:/apple?state="),
        ("windows.49152", "http://127.0.0.1:49152/?state="),
        ("linux.1024", "http://127.0.0.1:1024/?state="),
        ("android", "https://accounts.test/v1/apple/app?state="),
    ] {
        let start = Start::new();
        let fields = [
            ("state", start.state(way)),
            ("error", "user_cancelled_authorize".into()),
            ("user", MARK.into()),
        ];
        let fields: Vec<_> = fields
            .iter()
            .map(|(name, value)| (*name, value.as_str()))
            .collect();
        let (status, headers, page) = post(&server, form(&fields)).await;
        let address = format!("{begins}{}", hex(&start.random));
        if way == "android" {
            assert_eq!(status, OK);
            assert!(!headers.contains_key("location") && page.contains("Not signed in"));
            assert!(page.contains(&format!("<a href=\"{address}\">Back to Tiptop</a>")));
        } else {
            assert_eq!((status, page.as_str()), (303, ""));
            assert_eq!(headers["location"], address);
        }
    }
}

#[tokio::test]
async fn one_person_has_five_places() {
    let apple = Apple::new().await;
    let server = apple.server(|_| {}).await;
    let start = Start::new();
    let mut codes = vec![];
    for _ in 0..6 {
        let token = apple.token(&server.challenge().await);
        let answer = finish(&server, &start, "mac", &token).await;
        codes.push(read(answer.1["location"].to_str().unwrap()).0);
    }
    assert_eq!(collect(&server, &codes[0], &start.secret).await, refused());
    for code in &codes[1..] {
        assert_eq!(collect(&server, code, &start.secret).await.0, OK);
    }
}

#[tokio::test]
async fn a_pickup_code_alone_is_worthless() {
    let apple = Apple::new().await;
    let server = apple.server(|_| {}).await;
    let (start, nonce) = (Start::new(), server.challenge().await);
    let token = apple.token(&nonce);
    let code = async || {
        let answer = finish(&server, &start, "mac", &token).await;
        read(answer.1["location"].to_str().unwrap()).0
    };
    let first = code().await;
    assert_eq!(collect(&server, &first, &random::<32>()).await, refused());
    assert_eq!(
        collect(&server, &first, &start.secret).await,
        refused(),
        "a wrong secret ends it"
    );
    // The random value goes through the browser too, and its hash is no secret either.
    let second = code().await;
    assert_eq!(
        collect(&server, &second, &sha256(&[&start.secret])).await,
        refused()
    );
    let (third, fourth) = (code().await, code().await);
    assert_eq!(
        collect(&server, &third, &start.secret).await,
        refused(),
        "sent twice: the last one counts"
    );
    assert_eq!(
        collect(&server, &hex(&random::<32>()), &start.secret).await,
        refused()
    );
    for rubbish in ["", "zqzq", &fourth.to_uppercase(), &fourth[2..]] {
        let answer = collect(&server, rubbish, &start.secret).await;
        assert_eq!(answer, (400, json!({ "error": "malformed" })), "{rubbish}");
    }
    assert_eq!(collect(&server, &fourth, &start.secret[1..]).await.0, 400);
    assert_eq!(collect(&server, &fourth, &start.secret).await.0, OK);
}

#[tokio::test]
async fn both_calls_count_as_sign_ins() {
    let apple = Apple::new().await;
    for path in ["return", "collect"] {
        let server = apple.server(|config| config.loose_limits = false).await;
        let start = Start::new();
        for _ in 0..90 {
            server.challenge().await;
        }
        let mut last = OK;
        // The limit gives one back every 0.7 seconds, so the very first may still get through.
        for _ in 0..20 {
            last = if path == "return" {
                finish(&server, &start, "mac", MARK).await.0
            } else {
                collect(&server, &hex(&random::<32>()), &start.secret)
                    .await
                    .0
            };
            if last == 429 {
                break;
            }
        }
        assert_eq!(last, 429, "{path}");
    }
}

#[tokio::test]
async fn without_the_setting_nothing_is_there() {
    let apple = Apple::new().await;
    let server = apple.server(|config| config.apple_web = None).await;
    let unknown = server
        .send_anywhere("POST", "/v1/apple/unknown", &[], String::new())
        .await;
    assert_eq!(
        (unknown.0, unknown.2.as_str()),
        (404, r#"{"error":"notFound"}"#)
    );
    let nonce = server.challenge().await;
    let state = Start::new().state("mac");
    let body = form(&[("state", &state), ("id_token", &apple.token(&nonce))]);
    let kind = [("content-type", "application/x-www-form-urlencoded")];
    for path in [
        "/v1/apple/return",
        "/v1/apple/collect",
        "/v1/apple/app",
        "/.well-known/assetlinks.json",
    ] {
        for method in ["GET", "POST"] {
            let answer = server
                .send_anywhere(method, path, &kind, body.clone())
                .await;
            assert_eq!((answer.0, &answer.2), (404, &unknown.2), "{method} {path}");
            let names = |headers: &HeaderMap| headers.keys().cloned().collect::<Vec<_>>();
            assert_eq!(names(&answer.1), names(&unknown.1));
        }
    }
    // And a token for the Services ID signs nobody in.
    let mut request = App::new("Mac", Platform::Mac).sign_in_request(HOST, "", &nonce);
    request["provider"] = json!("apple");
    request["idToken"] = json!(apple.token(&nonce));
    assert_eq!(
        server.send("POST", "signin", "", Some(request)).await,
        refused()
    );
}

#[tokio::test]
async fn android_learns_which_app_is_ours() {
    let fingerprint = ["AB"; 32].join(":");
    let server =
        Server::start_with(|config| config.android_fingerprints = vec![fingerprint.clone()]).await;
    let (status, headers, body) = server
        .send_anywhere("GET", "/.well-known/assetlinks.json", &[], String::new())
        .await;
    assert_eq!(
        (status, headers["content-type"].to_str().unwrap()),
        (OK, "application/json")
    );
    let target = &serde_json::from_str::<Value>(&body).unwrap()[0]["target"];
    assert_eq!(target["package_name"], "com.biskremer.tiptop");
    assert_eq!(target["sha256_cert_fingerprints"], json!([fingerprint]));
}
