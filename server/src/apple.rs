//! Apple's sign-in in a browser, for devices without Apple's own button. "Signing in with Apple in a browser" in `ACCOUNT.md`
//! describes the way, and why the app needs both a pickup code and its secret.
//!
//! Nothing here may be logged: not the form, the token, the name or the pickup code.
use crate::{
    App,
    api::Json,
    challenge::random,
    config::ProviderConfig,
    error::{Fail, Result},
    idtoken::Provider,
    limits::{Rule, Who},
};
use axum::{
    Extension, Form,
    extract::{State, rejection::FormRejection},
    http::{
        HeaderValue, StatusCode,
        header::{
            CONTENT_SECURITY_POLICY, CONTENT_TYPE, LOCATION, REFERRER_POLICY,
            X_CONTENT_TYPE_OPTIONS,
        },
    },
    response::{IntoResponse, Response},
};
use base64::{Engine, prelude::BASE64_STANDARD};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    time::{Duration, Instant},
};
use subtle::ConstantTimeEq;
use tiptop_account::{Hash, Id, Nonce, base64_bytes, clean_name, sha256};

/// How long a finished sign-in waits for its app, and how many wait at once. Only Apple's real tokens get this far.
const LIFETIME: Duration = Duration::from_secs(120);
const MOST_WAITING: usize = 2000;
/// For one person, so that nobody can take all places.
const MOST_FOR_ONE: usize = 5;
/// The address scheme only our Mac app's own sign-in window catches.
const SCHEME: &str = "com.biskremer.tiptop";
const ANDROID_APP: &str = "com.biskremer.tiptop";

pub struct InBrowser {
    /// Accepts our Services ID only, not the ids of our apps.
    provider: Provider,
    waiting: Waiting,
}

impl InBrowser {
    pub fn new(config: ProviderConfig) -> Self {
        InBrowser {
            provider: Provider::new(config),
            waiting: Waiting::default(),
        }
    }

    pub fn clean(&self) {
        self.waiting.clean();
    }
}

// MARK: Waiting for the app

#[cfg_attr(test, derive(Debug, PartialEq))]
struct Finished {
    token: String,
    name: Option<String>,
    /// SHA-256 of what only the app that started this knows.
    secret: Hash,
    nonce: Nonce,
    /// Apple's id for them.
    person: String,
    since: Instant,
}

/// Finished sign-ins, by the hash of their pickup code. Only in memory: after a restart the person tries again.
#[derive(Default)]
struct Waiting(Mutex<HashMap<Hash, Finished>>);

impl Waiting {
    /// Returns the pickup code.
    fn keep(&self, finished: Finished) -> Result<[u8; 32]> {
        let mut waiting = self.lock();
        // Sent twice, for example by a browser that got no answer: the last one counts. So one sign-in never takes two places.
        waiting.retain(|_, other| other.nonce != finished.nonce && other.is_fresh());
        let theirs = || (waiting.iter()).filter(|(_, other)| other.person == finished.person);
        if theirs().count() >= MOST_FOR_ONE {
            let oldest = theirs().min_by_key(|(_, other)| other.since);
            if let Some(oldest) = oldest.map(|(code, _)| *code) {
                waiting.remove(&oldest);
            }
        }
        if waiting.len() >= MOST_WAITING {
            return Err(Fail::FULL);
        }
        let code = random();
        waiting.insert(sha256(&[&code]), finished);
        Ok(code)
    }

    /// Whoever knows the code has one try.
    fn take(&self, code: &[u8; 32], secret: &[u8; 32]) -> Result<Finished> {
        let finished = self.lock().remove(&sha256(&[code])).ok_or(Fail::SIGN_IN)?;
        let is_right = bool::from(sha256(&[secret]).ct_eq(&finished.secret));
        if is_right && finished.is_fresh() {
            Ok(finished)
        } else {
            Err(Fail::SIGN_IN)
        }
    }

    fn clean(&self) {
        self.lock().retain(|_, finished| finished.is_fresh());
    }

    fn lock(&self) -> MutexGuard<'_, HashMap<Hash, Finished>> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

impl Finished {
    fn is_fresh(&self) -> bool {
        self.since.elapsed() < LIFETIME
    }
}

// MARK: Back to the app

/// What the app wrote into Apple's `state`: which app, which port, a random value of its own, and the hash of its secret.
#[derive(Debug, PartialEq)]
struct Started {
    app: Way,
    random: [u8; 32],
    secret: Hash,
}

/// The only three ways out of here.
#[derive(Debug, PartialEq)]
enum Way {
    Mac,
    Android,
    /// Windows and Linux: the app listens on this port, on the same computer.
    Port(u16),
}

impl Started {
    fn read(state: &str) -> Option<Self> {
        let parts: Vec<&str> = state.split('.').collect();
        let (app, random, secret) = match parts[..] {
            ["mac", random, secret] => (Way::Mac, random, secret),
            ["android", random, secret] => (Way::Android, random, secret),
            ["windows" | "linux", port, random, secret] => {
                (Way::Port(read_port(port)?), random, secret)
            }
            _ => return None,
        };
        Some(Started {
            app,
            random: from_hex(random)?,
            secret: from_hex(secret)?,
        })
    }

    /// Without a code when the person said no. Written anew from numbers, never copied from the request.
    fn answer(&self, code: Option<&[u8; 32]>, host: &str) -> Response {
        let random = hex(&self.random);
        let end = match code {
            Some(code) => format!("?code={}&state={random}", hex(code)),
            None => format!("?state={random}"),
        };
        match self.app {
            Way::Mac => go(&format!("{SCHEME}:/apple{end}")),
            Way::Port(port) => go(&format!("http://127.0.0.1:{port}/{end}")),
            // A browser on Android may not switch to an app by itself, only when someone taps.
            Way::Android => page(
                StatusCode::OK,
                if code.is_some() {
                    "Almost done"
                } else {
                    "Not signed in"
                },
                if code.is_some() {
                    "You’re signed in with Apple."
                } else {
                    "You stopped it."
                },
                &format!(
                    r#"<a href="https://{host}/v1/apple/app{}">Back to Tiptop</a>"#,
                    end.replace('&', "&amp;")
                ),
            ),
        }
    }
}

fn read_port(text: &str) -> Option<u16> {
    let port: u16 = text.parse().ok()?;
    (port >= 1024 && port.to_string() == text).then_some(port)
}

fn hex(bytes: &[u8; 32]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

fn from_hex(text: &str) -> Option<[u8; 32]> {
    let (first, second) = text.split_at_checked(32)?;
    let (Id(first), Id(second)) = (first.parse().ok()?, second.parse().ok()?);
    let mut bytes = [0; 32];
    bytes[..16].copy_from_slice(&first);
    bytes[16..].copy_from_slice(&second);
    Some(bytes)
}

// MARK: The calls

/// What Apple calls it when the person says no.
const CANCELLED: &str = "user_cancelled_authorize";

/// What Apple makes the browser send: a token, or an `error`. There is also a `code`, which we don't need.
#[derive(Deserialize)]
pub struct Answer {
    state: String,
    id_token: Option<String>,
    error: Option<String>,
    user: Option<String>,
}

/// `POST /v1/apple/return`. A person sees the answer, so it is always a page or the way back to the app.
pub async fn come_back(
    State(app): State<Arc<App>>,
    Extension(who): Extension<Who>,
    form: Result<Form<Answer>, FormRejection>,
) -> Response {
    let finish = async {
        app.limits.check(Rule::SignIn, who)?;
        let Form(answer) = form.map_err(|error| match error.into_response().status() {
            StatusCode::PAYLOAD_TOO_LARGE => Fail(StatusCode::PAYLOAD_TOO_LARGE, "tooLong"),
            _ => Fail::MALFORMED,
        })?;
        let apple = app.apple.as_ref().ok_or(Fail::BROKEN)?;
        let started = Started::read(&answer.state).ok_or(Fail::MALFORMED)?;
        let host = app.config.hosts.first().ok_or(Fail::BROKEN)?;
        if answer.error.as_deref() == Some(CANCELLED) {
            // Anyone can send this. It tells the app no more than that, and only the app that knows the random value listens.
            return Ok(started.answer(None, host));
        }
        let token = answer.id_token.ok_or(Fail::MALFORMED)?;
        let (person, nonce) = apple.provider.subject_and_nonce(&token).await?;
        let nonce = BASE64_STANDARD.decode(nonce).map_err(|_| Fail::NONCE)?;
        let nonce: Nonce = nonce.try_into().map_err(|_| Fail::NONCE)?;
        // Not used up yet: `/v1/signin` checks everything again and does that.
        app.challenges.check(&nonce)?;
        let code = apple.waiting.keep(Finished {
            token,
            name: answer.user.as_deref().and_then(name),
            secret: started.secret,
            nonce,
            person,
            since: Instant::now(),
        })?;
        Ok(started.answer(Some(&code), host))
    };
    finish
        .await
        .unwrap_or_else(|Fail(status, _)| try_again(status))
}

/// The browser says it, not Apple, so it is only a suggestion. Apple tells the name only the first time.
fn name(user: &str) -> Option<String> {
    let user: Value = serde_json::from_str(user).ok()?;
    let part = |key| user["name"][key].as_str().unwrap_or_default();
    clean_name(format!("{} {}", part("firstName"), part("lastName")).trim())
}

#[derive(Deserialize)]
pub struct Pickup {
    code: String,
    #[serde(with = "base64_bytes")]
    secret: [u8; 32],
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Picked {
    id_token: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    name: Option<String>,
}

/// `POST /v1/apple/collect`
pub async fn collect(
    State(app): State<Arc<App>>,
    Extension(who): Extension<Who>,
    Json(Pickup { code, secret }): Json<Pickup>,
) -> Result<Json<Picked>> {
    app.limits.check(Rule::SignIn, who)?;
    let code = from_hex(&code).ok_or(Fail::MALFORMED)?;
    let apple = app.apple.as_ref().ok_or(Fail::BROKEN)?;
    let Finished { token, name, .. } = apple.waiting.take(&code, &secret)?;
    Ok(Json(Picked {
        id_token: token,
        name,
    }))
}

/// `GET /v1/apple/app`: Android gives this address to our app. Whoever sees the page has no app that takes it.
pub async fn app_link() -> Response {
    try_again(StatusCode::OK)
}

/// `GET /.well-known/assetlinks.json`: which app Android may give our links to.
pub async fn android_app(State(app): State<Arc<App>>) -> Json<Value> {
    Json(json!([{
        "relation": ["delegate_permission/common.handle_all_urls"],
        "target": {
            "namespace": "android_app",
            "package_name": ANDROID_APP,
            "sha256_cert_fingerprints": app.config.android_fingerprints,
        },
    }]))
}

// MARK: What the browser gets

const STYLE: &str = "body{font:18px system-ui,sans-serif;color-scheme:light dark;max-width:22em;margin:20vh auto;padding:0 1.5em;text-align:center}a{display:inline-block;margin-top:1em;padding:.8em 1.4em;border-radius:2em;background:#0a66d8;color:#fff;text-decoration:none}";

/// 303 makes the browser ask for the new address without sending it the form.
fn go(address: &str) -> Response {
    match HeaderValue::from_str(address) {
        Ok(address) => careful((StatusCode::SEE_OTHER, [(LOCATION, address)]).into_response()),
        Err(_) => try_again(StatusCode::INTERNAL_SERVER_ERROR),
    }
}

fn try_again(status: StatusCode) -> Response {
    page(status, "Not signed in", "Try again in Tiptop.", "")
}

/// Everything given here is ours, never a part of the request.
fn page(status: StatusCode, title: &str, text: &str, link: &str) -> Response {
    let html = format!(
        r#"<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Tiptop</title><style>{STYLE}</style><h1>{title}</h1><p>{text}</p>{link}</html>"#
    );
    careful((status, [(CONTENT_TYPE, "text/html; charset=utf-8")], html).into_response())
}

/// No scripts, nothing from elsewhere, not inside another page, and no word to the next page about this one.
fn careful(mut answer: Response) -> Response {
    let style = BASE64_STANDARD.encode(sha256(&[STYLE.as_bytes()]));
    let policy = format!(
        "default-src 'none'; style-src 'sha256-{style}'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    );
    let headers = answer.headers_mut();
    if let Ok(policy) = HeaderValue::from_str(&policy) {
        headers.insert(CONTENT_SECURITY_POLICY, policy);
    }
    headers.insert(REFERRER_POLICY, HeaderValue::from_static("no-referrer"));
    headers.insert(X_CONTENT_TYPE_OPTIONS, HeaderValue::from_static("nosniff"));
    answer
}

#[cfg(test)]
mod tests {
    use super::*;

    fn finished(secret: &[u8; 32]) -> Finished {
        Finished {
            token: "token".into(),
            name: None,
            secret: sha256(&[secret]),
            nonce: random(),
            person: hex(&random()),
            since: Instant::now(),
        }
    }

    #[test]
    fn a_pickup_code_works_once_with_its_secret_and_not_after_two_minutes() {
        let (waiting, secret) = (Waiting::default(), random());
        let code = waiting.keep(finished(&secret)).unwrap();
        assert!(waiting.take(&random(), &secret).is_err());
        assert!(waiting.take(&code, &secret).is_ok());
        assert!(waiting.take(&code, &secret).is_err());

        let code = waiting.keep(finished(&secret)).unwrap();
        assert!(waiting.take(&code, &random()).is_err());
        assert!(
            waiting.take(&code, &secret).is_err(),
            "a wrong secret ends it"
        );

        let aged = |seconds| Finished {
            since: Instant::now() - Duration::from_secs(seconds),
            ..finished(&secret)
        };
        let code = waiting.keep(aged(110)).unwrap();
        assert!(waiting.take(&code, &secret).is_ok());
        let code = waiting.keep(aged(120)).unwrap();
        assert!(waiting.take(&code, &secret).is_err());
        waiting.keep(aged(120)).unwrap();
        waiting.clean();
        assert_eq!(waiting.lock().len(), 0);
    }

    #[test]
    fn only_so_many_wait_and_one_sign_in_waits_once() {
        let (waiting, secret) = (Waiting::default(), random());
        let nonce = random();
        let again = || Finished {
            nonce,
            ..finished(&secret)
        };
        let first = waiting.keep(again()).unwrap();
        let last = waiting.keep(again()).unwrap();
        assert!(waiting.take(&first, &secret).is_err());
        assert!(waiting.take(&last, &secret).is_ok());

        for _ in 0..MOST_WAITING {
            waiting.keep(finished(&secret)).unwrap();
        }
        assert_eq!(waiting.keep(finished(&secret)), Err(Fail::FULL));
        for old in waiting.lock().values_mut().take(1) {
            old.since -= LIFETIME;
        }
        assert!(
            waiting.keep(finished(&secret)).is_ok(),
            "an old one makes room"
        );
        assert_eq!(waiting.lock().len(), MOST_WAITING);
    }

    #[test]
    fn one_person_has_five_places_and_the_oldest_makes_room() {
        let (waiting, secret) = (Waiting::default(), random());
        let stranger = waiting.keep(finished(&secret)).unwrap();
        let sam = |seconds| Finished {
            person: "sam".into(),
            since: Instant::now() - Duration::from_secs(seconds),
            ..finished(&secret)
        };
        // Not in the order of their age.
        let codes = [30, 50, 40, 20, 10].map(|age| waiting.keep(sam(age)).unwrap());
        assert_eq!(waiting.lock().len(), 6);
        let newest = waiting.keep(sam(0)).unwrap();
        assert_eq!(waiting.lock().len(), 6);
        assert!(waiting.take(&codes[1], &secret).is_err(), "the oldest");
        for code in [codes[0], codes[2], codes[3], codes[4], newest, stranger] {
            assert!(waiting.take(&code, &secret).is_ok());
        }
        // Someone who already waits gets in even when everything is full.
        for _ in 0..MOST_FOR_ONE {
            waiting.keep(sam(0)).unwrap();
        }
        while waiting.lock().len() < MOST_WAITING {
            waiting.keep(finished(&secret)).unwrap();
        }
        assert!(waiting.keep(sam(0)).is_ok() && waiting.keep(finished(&secret)).is_err());
    }

    #[test]
    fn a_state_is_read_strictly() {
        let (r, s) = ("0a".repeat(32), "ff".repeat(32));
        let read = |text: &str| Started::read(text).map(|started| started.app);
        assert_eq!(read(&format!("mac.{r}.{s}")), Some(Way::Mac));
        assert_eq!(read(&format!("android.{r}.{s}")), Some(Way::Android));
        for port in [1024, 65535] {
            assert_eq!(
                read(&format!("windows.{port}.{r}.{s}")),
                Some(Way::Port(port))
            );
            assert_eq!(
                read(&format!("linux.{port}.{r}.{s}")),
                Some(Way::Port(port))
            );
        }
        for port in [
            "",
            "0",
            "80",
            "1023",
            "65536",
            "-1",
            "+8080",
            "08080",
            " 8080",
            "8080@evil.test",
            "1e4",
            "٨٠٨٠",
        ] {
            assert_eq!(read(&format!("windows.{port}.{r}.{s}")), None, "{port}");
        }
        for wrong in [
            String::new(),
            format!("ios.{r}.{s}"),
            format!("Mac.{r}.{s}"),
            format!("https://evil.test.{r}.{s}"),
            format!("windows.{r}.{s}"),
            format!("mac.8080.{r}.{s}"),
            format!("mac.{r}"),
            format!("mac.{r}.{s}.{s}"),
            format!("mac.{r}.{}", &s[2..]),
            format!("mac.{r}.{s}00"),
            format!("mac.{r}.{}", s.to_uppercase()),
            format!("mac.{}.{s}", "é".repeat(32)),
            format!("mac.{}.{s}", "%0".repeat(32)),
        ] {
            assert_eq!(read(&wrong), None, "{wrong}");
        }
    }

    #[test]
    fn a_name_is_only_a_suggestion() {
        let user = |first: &str, last: &str| {
            name(&json!({ "name": { "firstName": first, "lastName": last }, "email": "sam@example.com" }).to_string())
        };
        assert_eq!(user("Sam", "Doe"), Some("Sam Doe".into()));
        assert_eq!(user("سام", ""), Some("سام".into()));
        assert_eq!(
            user("Sa\u{0}m\n", "\u{1b}[31mDoe"),
            Some("Sam [31mDoe".into())
        );
        assert_eq!(user(&"é".repeat(60), ""), Some("é".repeat(48)));
        for nothing in [
            "",
            "{}",
            "[]",
            "null",
            r#"{"name":7}"#,
            r#"{"name":{"firstName":7}}"#,
        ] {
            assert_eq!(name(nothing), None, "{nothing}");
        }
        assert_eq!(user("\n", " "), None);
        // Characters that turn the text around or can't be seen.
        assert_eq!(
            user("\u{202e}Sam\u{2066}", "\u{200b}D\u{200f}oe\u{61c}"),
            Some("Sam Doe".into())
        );
        assert_eq!(user("\u{202e}", "\u{200b}"), None);
    }
}
