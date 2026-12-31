//! Checking who Google or Apple says a person is.
use crate::{
    config::Provider,
    fail::{Fail, Result},
};
use jsonwebtoken::{Algorithm, DecodingKey, Validation, decode, decode_header, jwk::JwkSet};
use serde::Deserialize;
use serde_json::Value;
use std::time::{Duration, Instant};
use tokio::sync::Mutex;

const FRESH: Duration = Duration::from_secs(60 * 60);
/// Tokens that name unknown keys must not make us ask the provider over and over.
const ASK_AGAIN: Duration = Duration::from_secs(30);
const LARGEST_ANSWER: u64 = 256 * 1024;

pub struct Checker {
    pub provider: Provider,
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
    /// A list isn't accepted: neither provider sends one.
    #[serde(rename = "aud")]
    _aud: String,
    #[serde(default)]
    email: Value,
    #[serde(default)]
    email_verified: Value,
    /// The company whose own account this is, only from Google.
    #[serde(default)]
    hd: Value,
}

/// Never log this.
pub struct Person {
    /// The provider's own, unchanging number for them.
    pub subject: String,
    /// Only one that the provider confirmed.
    pub email: Option<String>,
    /// The provider still knows that the address is theirs. Google does so only for Gmail and for companies that have their mail there: any other address it asked about once, maybe years ago.
    pub is_vouched: bool,
}

impl Checker {
    pub fn new(provider: Provider) -> Self {
        let mut validation = Validation::new(Algorithm::RS256);
        validation.set_required_spec_claims(&["exp", "iss", "aud", "sub"]);
        validation.set_issuer(&provider.issuers);
        validation.set_audience(&[&provider.client]);
        validation.validate_nbf = true;
        let http = ureq::Agent::config_builder()
            .https_only(provider.keys_url.starts_with("https://"))
            .max_redirects(0)
            .timeout_global(Some(Duration::from_secs(5)))
            .build()
            .new_agent();
        Checker {
            provider,
            validation,
            http,
            keys: Mutex::default(),
        }
    }

    pub async fn person(&self, token: &str, nonce: &str) -> Result<Person> {
        let header = decode_header(token).map_err(|_| Fail::NO)?;
        if header.alg != Algorithm::RS256 {
            return Err(Fail::NO);
        }
        let key = self.key(&header.kid.ok_or(Fail::NO)?).await?;
        let claims = decode::<Claims>(token, &key, &self.validation)
            .map_err(|_| Fail::NO)?
            .claims;
        if claims.nonce != nonce || claims.sub.is_empty() || claims.sub.len() > 255 {
            return Err(Fail::NO);
        }
        // Apple writes it as text at times.
        let is_confirmed =
            claims.email_verified == Value::Bool(true) || claims.email_verified == "true";
        let email = claims.email.as_str().filter(|email| {
            is_confirmed
                && email.len() <= 254
                && email.contains('@')
                && email.bytes().all(|byte| byte.is_ascii_graphic())
        });
        let has_company = claims.hd.as_str().is_some_and(|name| !name.is_empty());
        let email = email.map(str::to_ascii_lowercase);
        Ok(Person {
            is_vouched: email.as_ref().is_some_and(|email| {
                self.provider.name != "google" || email.ends_with("@gmail.com") || has_company
            }),
            subject: claims.sub,
            email,
        })
    }

    async fn key(&self, id: &str) -> Result<DecodingKey> {
        // Held while asking, so many sign-ins at once ask once.
        let mut keys = self.keys.lock().await;
        let is_fresh = keys
            .set
            .as_ref()
            .is_some_and(|(set, since)| since.elapsed() < FRESH && set.find(id).is_some());
        if !is_fresh && keys.asked.is_none_or(|asked| asked.elapsed() >= ASK_AGAIN) {
            keys.asked = Some(Instant::now());
            match self.fetch().await {
                Ok(set) => keys.set = Some((set, Instant::now())),
                Err(error) => {
                    tracing::warn!(
                        provider = self.provider.name,
                        error,
                        "can't get the sign-in keys"
                    );
                    keys.asked = None;
                }
            }
        }
        // Old keys don't count: here somebody can wait, or use their passkey.
        let set = keys
            .set
            .as_ref()
            .filter(|(_, since)| since.elapsed() < FRESH);
        let (set, _) = set.ok_or(Fail::PROVIDER)?;
        set.find(id)
            .and_then(|key| DecodingKey::from_jwk(key).ok())
            .ok_or(Fail::NO)
    }

    async fn fetch(&self) -> Result<JwkSet, String> {
        let (http, url) = (self.http.clone(), self.provider.keys_url.clone());
        let get = move || {
            let mut answer = http.get(&url).call().map_err(|error| error.to_string())?;
            if answer.status() != 200 {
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
