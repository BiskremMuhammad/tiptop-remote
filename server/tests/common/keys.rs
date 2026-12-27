//! Keys of our own that sign ID tokens, and a server that publishes them, as Apple's and Google's do.
use aws_lc_rs::{
    encoding::AsDer,
    rand::SystemRandom,
    rsa::{KeyPair, KeySize},
    signature::{ECDSA_P256_SHA256_FIXED_SIGNING, EcdsaKeyPair},
};
use axum::{Router, extract::State, http::StatusCode, response::IntoResponse, routing::get};
use jsonwebtoken::{Algorithm, EncodingKey, Header, jwk::Jwk};
use serde_json::json;
use std::sync::{Arc, Mutex};

pub fn rsa_key() -> EncodingKey {
    google().0
}

/// Also with the wrapper, as in the file of a service account.
pub fn google() -> (EncodingKey, Vec<u8>) {
    let key = KeyPair::generate(KeySize::Rsa2048)
        .unwrap()
        .as_der()
        .unwrap();
    // The library wants the RSA key inside the PKCS#8 wrapper, whose header has 26 bytes at this size.
    let inside = EncodingKey::from_rsa_der(&key.as_ref()[26..]);
    (inside, key.as_ref().into())
}

pub fn ec_key() -> EncodingKey {
    let key = EcdsaKeyPair::generate_pkcs8(&ECDSA_P256_SHA256_FIXED_SIGNING, &SystemRandom::new())
        .unwrap();
    EncodingKey::from_ec_der(key.as_ref())
}

pub fn public(key: &EncodingKey, algorithm: Algorithm, id: &str) -> Jwk {
    let mut jwk = Jwk::from_encoding_key(key, algorithm).unwrap();
    jwk.common.key_id = Some(id.into());
    jwk
}

/// What the key server answers, and how often it was asked.
#[derive(Clone)]
pub struct Keys(pub Arc<Mutex<(StatusCode, String, u32)>>);

impl Keys {
    pub async fn serve(keys: &[Jwk]) -> (Self, String) {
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
    pub fn asked(&self) -> u32 {
        self.0.lock().unwrap().2
    }
}

pub fn header(algorithm: Algorithm, key: &str) -> Header {
    Header {
        kid: Some(key.into()),
        ..Header::new(algorithm)
    }
}
