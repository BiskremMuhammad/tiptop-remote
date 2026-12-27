//! Checking who Apple or Google says a person is.
use crate::{
    address,
    config::ProviderConfig,
    error::{Fail, Result},
};
use axum::http::StatusCode;
use jsonwebtoken::{Algorithm, DecodingKey, Validation, decode, decode_header, jwk::JwkSet};
use serde::Deserialize;
use std::time::{Duration, Instant};
use tokio::sync::Mutex;

const FRESH: Duration = Duration::from_secs(60 * 60);
/// If the provider can't be reached, its last known keys still work for this long.
const USABLE: Duration = Duration::from_secs(24 * 60 * 60);
/// Tokens that name unknown keys must not make us ask the provider over and over.
const ASK_AGAIN: Duration = Duration::from_secs(30);
const LARGEST_ANSWER: u64 = 256 * 1024;

const ALGORITHMS: [Algorithm; 2] = [Algorithm::RS256, Algorithm::ES256];
const REFUSED: Fail = Fail::SIGN_IN;
const UNREACHABLE: Fail = Fail(StatusCode::SERVICE_UNAVAILABLE, "provider");

pub struct Provider {
    config: ProviderConfig,
    validation: Validation,
    http: ureq::Agent,
    keys: Mutex<Keys>,
}

#[derive(Default)]
struct Keys {
    set: Option<(JwkSet, Instant)>,
    asked: Option<Instant>,
}

#[derive(Deserialize)]
struct Claims {
    sub: String,
    nonce: String,
    /// A list of audiences isn't accepted: neither provider sends one.
    #[serde(rename = "aud")]
    _aud: String,
    #[serde(flatten)]
    address: address::Claims,
}

/// Who signed in. Never log this.
pub struct Person {
    /// The provider's own, unchanging id for them.
    pub subject: String,
    /// Only a confirmed one that counts. See [`address::Claims`].
    pub address: Option<String>,
}

impl Provider {
    pub fn new(config: ProviderConfig) -> Self {
        let mut validation = Validation::new(Algorithm::RS256);
        validation.set_required_spec_claims(&["exp", "iss", "aud", "sub"]);
        validation.set_issuer(&config.issuers);
        validation.set_audience(&config.audiences);
        validation.validate_nbf = true;
        let http = ureq::Agent::config_builder()
            .https_only(config.keys_url.starts_with("https://"))
            .max_redirects(0)
            .timeout_global(Some(Duration::from_secs(5)))
            .build()
            .new_agent();
        Provider {
            config,
            validation,
            http,
            keys: Mutex::default(),
        }
    }

    pub fn name(&self) -> &'static str {
        self.config.name
    }

    pub async fn person(&self, token: &str, nonce: &str) -> Result<Person> {
        let claims = self.claims(token).await?;
        if claims.nonce == nonce {
            Ok(Person {
                address: claims.address.address(self.name()),
                subject: claims.sub,
            })
        } else {
            Err(REFUSED)
        }
    }

    /// Who a token is about, and the nonce it was made for. Everything else about the token is right.
    pub async fn subject_and_nonce(&self, token: &str) -> Result<(String, String)> {
        let claims = self.claims(token).await?;
        Ok((claims.sub, claims.nonce))
    }

    async fn claims(&self, token: &str) -> Result<Claims> {
        let header = decode_header(token).map_err(|_| REFUSED)?;
        if !ALGORITHMS.contains(&header.alg) {
            return Err(REFUSED);
        }
        let key = self.key(&header.kid.ok_or(REFUSED)?).await?;
        // The library wants a list that fits the key, not every algorithm we allow. A key of another kind fails.
        let validation = Validation {
            algorithms: vec![header.alg],
            ..self.validation.clone()
        };
        let claims = decode::<Claims>(token, &key, &validation)
            .map_err(|_| REFUSED)?
            .claims;
        let right = !claims.sub.is_empty() && claims.sub.len() <= 255;
        if right { Ok(claims) } else { Err(REFUSED) }
    }

    async fn key(&self, id: &str) -> Result<DecodingKey> {
        // Held while asking, so many sign-ins at once ask once.
        let mut keys = self.keys.lock().await;
        let age = keys.set.as_ref().map(|(_, since)| since.elapsed());
        let known = keys.find(id);
        let is_fresh = age.is_some_and(|age| age < FRESH) && known.is_some();
        let asked_lately = keys.asked.is_some_and(|asked| asked.elapsed() < ASK_AGAIN);
        if !is_fresh && !asked_lately {
            keys.asked = Some(Instant::now());
            match self.fetch().await {
                Ok(set) => keys.set = Some((set, Instant::now())),
                Err(error) => {
                    tracing::warn!(
                        provider = self.config.name,
                        error,
                        "can't get the sign-in keys"
                    );
                    if keys.set.is_none() {
                        keys.asked = None; // nothing to fall back on, so the next sign-in tries again
                    }
                }
            }
        }
        match &keys.set {
            Some((_, since)) if since.elapsed() < USABLE => keys.find(id).ok_or(REFUSED),
            _ => Err(UNREACHABLE),
        }
    }

    async fn fetch(&self) -> Result<JwkSet, String> {
        let (http, url) = (self.http.clone(), self.config.keys_url.clone());
        let get = move || {
            let mut answer = http.get(&url).call().map_err(|error| error.to_string())?;
            if answer.status() != StatusCode::OK {
                return Err(format!("status {}", answer.status()));
            }
            let body = answer
                .body_mut()
                .with_config()
                .limit(LARGEST_ANSWER)
                .read_to_vec();
            serde_json::from_slice(&body.map_err(|error| error.to_string())?)
                .map_err(|error| error.to_string())
        };
        tokio::task::spawn_blocking(get)
            .await
            .map_err(|error| error.to_string())?
    }
}

impl Keys {
    fn find(&self, id: &str) -> Option<DecodingKey> {
        let (set, _) = self.set.as_ref()?;
        set.find(id).and_then(|key| DecodingKey::from_jwk(key).ok())
    }
}
