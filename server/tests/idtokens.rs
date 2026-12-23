//! ID tokens, checked against a key server of our own.
mod common;
use aws_lc_rs::{
    encoding::AsDer,
    rand::SystemRandom,
    rsa::{KeyPair, KeySize},
    signature::{ECDSA_P256_SHA256_FIXED_SIGNING, EcdsaKeyPair},
};
use axum::{Router, extract::State, http::StatusCode, response::IntoResponse, routing::get};
use base64::{Engine, prelude::BASE64_URL_SAFE_NO_PAD};
use common::*;
use jsonwebtoken::{Algorithm, EncodingKey, Header, encode, get_current_timestamp, jwk::Jwk};
use serde_json::{Value, json};
use std::sync::{Arc, Mutex};
use tiptop_account::Platform;
use tiptop_server::ProviderConfig;

fn rsa_key() -> EncodingKey {
    let key = KeyPair::generate(KeySize::Rsa2048)
        .unwrap()
        .as_der()
        .unwrap();
    // The library wants the RSA key inside the PKCS#8 wrapper, whose header has 26 bytes at this size.
    EncodingKey::from_rsa_der(&key.as_ref()[26..])
}

fn ec_key() -> EncodingKey {
    let key = EcdsaKeyPair::generate_pkcs8(&ECDSA_P256_SHA256_FIXED_SIGNING, &SystemRandom::new())
        .unwrap();
    EncodingKey::from_ec_der(key.as_ref())
}

fn public(key: &EncodingKey, algorithm: Algorithm, id: &str) -> Jwk {
    let mut jwk = Jwk::from_encoding_key(key, algorithm).unwrap();
    jwk.common.key_id = Some(id.into());
    jwk
}

/// What the key server answers, and how often it was asked.
#[derive(Clone)]
struct Keys(Arc<Mutex<(StatusCode, String, u32)>>);

impl Keys {
    async fn serve(keys: &[Jwk]) -> (Self, String) {
        let state = Keys(Arc::new(Mutex::new((
            StatusCode::OK,
            json!({ "keys": keys }).to_string(),
            0,
        ))));
        let answer = async |State(Keys(state)): State<Keys>| {
            let mut state = state.lock().unwrap();
            state.2 += 1;
            (state.0, state.1.clone()).into_response()
        };
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}/keys", listener.local_addr().unwrap());
        let app = Router::new()
            .route("/keys", get(answer))
            .with_state(state.clone());
        tokio::spawn(async { axum::serve(listener, app).await });
        (state, url)
    }
    fn asked(&self) -> u32 {
        self.0.lock().unwrap().2
    }
}

async fn server(keys_url: String) -> Server {
    let config = ProviderConfig {
        keys_url,
        ..ProviderConfig::google(vec!["our-app".into(), "our-other-app".into()])
    };
    Server::start_with(|server| server.providers = vec![config]).await
}

fn header(algorithm: Algorithm, key: &str) -> Header {
    Header {
        kid: Some(key.into()),
        ..Header::new(algorithm)
    }
}

/// Signs in with a token made for this sign-in's nonce.
async fn sign_in(server: &Server, make: impl FnOnce(Value) -> String) -> (u16, Value) {
    let nonce = server.challenge().await;
    let claims = json!({
        "iss": "https://accounts.google.com",
        "aud": "our-app",
        "sub": "1234567890",
        "exp": get_current_timestamp() + 3600,
        "iat": get_current_timestamp(),
        "nonce": base64(nonce),
        "email": "sam@example.com",
    });
    let mut request = App::new("Mac", Platform::Mac).sign_in_request(HOST, "", &nonce);
    request["provider"] = json!("google");
    request["idToken"] = json!(make(claims));
    server.send("POST", "signin", "", Some(request)).await
}

fn with(mut claims: Value, name: &str, value: Value) -> Value {
    claims[name] = value;
    claims
}

fn encoded(value: &Value) -> String {
    BASE64_URL_SAFE_NO_PAD.encode(value.to_string())
}

#[tokio::test]
async fn right_tokens_sign_in_and_name_the_same_account() {
    let (rsa, ec) = (rsa_key(), ec_key());
    let (keys, url) = Keys::serve(&[
        public(&rsa, Algorithm::RS256, "r"),
        public(&ec, Algorithm::ES256, "e"),
    ])
    .await;
    let server = server(url).await;
    let (status, first) = sign_in(&server, |claims| {
        encode(&header(Algorithm::RS256, "r"), &claims, &rsa).unwrap()
    })
    .await;
    assert_eq!((status, &first["state"]), (OK, &json!("new")), "{first}");
    let (_, same) = sign_in(&server, |claims| {
        encode(&header(Algorithm::ES256, "e"), &claims, &ec).unwrap()
    })
    .await;
    assert_eq!(same["account"], first["account"]);
    let other = |claims| {
        with(
            with(claims, "sub", json!("99")),
            "aud",
            json!("our-other-app"),
        )
    };
    let (status, other) = sign_in(&server, |claims| {
        encode(&header(Algorithm::RS256, "r"), &other(claims), &rsa).unwrap()
    })
    .await;
    assert_eq!(status, OK);
    assert_ne!(other["account"], first["account"]);
    assert_eq!(keys.asked(), 1, "the keys are kept");
    // Of the person, only the provider's id is kept.
    let db = rusqlite::Connection::open(&server.database).unwrap();
    db.execute_batch("PRAGMA wal_checkpoint(TRUNCATE)").unwrap();
    let file = std::fs::read(&server.database).unwrap();
    assert!(!file.windows(15).any(|part| part == b"sam@example.com"));
}

#[tokio::test]
async fn wrong_tokens_are_refused() {
    let (rsa, ec, stranger) = (rsa_key(), ec_key(), rsa_key());
    let (rsa_jwk, ec_jwk) = (
        public(&rsa, Algorithm::RS256, "r"),
        public(&ec, Algorithm::ES256, "e"),
    );
    let public_key = serde_json::to_string(&rsa_jwk).unwrap();
    let (keys, url) = Keys::serve(&[rsa_jwk, ec_jwk]).await;
    let server = server(url).await;
    let refused = (401, json!({ "error": "signIn" }));
    let rs256 = |claims: &Value| encode(&header(Algorithm::RS256, "r"), claims, &rsa).unwrap();

    assert_eq!(
        sign_in(&server, |claims| rs256(&claims)).await.0,
        OK,
        "or the refusals below prove nothing"
    );
    server.sql("PRAGMA foreign_keys = ON; DELETE FROM accounts");

    let now = get_current_timestamp();
    for (name, value) in [
        ("aud", json!("someone-elses-app")),
        ("aud", json!(["our-app", "someone-elses-app"])),
        ("aud", json!(["our-app"])),
        ("aud", Value::Null),
        ("iss", json!("https://accounts.google.com.evil.test")),
        ("iss", json!("https://appleid.apple.com")),
        ("iss", Value::Null),
        ("exp", json!(now - 120)),
        ("exp", Value::Null),
        ("exp", json!("tomorrow")),
        ("nbf", json!(now + 3600)),
        ("nonce", json!(base64([0; 32]))),
        ("nonce", json!("")),
        ("nonce", Value::Null),
        ("sub", json!("")),
        ("sub", json!("a".repeat(256))),
        ("sub", Value::Null),
    ] {
        let answer = sign_in(&server, |claims| rs256(&with(claims, name, value.clone()))).await;
        assert_eq!(answer, refused, "{name} = {value}");
    }

    let none = |kind: &str| json!({ "alg": kind, "typ": "JWT", "kid": "r" });
    for kind in ["none", "None", "NONE", ""] {
        let answer = sign_in(&server, |claims| {
            format!("{}.{}.", encoded(&none(kind)), encoded(&claims))
        })
        .await;
        assert_eq!(answer, refused, "alg = {kind}");
        // With a signature from another token, and with none at all.
        let borrowed = sign_in(&server, |claims| {
            let signed = rs256(&claims);
            format!(
                "{}.{}",
                encoded(&none(kind)),
                signed.split_once('.').unwrap().1
            )
        });
        assert_eq!(borrowed.await, refused);
        assert_eq!(
            sign_in(&server, |claims| format!(
                "{}.{}",
                encoded(&none(kind)),
                encoded(&claims)
            ))
            .await,
            refused
        );
    }
    // Signing with the public key as if it were a shared secret.
    let secret = EncodingKey::from_secret(public_key.as_bytes()).unwrap();
    let answer = sign_in(&server, |claims| {
        encode(&header(Algorithm::HS256, "r"), &claims, &secret).unwrap()
    })
    .await;
    assert_eq!(answer, refused);
    // Another algorithm of the same family, one key under another's name, and a key nobody published.
    let answer = sign_in(&server, |claims| {
        encode(&header(Algorithm::RS512, "r"), &claims, &rsa).unwrap()
    })
    .await;
    assert_eq!(answer, refused);
    let answer = sign_in(&server, |claims| {
        encode(&header(Algorithm::ES256, "r"), &claims, &ec).unwrap()
    })
    .await;
    assert_eq!(answer, refused);
    let answer = sign_in(&server, |claims| {
        encode(&header(Algorithm::RS256, "r"), &claims, &stranger).unwrap()
    })
    .await;
    assert_eq!(answer, refused);
    let answer = sign_in(&server, |claims| {
        encode(&Header::new(Algorithm::RS256), &claims, &rsa).unwrap()
    })
    .await;
    assert_eq!(answer, refused);
    // A key the token brings along itself doesn't count.
    let own = Header {
        jwk: Some(public(&stranger, Algorithm::RS256, "r")),
        ..header(Algorithm::RS256, "r")
    };
    assert_eq!(
        sign_in(&server, |claims| encode(&own, &claims, &stranger).unwrap()).await,
        refused
    );
    // Changed after signing.
    let changed = sign_in(&server, |claims| {
        let token = rs256(&claims);
        let parts: Vec<&str> = token.split('.').collect();
        format!(
            "{}.{}.{}",
            parts[0],
            encoded(&with(claims, "sub", json!("99"))),
            parts[2]
        )
    });
    assert_eq!(changed.await, refused);
    for rubbish in ["", ".", "..", "a.b.c", "{}"] {
        assert_eq!(sign_in(&server, |_| rubbish.into()).await, refused);
    }

    // Unknown key names make us ask again at most now and then.
    let before = keys.asked();
    for name in ["x", "y", "z"] {
        let answer = sign_in(&server, |claims| {
            encode(&header(Algorithm::RS256, name), &claims, &rsa).unwrap()
        })
        .await;
        assert_eq!(answer, refused);
    }
    assert_eq!((before, keys.asked()), (1, 1));
    let nobody = rusqlite::Connection::open(&server.database).unwrap();
    let accounts: i64 = nobody
        .query_row("SELECT count(*) FROM accounts", [], |row| row.get(0))
        .unwrap();
    assert_eq!(accounts, 0);
}

#[tokio::test]
async fn when_the_provider_is_down_nobody_gets_in_and_it_recovers() {
    let rsa = rsa_key();
    let (keys, url) = Keys::serve(&[public(&rsa, Algorithm::RS256, "r")]).await;
    let server = server(url).await;
    let attempt = async || {
        sign_in(&server, |claims| {
            encode(&header(Algorithm::RS256, "r"), &claims, &rsa).unwrap()
        })
        .await
    };
    keys.0.lock().unwrap().0 = StatusCode::INTERNAL_SERVER_ERROR;
    assert_eq!(attempt().await, (503, json!({ "error": "provider" })));
    // A redirect isn't followed: the keys come from the one address we know.
    keys.0.lock().unwrap().0 = StatusCode::FOUND;
    assert_eq!(attempt().await, (503, json!({ "error": "provider" })));
    keys.0.lock().unwrap().0 = StatusCode::OK;
    assert_eq!(attempt().await.0, OK);
}
