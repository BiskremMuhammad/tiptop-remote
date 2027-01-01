//! A pretend Google and Apple, and a browser that keeps cookies as a real one does.
#![allow(dead_code)]
pub mod passkey;

use aws_lc_rs::{
    encoding::AsDer,
    rsa::{KeyPair, KeySize},
};
use axum::{Router, body::Body, http::Request, routing::get};
use http_body_util::BodyExt;
use jsonwebtoken::{Algorithm, EncodingKey, Header, encode, get_current_timestamp, jwk::Jwk};
use rusqlite::Connection;
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    path::PathBuf,
    sync::{
        LazyLock,
        atomic::{AtomicU32, Ordering},
    },
};
use tiptop_admin::{Config, Provider, router};
use tower::ServiceExt;

pub const HOST: &str = "admin.example.com";
pub const ORIGIN: &str = "https://admin.example.com";
/// Names this short can't exist at Gmail, so these are nobody's addresses.
pub const FIRST: &str = "sam@gmail.com";
pub const SECOND: &str = "eve@gmail.com";

/// Making one takes long in a debug build.
pub static KEY: LazyLock<EncodingKey> = LazyLock::new(rsa);

pub fn rsa() -> EncodingKey {
    let key = KeyPair::generate(KeySize::Rsa2048)
        .unwrap()
        .as_der()
        .unwrap();
    // The library wants the key inside the PKCS#8 wrapper, whose header has 26 bytes at this size.
    EncodingKey::from_rsa_der(&key.as_ref()[26..])
}

pub struct Site {
    pub router: Router,
    pub file: PathBuf,
}

impl Drop for Site {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(self.file.parent().unwrap());
    }
}

pub fn folder() -> PathBuf {
    static COUNT: AtomicU32 = AtomicU32::new(0);
    let name = format!(
        "tiptop-admin-{}-{}",
        std::process::id(),
        COUNT.fetch_add(1, Ordering::Relaxed)
    );
    let folder = std::env::temp_dir().join(name);
    std::fs::create_dir(&folder).unwrap();
    folder
}

impl Site {
    pub async fn new() -> Site {
        Site::with(|_| {}).await
    }

    pub async fn with(change: impl FnOnce(&mut Config)) -> Site {
        let mut jwk = Jwk::from_encoding_key(&KEY, Algorithm::RS256).unwrap();
        jwk.common.key_id = Some("k".into());
        let keys = json!({ "keys": [jwk] }).to_string();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let keys_url = format!("http://{}/", listener.local_addr().unwrap());
        let app = Router::new().route("/", get(async move || keys));
        tokio::spawn(async { axum::serve(listener, app).await });

        let file = folder().join("admin.db");
        let mut config = Config::new(HOST.into(), file.clone());
        config.providers = vec![
            Provider::google("our-google".into()),
            Provider::apple("our-apple".into()),
        ];
        config
            .providers
            .iter_mut()
            .for_each(|one| one.keys_url = keys_url.clone());
        config.first = vec![FIRST.into(), SECOND.into()];
        // Never the real website.
        config.places.list = format!("{keys_url}nothing");
        change(&mut config);
        Site {
            router: router(config).unwrap(),
            file,
        }
    }

    pub fn sql(&self, text: &str) {
        Connection::open(&self.file)
            .unwrap()
            .execute_batch(text)
            .unwrap();
    }

    pub fn ask<T: rusqlite::types::FromSql>(&self, text: &str) -> T {
        Connection::open(&self.file)
            .unwrap()
            .query_row(text, [], |row| row.get(0))
            .unwrap()
    }

    pub fn browser(&self) -> Browser {
        Browser {
            router: self.router.clone(),
            cookies: HashMap::new(),
            lines: vec![],
        }
    }
}

#[derive(Clone)]
pub struct Browser {
    router: Router,
    pub cookies: HashMap<String, String>,
    /// The cookie lines of the last answer.
    pub lines: Vec<String>,
}

pub fn claims(client: &str, subject: &str, email: &str, nonce: &str) -> Value {
    let issuer = if client == "our-apple" {
        "https://appleid.apple.com"
    } else {
        "https://accounts.google.com"
    };
    json!({ "iss": issuer, "aud": client, "sub": subject, "email": email, "email_verified": true, "nonce": nonce,
        "iat": get_current_timestamp(), "exp": get_current_timestamp() + 600 })
}

pub fn signed(claims: &Value, key: &EncodingKey, algorithm: Algorithm) -> String {
    let header = Header {
        kid: Some("k".into()),
        ..Header::new(algorithm)
    };
    encode(&header, claims, key).unwrap()
}

impl Browser {
    pub async fn send(&mut self, request: Request<Body>) -> (u16, String) {
        let answer = self.router.clone().oneshot(request).await.unwrap();
        self.lines = answer
            .headers()
            .get_all("set-cookie")
            .iter()
            .map(|line| line.to_str().unwrap().to_owned())
            .collect();
        for line in &self.lines {
            let (name, value) = line.split(';').next().unwrap().split_once('=').unwrap();
            if line.contains("Max-Age=0") {
                self.cookies.remove(name);
            } else {
                self.cookies.insert(name.into(), value.into());
            }
        }
        let status = answer.status().as_u16();
        let body = answer.into_body().collect().await.unwrap().to_bytes();
        (status, String::from_utf8(body.into()).unwrap())
    }

    /// $is_ours: whether our own page asks. From another site a browser leaves the strict cookies at home.
    pub fn request(&self, method: &str, path: &str, is_ours: bool) -> axum::http::request::Builder {
        let cookies = self
            .cookies
            .iter()
            .filter(|(name, _)| is_ours || *name == "__Host-start");
        let cookies: Vec<_> = cookies
            .map(|(name, value)| format!("{name}={value}"))
            .collect();
        let mut request = Request::builder()
            .method(method)
            .uri(path)
            .header("host", HOST)
            .header("cookie", cookies.join("; "));
        if method != "GET" {
            request = request.header(
                "origin",
                if is_ours {
                    ORIGIN
                } else {
                    "https://elsewhere.example.com"
                },
            );
        }
        request
    }

    pub async fn get(&mut self, path: &str) -> (u16, Value) {
        let request = self.request("GET", path, true).body(Body::empty()).unwrap();
        let (status, text) = self.send(request).await;
        (status, serde_json::from_str(&text).unwrap_or(Value::Null))
    }

    pub async fn post(&mut self, path: &str, body: Value) -> (u16, Value) {
        let request = self
            .request("POST", path, true)
            .header("content-type", "application/json");
        let (status, text) = self
            .send(request.body(body.to_string().into()).unwrap())
            .await;
        (status, serde_json::from_str(&text).unwrap_or(Value::Null))
    }

    pub async fn me(&mut self) -> Value {
        self.get("/api/me").await.1
    }

    /// Goes to the provider and gives back the one-time number that is in the address.
    pub async fn leave(&mut self, provider: &str) -> String {
        let (status, to) = self
            .post("/api/start", json!({ "provider": provider }))
            .await;
        assert_eq!(status, 200, "{to}");
        nonce(&to)
    }

    /// The provider lets the browser post this to us.
    pub async fn arrive(&mut self, provider: &str, token: &str) -> String {
        let request = self
            .request("POST", &format!("/in/{provider}"), false)
            .header("content-type", "application/x-www-form-urlencoded");
        let (status, page) = self
            .send(request.body(format!("id_token={token}").into()).unwrap())
            .await;
        assert_eq!(status, 200);
        page.split("url=")
            .nth(1)
            .unwrap()
            .split('"')
            .next()
            .unwrap()
            .into()
    }

    /// The whole first step. Gives back where it leads: "/" or "/?no".
    pub async fn first_step(&mut self, provider: &str, subject: &str, email: &str) -> String {
        let nonce = self.leave(provider).await;
        let token = signed(
            &claims(&format!("our-{provider}"), subject, email, &nonce),
            &KEY,
            Algorithm::RS256,
        );
        self.arrive(provider, &token).await
    }
}

pub fn nonce(to: &Value) -> String {
    let to = url::Url::parse(to["to"].as_str().unwrap()).unwrap();
    to.query_pairs()
        .find(|(name, _)| name == "nonce")
        .unwrap()
        .1
        .into()
}

impl Browser {
    /// From nothing to signed in, with a passkey. Also gives back the recovery codes.
    pub async fn join(&mut self, subject: &str, email: &str) -> (passkey::Key, Vec<String>) {
        assert_eq!(self.first_step("google", subject, email).await, "/");
        let (status, question) = self
            .post("/api/setup", json!({ "what": "addPasskey" }))
            .await;
        assert_eq!(status, 200, "{question}");
        let (key, new) = passkey::Key::make(&question);
        let (status, answer) = self
            .post("/api/passkey", json!({ "name": "Mac", "passkey": new }))
            .await;
        assert_eq!(status, 200, "{answer}");
        assert_eq!(self.me().await["state"], "in");
        (
            key,
            serde_json::from_value(answer["recovery"].clone()).unwrap(),
        )
    }

    /// The first step with the link from an invitation. $company is what Google says about an account that a company owns.
    pub async fn come_with(
        &mut self,
        link: &str,
        provider: &str,
        subject: &str,
        email: &str,
        company: Value,
    ) -> String {
        let ask = json!({ "provider": provider, "invitation": link });
        let (status, to) = self.post("/api/start", ask).await;
        assert_eq!(status, 200, "{to}");
        let mut claims = claims(&format!("our-{provider}"), subject, email, &nonce(&to));
        claims["hd"] = company;
        self.arrive(provider, &signed(&claims, &KEY, Algorithm::RS256))
            .await
    }

    /// After the first step.
    pub async fn make_passkey(&mut self) -> passkey::Key {
        let ask = json!({ "what": "addPasskey" });
        let (status, question) = self.post("/api/setup", ask).await;
        assert_eq!(status, 200, "{question}");
        let (key, new) = passkey::Key::make(&question);
        let new = json!({ "name": "Mac", "passkey": new });
        assert_eq!(self.post("/api/passkey", new).await.0, 200);
        key
    }

    /// Does something that needs the passkey.
    pub async fn act(&mut self, key: &passkey::Key, what: Value) -> (u16, Value) {
        let (_, question) = self.post("/api/ask", what.clone()).await;
        self.post(
            "/api/do",
            json!({ "do": what, "proof": { "passkey": key.sign(&question) } }),
        )
        .await
    }
}

/// Codes change every half minute. What counts codes from now on has ten seconds for it.
pub async fn with_time_for_codes() {
    let left = 30 - get_current_timestamp() % 30;
    if left < 10 {
        tokio::time::sleep(std::time::Duration::from_secs(left)).await;
    }
}

/// The code that an authenticator shows, $steps from now.
pub fn code(secret: &str, steps: i64) -> String {
    let now = get_current_timestamp() as i64 + steps * 30;
    let code = totp_rs::Builder::new()
        .with_secret(totp_rs::Secret::try_from_base32(secret).unwrap())
        .build()
        .unwrap();
    code.generate(now as u64).to_string()
}
