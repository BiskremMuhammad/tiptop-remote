//! The passkey that a super admin has only for releasing. It is apart from the one for signing in, so neither can do the other's work.
//! This server never decides whose key counts for a release: whoever holds this machine could put in one of their own. That stands in the update repository.
use crate::{
    App,
    fail::{Fail, Result},
    job::{Held, Job, Run, Settings},
    second::{Asked, New, browser, session},
    secret::{Cookie, Hash},
    store::{self, User, now},
};
use aws_lc_rs::signature::{ECDSA_P256_SHA256_ASN1, UnparsedPublicKey};
use axum::{Json, extract::State as Shared, http::HeaderMap};
use base64::{
    Engine,
    prelude::{BASE64_STANDARD, BASE64_URL_SAFE_NO_PAD},
};
use rusqlite::{OptionalExtension, Transaction, params};
use serde::Deserialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    sync::{Arc, Mutex, PoisonError},
    time::{Duration, Instant},
};
use webauthn_rs::prelude::*;

/// What stands before the point in the public half of a P-256 key, as openssl and everybody else writes it (SPKI).
const P256: [u8; 27] = [
    0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a,
    0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00, 0x04,
];

/// What a new one needs. Whoever calls this has checked the fresh passkey and the role.
pub fn new_key(app: &App, db: &Transaction, user: &User, cookie: Hash) -> Result<Value> {
    if store::count(db, "release_keys", &user.id)? > 0 {
        return Err(Fail::FULL);
    }
    // For somebody of its own: Apple keeps one passkey for each person and page, so for the same one it would replace the one for signing in.
    let (mut question, state) = app
        .passkeys
        .start_passkey_registration(Uuid::new_v4(), "Release Tiptop", "Release Tiptop", None)
        .map_err(|_| Fail::BROKEN)?;
    if let Some(wishes) = &mut question.public_key.authenticator_selection {
        wishes.resident_key = Some(webauthn_rs_proto::ResidentKeyRequirement::Required);
        wishes.require_resident_key = true;
    }
    // ES256, which is P-256. The library would offer others first, and a browser takes the first that it can.
    let wishes = &mut question.public_key.pub_key_cred_params;
    wishes.retain(|one| one.alg == COSEAlgorithm::ES256 as i64);
    app.asked.put(cookie, Asked::NewReleaseKey(state));
    serde_json::to_value(question).map_err(|_| Fail::BROKEN)
}

/// The browser made it.
pub async fn add_key(
    Shared(app): Shared<Arc<App>>,
    headers: HeaderMap,
    Json(new): Json<New>,
) -> Result<Json<Value>> {
    app.store.with(|db| {
        let (user, cookie) = session(db, &headers)?;
        if !user.is_super() {
            return Err(Fail::NOT_YOURS);
        }
        let Some(Asked::NewReleaseKey(state)) = app.asked.take(&cookie) else {
            return Err(Fail::NO);
        };
        let passkey = app
            .passkeys
            .finish_passkey_registration(&new.passkey, &state)
            .map_err(|_| Fail::NO)?;
        let key = public(&passkey).ok_or(Fail::NO)?;
        let name = browser(&headers);
        let add = "INSERT OR IGNORE INTO release_keys (user, id, name, key, made) VALUES (?1, ?2, ?3, ?4, ?5)";
        if db.execute(add, params![user.id, passkey.cred_id(), name, key, now()])? == 0 {
            return Err(Fail::NO);
        }
        store::note(db, &user, "releaseKeyAdded", &name)?;
        Ok(Json(json!({})))
    })
}

pub fn remove_key(db: &Transaction, user: &User) -> Result<()> {
    if db.execute("DELETE FROM release_keys WHERE user = ?1", [user.id])? == 0 {
        return Err(Fail::NOT_HERE);
    }
    store::note(db, user, "releaseKeyRemoved", "")
}

/// For "Your sign-in". The public half is no secret: the owner carries it to where it counts.
pub fn shown(db: &Transaction, user: &User) -> Result<Option<Value>> {
    let find = "SELECT name, key, made FROM release_keys WHERE user = ?1";
    Ok(db
        .query_row(find, [user.id], |row| {
            let key = BASE64_STANDARD.encode(row.get::<_, Vec<u8>>(1)?);
            Ok(json!({ "name": row.get::<_, String>(0)?, "key": key, "made": row.get::<_, i64>(2)? }))
        })
        .optional()?)
}

/// Only P-256, which every device of ours makes: then whoever checks a release has one kind to check.
fn public(passkey: &Passkey) -> Option<Vec<u8>> {
    match &passkey.get_public_key().key {
        COSEKeyType::EC_EC2(point) if matches!(point.curve, ECDSACurve::SECP256R1) => {
            let (x, y): (&[u8], &[u8]) = (point.x.as_ref(), point.y.as_ref());
            (x.len() == 32 && y.len() == 32).then(|| [&P256[..], x, y].concat())
        }
        _ => None,
    }
}

// The button.

/// The first of the lines that the passkey signs: what it is for.
const PURPOSE: &str = "Release to everybody";
/// The page asks often while a version goes out.
const LOOK_AGAIN: Duration = Duration::from_secs(10);
/// Seconds until the job that was started has to be seen at GitHub.
const JOB_BEGINS: i64 = 120;

pub struct Releases {
    job: Option<Arc<Job>>,
    seen: tokio::sync::Mutex<Option<(Instant, Result<Seen>)>>,
    /// What was pressed here last, and when, in seconds. After a restart what GitHub shows has to do.
    sent: Mutex<Option<(i64, Held)>>,
}

#[derive(Clone)]
struct Seen {
    held: Option<Held>,
    run: Option<Run>,
    /// The build that everybody gets.
    out: u32,
}

/// What the passkey was asked to sign. It counts once.
pub struct Question {
    held: Held,
    text: String,
    id: Vec<u8>,
    /// The public half, as SPKI.
    key: Vec<u8>,
}

#[derive(Clone, Copy, Debug, PartialEq)]
enum State {
    /// Nothing waits.
    Nothing,
    Ready,
    Going,
    Out,
    Failed,
}

impl State {
    fn name(self) -> &'static str {
        match self {
            State::Nothing => "nothing",
            State::Ready => "ready",
            State::Going => "going",
            State::Out => "out",
            State::Failed => "failed",
        }
    }
}

impl Releases {
    pub fn new(settings: Option<Settings>) -> Self {
        Releases {
            job: settings.map(|settings| Arc::new(Job::new(settings))),
            seen: tokio::sync::Mutex::default(),
            sent: Mutex::default(),
        }
    }

    fn sent(&self) -> Option<(i64, Held)> {
        self.sent
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }
}

/// How it stands, and which version that is about.
async fn look(app: &App, is_fresh: bool) -> Result<(State, Option<Held>)> {
    let job = app.release.job.clone().ok_or(Fail::NOT_HERE)?;
    let mut seen = app.release.seen.lock().await;
    let known = seen
        .as_ref()
        .filter(|(at, _)| !is_fresh && at.elapsed() < LOOK_AGAIN);
    let now_seen = if let Some((_, known)) = known {
        known.clone()
    } else {
        let asks = tokio::task::spawn_blocking(move || Ok((job.held()?, job.last_run()?)));
        let (asked, out) = tokio::join!(asks, app.board.everybody());
        let asked = asked.unwrap_or(Err(Fail::BROKEN));
        let new = asked.and_then(|(held, run)| {
            let out = out.ok_or(Fail::GITHUB)?;
            Ok(Seen { held, run, out })
        });
        // Also when it failed: nobody asks GitHub faster for that.
        *seen = Some((Instant::now(), new.clone()));
        new
    }?;
    let began = match &now_seen.run {
        Some(run) => app.store.with(|db| {
            let find = "SELECT unixepoch(?1)";
            Ok(db.query_row(find, [&run.created_at], |row| row.get::<_, Option<i64>>(0))?)
        })?,
        None => None,
    };
    Ok(state(now_seen, began, app.release.sent(), now() / 1000))
}

/// $began: when the last run began. $sent: what was pressed here, and when.
fn state(
    seen: Seen,
    began: Option<i64>,
    sent: Option<(i64, Held)>,
    now: i64,
) -> (State, Option<Held>) {
    let Seen { held, run, out } = seen;
    let is_running = run.as_ref().is_some_and(|run| run.status != "completed");
    let is_good = run
        .as_ref()
        .is_some_and(|run| run.conclusion.as_deref() == Some("success"));
    // A newer one that waits is what counts now.
    let sent = sent.filter(|(_, sent)| is_running || held.as_ref().is_none_or(|held| held == sent));
    if let Some((at, sent)) = sent {
        // GitHub's clock may be a little behind ours.
        let is_ours = began.is_some_and(|began| began >= at - 5);
        let state = match () {
            () if out >= sent.build => State::Out,
            // Once the job is through, the list only needs to come online.
            () if is_ours && (is_running || is_good) => State::Going,
            () if is_ours || now - at > JOB_BEGINS => State::Failed,
            () => State::Going,
        };
        return (state, Some(sent));
    }
    let Some(held) = held.filter(|held| held.build > out) else {
        let state = if is_running {
            State::Going
        } else {
            State::Nothing
        };
        return (state, None);
    };
    let is_about_it = began.is_some_and(|began| began >= held.time);
    let state = match () {
        () if is_running || is_about_it && is_good => State::Going,
        () if is_about_it => State::Failed,
        () => State::Ready,
    };
    (state, Some(held))
}

/// Everybody who is signed in may see it. It doesn't keep a session alive.
pub async fn now_at(Shared(app): Shared<Arc<App>>, headers: HeaderMap) -> Result<Json<Value>> {
    let cookie = Cookie::Session.read(&headers).ok_or(Fail::OUT)?;
    app.store
        .with(|db| store::is_session(db, &cookie))?
        .then_some(())
        .ok_or(Fail::OUT)?;
    if app.release.job.is_none() {
        return Ok(Json(json!({ "state": "off" })));
    }
    let (state, held) = look(&app, false).await?;
    let held = held.map(|held| json!({ "id": held.id, "name": held.version, "build": held.build }));
    Ok(Json(json!({ "state": state.name(), "version": held })))
}

/// The version that the page showed when somebody pressed.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Wish {
    id: String,
}

/// The question to the release passkey. That one is the fresh proof here, so there is one finger and not two.
pub async fn ask(
    Shared(app): Shared<Arc<App>>,
    headers: HeaderMap,
    Json(wish): Json<Wish>,
) -> Result<Json<Value>> {
    let (id, key) = app.store.with(|db| {
        let (user, _) = session(db, &headers)?;
        if !user.is_super() {
            return Err(Fail::NOT_YOURS);
        }
        let find = "SELECT id, key FROM release_keys WHERE user = ?1";
        db.query_row(find, [user.id], |row| {
            Ok((row.get::<_, Vec<u8>>(0)?, row.get::<_, Vec<u8>>(1)?))
        })
        .optional()?
        .ok_or(Fail::NO_RELEASE_KEY)
    })?;
    let (State::Ready | State::Failed, Some(held)) = look(&app, true).await? else {
        return Err(Fail::ANOTHER);
    };
    if held.id != wish.id {
        return Err(Fail::ANOTHER);
    }
    let text = lines(&held, now() / 1000);
    let question = json!({ "publicKey": {
        "challenge": BASE64_URL_SAFE_NO_PAD.encode(&text),
        "rpId": app.config.host,
        "allowCredentials": [{ "type": "public-key", "id": BASE64_URL_SAFE_NO_PAD.encode(&id) }],
        "userVerification": "required",
        "timeout": crate::ASKED.as_millis() as u64,
    } });
    let cookie = Cookie::Session.read(&headers).ok_or(Fail::OUT)?;
    let asked = Question {
        held,
        text,
        id,
        key,
    };
    app.asked.put(cookie, Asked::Release(asked));
    Ok(Json(question))
}

/// The job builds the same lines from its own files.
fn lines(held: &Held, time: i64) -> String {
    let Held {
        id,
        version,
        build,
        zip,
        list,
        ..
    } = held;
    format!("{PURPOSE}\n{id}\n{version}\n{build}\n{zip}\n{list}\n{time}")
}

pub async fn release(
    Shared(app): Shared<Arc<App>>,
    headers: HeaderMap,
    Json(answer): Json<PublicKeyCredential>,
) -> Result<Json<Value>> {
    let job = app.release.job.clone().ok_or(Fail::NOT_HERE)?;
    let (user, asked) = app.store.with(|db| {
        let (user, cookie) = session(db, &headers)?;
        let Some(Asked::Release(asked)) = app.asked.take(&cookie) else {
            return Err(Fail::NO);
        };
        if !user.is_super() {
            return Err(Fail::NOT_YOURS);
        }
        // Removed since.
        let find = "SELECT count(*) FROM release_keys WHERE user = ?1 AND id = ?2";
        let count: i64 = db.query_row(find, params![user.id, asked.id], |row| row.get(0))?;
        if count != 1 {
            return Err(Fail::NO);
        }
        Ok((user, asked))
    })?;
    if !is_signed(&app, &asked, &answer) {
        return Err(Fail::NO);
    }
    let said = &answer.response;
    let yes = json!({
        "auth": BASE64_STANDARD.encode(&said.authenticator_data),
        "client": BASE64_STANDARD.encode(&said.client_data_json),
        "sign": BASE64_STANDARD.encode(&said.signature),
    });
    let held = asked.held;
    let pressed = now() / 1000;
    tokio::task::spawn_blocking(move || job.start(&yes))
        .await
        .map_err(|_| Fail::BROKEN)??;
    *app.release
        .sent
        .lock()
        .unwrap_or_else(PoisonError::into_inner) = Some((pressed, held.clone()));
    *app.release.seen.lock().await = None;
    app.store
        .with(|db| store::note(db, &user, "released", &held.version))?;
    Ok(Json(json!({})))
}

/// Only saves a useless start. The job looks at all of it again, and its word counts.
fn is_signed(app: &App, asked: &Question, answer: &PublicKeyCredential) -> bool {
    #[derive(Deserialize)]
    struct Client {
        r#type: String,
        challenge: String,
        origin: String,
        #[serde(default, rename = "crossOrigin")]
        is_framed: bool,
    }
    let said = &answer.response;
    let (auth, client): (&[u8], &[u8]) = (&said.authenticator_data, &said.client_data_json);
    let Ok(says) = serde_json::from_slice::<Client>(client) else {
        return false;
    };
    let signed = [auth, &Sha256::digest(client)].concat();
    let point = &asked.key[P256.len() - 1..];
    // A person is there (1), and showed who they are (4).
    AsRef::<[u8]>::as_ref(&answer.raw_id) == asked.id.as_slice()
        && auth.len() >= 37
        && auth[..32] == Sha256::digest(&app.config.host)[..]
        && auth[32] & 5 == 5
        && says.r#type == "webauthn.get"
        && says.challenge == BASE64_URL_SAFE_NO_PAD.encode(&asked.text)
        && says.origin == app.config.origin()
        && !says.is_framed
        && UnparsedPublicKey::new(&ECDSA_P256_SHA256_ASN1, point)
            .verify(&signed, &said.signature)
            .is_ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn held(build: u32) -> Held {
        Held {
            id: "a".repeat(32),
            version: "1.2.3".into(),
            build,
            zip: "b".repeat(64),
            list: "c".repeat(64),
            time: 1000,
        }
    }

    fn seen(held: Option<Held>, run: Option<(&str, Option<&str>)>, out: u32) -> Seen {
        let run = run.map(|(status, conclusion)| Run {
            status: status.into(),
            conclusion: conclusion.map(Into::into),
            created_at: String::new(),
        });
        Seen { held, run, out }
    }

    #[test]
    fn it_says_out_only_when_the_list_does() {
        let (running, good, bad) = (
            Some(("in_progress", None)),
            Some(("completed", Some("success"))),
            Some(("completed", Some("failure"))),
        );
        let is = |seen, began, sent: Option<(i64, Held)>, now| state(seen, began, sent, now).0;
        // Nothing was pressed here, also after a restart.
        assert_eq!(is(seen(None, None, 7), None, None, 2000), State::Nothing);
        assert_eq!(
            is(seen(Some(held(7)), None, 7), None, None, 2000),
            State::Nothing
        );
        assert_eq!(
            is(seen(Some(held(8)), None, 7), None, None, 2000),
            State::Ready
        );
        assert_eq!(
            is(seen(Some(held(8)), bad, 7), Some(900), None, 2000),
            State::Ready,
            "about another one"
        );
        assert_eq!(
            is(seen(Some(held(8)), bad, 7), Some(1100), None, 2000),
            State::Failed
        );
        assert_eq!(
            is(seen(Some(held(8)), good, 7), Some(1100), None, 2000),
            State::Going
        );
        assert_eq!(
            is(seen(None, running, 7), Some(1100), None, 2000),
            State::Going
        );
        // Pressed here.
        let sent = Some((1500, held(8)));
        assert_eq!(
            is(seen(Some(held(8)), bad, 7), Some(1100), sent.clone(), 1510),
            State::Going,
            "the run is an older one"
        );
        assert_eq!(
            is(seen(Some(held(8)), bad, 7), Some(1100), sent.clone(), 1700),
            State::Failed,
            "it never began"
        );
        assert_eq!(
            is(
                seen(Some(held(8)), running, 7),
                Some(1502),
                sent.clone(),
                9000
            ),
            State::Going
        );
        assert_eq!(
            is(seen(None, good, 7), Some(1502), sent.clone(), 9000),
            State::Going,
            "the list isn't there yet"
        );
        assert_eq!(
            is(seen(None, good, 8), Some(1502), sent.clone(), 9000),
            State::Out
        );
        assert_eq!(
            is(seen(Some(held(8)), bad, 7), Some(1502), sent.clone(), 1510),
            State::Failed
        );
        // The next one waits.
        assert_eq!(
            state(seen(Some(held(9)), good, 8), Some(900), sent, 9000),
            (State::Ready, Some(held(9)))
        );
    }

    #[test]
    fn what_is_signed_stays_as_the_job_builds_it() {
        let (b, c) = ("b".repeat(64), "c".repeat(64));
        let lines = lines(&held(8), 1_800_000_000);
        assert_eq!(
            lines,
            format!(
                "Release to everybody\n{}\n1.2.3\n8\n{b}\n{c}\n1800000000",
                "a".repeat(32)
            )
        );
    }
}
