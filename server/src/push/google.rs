//! Google's service, for Android. Our key signs for a token that is good for an hour, and that one goes with each message.
use super::{Line, Lost, Reaches, Ring, ask, forget, read};
use crate::{
    config::GooglePush,
    store::{Reach, Store, now},
};
use axum::{
    body::Body,
    http::{
        HeaderValue, Method, Request, StatusCode,
        header::{AUTHORIZATION, CONTENT_TYPE},
    },
};
use jsonwebtoken::{Algorithm, Header, get_current_timestamp};
use serde::Deserialize;
use serde_json::{Value, json};
use std::time::Duration;
use tokio::{sync::mpsc, time::Instant};

/// The names of the words and the channel in the app.
const WORDS: &str = "something_needs_you";
const CHANNEL: &str = "requests";
/// A new one takes the place of the last one, so they never pile up.
const ONE_AT_A_TIME: &str = "request";
/// Only to send messages, whatever else the account may do.
const SCOPE: &str = "https://www.googleapis.com/auth/firebase.messaging";
const SIGNED_NOTE: &str = "grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Ajwt-bearer";
/// Also who the note is for, so it stays the same when a test has its own Google.
const TOKEN_URL: &str = "https://oauth2.googleapis.com/token";
const LARGEST_TOKEN: usize = 8 * 1024;
/// A token is not used in its last minutes, or it could end on the way.
const SPARE: Duration = Duration::from_secs(5 * 60);
/// What Google may call a problem. The log gets nothing else that Google says.
const PROBLEMS: [&str; 16] = [
    "INTERNAL",
    "INVALID_ARGUMENT",
    "QUOTA_EXCEEDED",
    "SENDER_ID_MISMATCH",
    "THIRD_PARTY_AUTH_ERROR",
    "THIRD_PARTY_PERMISSION_DENIED",
    "UNAVAILABLE",
    UNREGISTERED,
    "UNSPECIFIED_ERROR",
    "access_denied",
    "deleted_client",
    "disabled_client",
    "invalid_client",
    "invalid_grant",
    "invalid_scope",
    "unauthorized_client",
];
const UNREGISTERED: &str = "UNREGISTERED";

/// Sends what is in the queue, one request after the other, until the server stops.
pub async fn send(store: Store, service: GooglePush, mut rings: mpsc::Receiver<Ring>) {
    let reaches = Reaches {
        google: true,
        ..Reaches::default()
    };
    let mut google = Google::new(service);
    while let Some(ring) = rings.recv().await {
        if let Some((expires, reach)) = read(&store, ring, reaches).await {
            forget(&store, google.push(reach, expires).await).await;
        }
    }
}

struct Google {
    service: GooglePush,
    tokens: Line,
    messages: Line,
    /// And until when it is used.
    token: Option<(Instant, HeaderValue)>,
    /// Whether Google took a message since the start. Until then it may be the wrong project, which knows none of the addresses.
    is_proven: bool,
    /// Whether the log says that addresses are kept because of that. Once is enough.
    has_warned: bool,
}

#[derive(Deserialize)]
struct Token {
    access_token: String,
    /// In seconds.
    expires_in: u64,
}

impl Google {
    fn new(service: GooglePush) -> Self {
        let line = |host: &str| {
            let trust = service.only_trust.as_ref();
            Line::new(host, service.port, service.patience, trust)
        };
        Google {
            tokens: line(&service.token_host),
            messages: line(&service.message_host),
            service,
            token: None,
            is_proven: false,
            has_warned: false,
        }
    }

    /// Returns those that Google says are gone for good, once it has taken a message since the start.
    async fn push(&mut self, left: Vec<Reach>, expires: i64) -> Vec<Reach> {
        let token = match self.token().await {
            Ok(token) => token,
            Err(problem) => {
                let service = &self.service.token_host;
                tracing::error!(
                    service,
                    problem,
                    "no token from Google, so nobody is notified"
                );
                return vec![];
            }
        };
        // Without an end Google would keep it for four weeks.
        let seconds = (expires - now()) / 1000;
        if seconds < 1 {
            return vec![];
        }
        let path = format!("/v1/projects/{}/messages:send", self.service.project);
        let url = self.messages.url(&path);
        let request = |reach: &Reach| message(&url, &token, &reach.address, seconds);
        let (mut is_refused, mut is_stale) = (false, false);
        let judge = |status, body: &[u8], _: &Reach| {
            is_stale |= status == StatusCode::UNAUTHORIZED;
            is_refused |= is_stale || status == StatusCode::FORBIDDEN;
            let problem = problem(body);
            // Only this says something about the address. A 400 can also be a mistake of ours, and a 404 without the word a wrong
            // project, and then one mistake would delete everybody's.
            let is_gone = status == StatusCode::NOT_FOUND && problem == Some(UNREGISTERED);
            (name(status, problem), is_gone)
        };
        let (sent, mut gone) = self.messages.notify(left, request, judge).await;
        // After the whole round, so that it doesn't matter which answer came first.
        self.is_proven |= sent > 0;
        if !self.is_proven && !gone.is_empty() {
            gone.clear();
            if !self.has_warned {
                self.has_warned = true;
                let service = &self.service.message_host;
                tracing::warn!(
                    service,
                    "Google took no notification since the start, so an address that it calls gone is kept. Is it the app's project?"
                );
            }
        }
        if is_refused {
            let service = &self.service.message_host;
            tracing::error!(service, "Google refuses the key, its rights or the project");
        }
        if is_stale {
            self.token = None;
        }
        gone
    }

    async fn token(&mut self) -> Result<HeaderValue, String> {
        if let Some((until, token)) = &self.token
            && Instant::now() < *until
        {
            return Ok(token.clone());
        }
        self.token = None;
        let asked = Instant::now();
        let (status, body) = self.ask_for_token().await?;
        if status != StatusCode::OK {
            return Err(name(status, problem(&body)));
        }
        let odd = |_| "an odd answer".to_owned();
        let answer: Token = serde_json::from_slice(&body).map_err(|_| odd(()))?;
        let token = format!("Bearer {}", answer.access_token);
        let mut token = HeaderValue::try_from(token).map_err(|_| odd(()))?;
        token.set_sensitive(true);
        let lifetime = Duration::from_secs(answer.expires_in.min(60 * 60));
        self.token = Some((asked + lifetime.saturating_sub(SPARE), token.clone()));
        Ok(token)
    }

    async fn ask_for_token(&mut self) -> Result<(StatusCode, Vec<u8>), String> {
        let note = self.note().ok_or("can't sign")?;
        for last in [false, true] {
            let connection = match self.tokens.connection().await {
                Ok(connection) => connection,
                Err(_) if !last => continue,
                Err(problem) => return Err(problem.into()),
            };
            let request = Request::builder()
                .method(Method::POST)
                .uri(self.tokens.url("/token"))
                .header(CONTENT_TYPE, "application/x-www-form-urlencoded")
                .body(Body::from(format!("{SIGNED_NOTE}&assertion={note}")));
            let patience = self.service.patience;
            match ask(connection, request.ok(), patience, Some(LARGEST_TOKEN)).await {
                Ok(answer) => return Ok(answer),
                Err(Lost::Cut) => self.tokens.connection = None,
                Err(Lost::Silent) => {
                    self.tokens.connection = None;
                    return Err("no answer".into());
                }
            }
        }
        Err("connection ended".into())
    }

    /// Says who we are and what the token is for, signed with our key.
    fn note(&self) -> Option<String> {
        let header = Header {
            kid: Some(self.service.key_id.clone()),
            ..Header::new(Algorithm::RS256)
        };
        let seconds = get_current_timestamp();
        let claims = json!({
            "iss": self.service.account,
            "scope": SCOPE,
            "aud": TOKEN_URL,
            "iat": seconds,
            "exp": seconds + 60 * 60,
        });
        jsonwebtoken::encode(&header, &claims, &self.service.key).ok()
    }
}

fn message(url: &str, token: &HeaderValue, id: &[u8], seconds: i64) -> Option<Request<Body>> {
    let message = json!({ "message": {
        "fid": std::str::from_utf8(id).ok()?,
        "android": {
            // Wakes a phone that sleeps.
            "priority": "HIGH",
            "ttl": format!("{seconds}s"),
            "collapse_key": ONE_AT_A_TIME,
            "notification": {
                "body_loc_key": WORDS,
                "channel_id": CHANNEL,
                "tag": ONE_AT_A_TIME,
                "sound": "default",
            },
        },
    }});
    Request::builder()
        .method(Method::POST)
        .uri(url)
        .header(AUTHORIZATION, token)
        .header(CONTENT_TYPE, "application/json")
        .body(Body::from(message.to_string()))
        .ok()
}

/// The word for what is wrong, if it is one we know. For a token it is `error` itself, for a message in a detail of Google's own kind.
fn problem(body: &[u8]) -> Option<&'static str> {
    const KIND: &str = "type.googleapis.com/google.firebase.fcm.v1.FcmError";
    let answer: Value = serde_json::from_slice(body).ok()?;
    let error = &answer["error"];
    let details = error["details"].as_array().into_iter().flatten();
    let mut words = details.filter(|detail| detail["@type"] == KIND);
    let word = match error.as_str() {
        Some(word) => word,
        None => words.next()?["errorCode"].as_str()?,
    };
    PROBLEMS.into_iter().find(|known| *known == word)
}

fn name(status: StatusCode, problem: Option<&str>) -> String {
    format!("{} {}", status.as_u16(), problem.unwrap_or("no reason"))
}
