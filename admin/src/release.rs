//! The passkey that a super admin has only for releasing. It is apart from the one for signing in, so neither can do the other's work.
//! This server never decides whose key counts for a release: whoever holds this machine could put in one of their own. That stands in the update repository.
use crate::{
    App, board,
    fail::{Fail, Result},
    job::{Done, Held, Job, Released, Run, Settings},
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
use serde::{Deserialize, Serialize};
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
/// How long the job takes a version back.
const TAKES_BACK: i64 = 24 * 3600;

pub struct Releases {
    job: Option<Arc<Job>>,
    seen: tokio::sync::Mutex<Option<(Instant, Result<Seen>)>>,
    /// What was pressed here last. After a restart what GitHub shows has to do.
    sent: Mutex<Option<Sent>>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
struct Version {
    id: String,
    name: String,
    build: u32,
}

impl From<&Held> for Version {
    fn from(one: &Held) -> Self {
        let (id, name) = (one.id.clone(), one.version.clone());
        Version {
            id,
            name,
            build: one.build,
        }
    }
}

impl From<&Done> for Version {
    fn from(one: &Done) -> Self {
        let (id, name) = (one.id.clone(), one.version.clone());
        Version {
            id,
            name,
            build: one.build,
        }
    }
}

#[derive(Clone)]
struct Sent {
    /// In seconds.
    at: i64,
    version: Version,
    is_hold: bool,
}

#[derive(Clone)]
struct Seen {
    held: Option<Held>,
    released: Released,
    run: Option<Run>,
    /// The build that everybody gets, and its name.
    out: u32,
    everybody: Option<board::Version>,
}

/// What the passkey was asked to sign. It counts once.
pub struct Question {
    held: Held,
    text: String,
    id: Vec<u8>,
    /// The public half, as SPKI.
    key: Vec<u8>,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
enum State {
    /// Nothing waits.
    #[default]
    Nothing,
    Ready,
    Going,
    Out,
    Failed,
    /// Somebody pressed "Hold", and the job isn't through.
    Holding,
    /// The same after it was out.
    TakingBack,
    /// It never goes to everybody.
    Held,
    /// It was out, and everybody is offered the one from before.
    Back,
    /// The job runs, and after a restart we don't know for what.
    Busy,
}

/// How it stands, as the page gets it.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
struct Now {
    state: State,
    version: Option<Version>,
    /// Before it goes out, and for a day after it.
    can_hold: bool,
    hold_failed: bool,
    /// The job itself said no. Then GitHub sends the owner the reason.
    has_mail: bool,
    /// What everybody gets right now. The board looks less often.
    everybody: Option<board::Version>,
}

impl Releases {
    pub fn new(settings: Option<Settings>) -> Self {
        Releases {
            job: settings.map(|settings| Arc::new(Job::new(settings))),
            seen: tokio::sync::Mutex::default(),
            sent: Mutex::default(),
        }
    }

    fn sent(&self) -> Option<Sent> {
        self.sent
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    async fn note(&self, version: Version, at: i64, is_hold: bool) {
        *self.sent.lock().unwrap_or_else(PoisonError::into_inner) = Some(Sent {
            at,
            version,
            is_hold,
        });
        *self.seen.lock().await = None;
    }
}

/// How it stands, and what waits.
async fn look(app: &App, is_fresh: bool) -> Result<(Now, Option<Held>)> {
    let job = app.release.job.clone().ok_or(Fail::NOT_HERE)?;
    let mut seen = app.release.seen.lock().await;
    let known = seen
        .as_ref()
        .filter(|(at, _)| !is_fresh && at.elapsed() < LOOK_AGAIN);
    let now_seen = if let Some((_, known)) = known {
        known.clone()
    } else {
        let asks = tokio::task::spawn_blocking(move || {
            Ok((job.held()?, job.released()?, job.last_run()?))
        });
        let (asked, out) = tokio::join!(asks, app.board.everybody());
        let asked = asked.unwrap_or(Err(Fail::BROKEN));
        let new = asked.and_then(|(held, released, run)| {
            let everybody = out.ok_or(Fail::GITHUB)?;
            Ok(Seen {
                held,
                released,
                run,
                out: everybody.build,
                everybody: Some(everybody),
            })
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
    let mut now = stands(&now_seen, began, app.release.sent(), now() / 1000);
    now.everybody = now_seen.everybody;
    Ok((now, now_seen.held))
}

/// $began: when the last run began. $sent: what was pressed here.
fn stands(seen: &Seen, began: Option<i64>, sent: Option<Sent>, now: i64) -> Now {
    let (released, out) = (&seen.released, seen.out);
    let status = seen
        .run
        .as_ref()
        .map(|run| (run.status.as_str(), run.conclusion.as_deref()));
    let is_running = status.is_some_and(|(status, _)| status != "completed");
    let is_good = status.is_some_and(|(_, end)| end == Some("success"));
    let is_back = |id: &str| {
        released
            .out
            .as_ref()
            .is_some_and(|one| one.is_back && one.id == id)
    };
    let is_held = |id: &str| released.held.as_ref().is_some_and(|one| one.id == id);
    // GitHub's clock may be a little behind ours.
    let of_ours = |sent: &Sent| began.is_some_and(|began| began >= sent.at - 5);
    // Once the job is through, what it did only needs to come online.
    let is_under_way = |sent: &Sent| match of_ours(sent) {
        true => is_running || is_good,
        false => now - sent.at <= JOB_BEGINS,
    };
    let can_take_back = |id: &str| {
        let one = released
            .out
            .as_ref()
            .filter(|one| one.id == id && !one.is_back);
        one.is_some_and(|one| now - one.at < TAKES_BACK)
    };

    let is_hold = sent.as_ref().is_some_and(|sent| sent.is_hold);
    let mut failed_hold = None;
    // Over when it was held or taken back since, or when a newer one waits.
    let sent = sent.filter(|sent| {
        let is_past = seen
            .held
            .as_ref()
            .is_some_and(|held| held.id != sent.version.id);
        let is_over = is_past && !is_running;
        !is_back(&sent.version.id) && !is_held(&sent.version.id) && !is_over
    });
    if let Some(sent) = sent {
        let (version, is_ours) = (Some(sent.version.clone()), of_ours(&sent));
        let id = &sent.version.id;
        if is_under_way(&sent) && (sent.is_hold || out < sent.version.build) {
            let was_out = released.out.as_ref().is_some_and(|one| one.id == *id);
            let state = match sent.is_hold {
                true if was_out => State::TakingBack,
                true => State::Holding,
                false => State::Going,
            };
            return Now {
                state,
                version,
                ..Now::default()
            };
        }
        if sent.is_hold {
            failed_hold = Some((sent, is_ours));
        } else if out >= sent.version.build {
            let can_hold = can_take_back(id);
            return Now {
                state: State::Out,
                version,
                can_hold,
                ..Now::default()
            };
        } else {
            let can_hold = seen.held.is_some();
            return Now {
                state: State::Failed,
                version,
                can_hold,
                has_mail: is_ours,
                ..Now::default()
            };
        }
    }

    let mut all = if is_running {
        Now {
            state: State::Busy,
            ..Now::default()
        }
    } else if let Some(held) = waits(seen) {
        // What failed there may have been a hold.
        let is_about_it = !is_hold && began.is_some_and(|began| began >= held.time);
        let has_failed = is_about_it && !is_good;
        let state = if has_failed {
            State::Failed
        } else {
            State::Ready
        };
        Now {
            state,
            version: Some(held.into()),
            can_hold: true,
            has_mail: has_failed,
            ..Now::default()
        }
    } else {
        let newest = [&released.out, &released.held]
            .into_iter()
            .flatten()
            .max_by_key(|one| one.build);
        newest.map_or_else(Now::default, |one| {
            let state = match () {
                () if is_held(&one.id) => State::Held,
                () if one.is_back && out >= one.build => State::TakingBack,
                () if one.is_back => State::Back,
                () if out == one.build => State::Out,
                // The list is on its way. Not for ever: then something else is wrong.
                () if out < one.build && now - one.at < 3600 => State::Going,
                () => return Now::default(),
            };
            let can_hold = state == State::Out && can_take_back(&one.id);
            Now {
                state,
                version: Some(one.into()),
                can_hold,
                ..Now::default()
            }
        })
    };
    if let Some((sent, is_ours)) = failed_hold
        && all.version.as_ref() == Some(&sent.version)
    {
        (all.hold_failed, all.has_mail) = (true, is_ours);
    }
    all
}

/// What can still go out. The file may stay a moment longer than what it is about.
fn waits(seen: &Seen) -> Option<&Held> {
    let done = [&seen.released.out, &seen.released.held];
    let held = seen.held.as_ref().filter(|held| held.build > seen.out)?;
    done.into_iter()
        .flatten()
        .all(|one| one.id != held.id)
        .then_some(held)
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
    Ok(Json(json!(look(&app, false).await?.0)))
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
    let (now_at, held) = look(&app, true).await?;
    let can_go = matches!(now_at.state, State::Ready | State::Failed);
    let held = held
        .filter(|held| can_go && held.id == wish.id)
        .ok_or(Fail::ANOTHER)?;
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
    app.release.note((&held).into(), pressed, false).await;
    app.store
        .with(|db| store::note(db, &user, "released", &held.version))?;
    Ok(Json(json!({})))
}

/// Before a release that version then never goes to everybody, and for a day after it everybody is offered the one from before again.
/// It needs no finger: whoever presses it can only keep something back.
pub async fn hold(
    Shared(app): Shared<Arc<App>>,
    headers: HeaderMap,
    Json(wish): Json<Wish>,
) -> Result<Json<Value>> {
    let job = app.release.job.clone().ok_or(Fail::NOT_HERE)?;
    let user = app.store.with(|db| {
        let (user, _) = session(db, &headers)?;
        user.is_super().then_some(user).ok_or(Fail::NOT_YOURS)
    })?;
    let (now_at, _) = look(&app, true).await?;
    let version = now_at
        .version
        .filter(|one| now_at.can_hold && one.id == wish.id);
    let version = version.ok_or(Fail::ANOTHER)?;
    let (pressed, word) = (now() / 1000, json!({ "hold": version.id }));
    tokio::task::spawn_blocking(move || job.start(&word))
        .await
        .map_err(|_| Fail::BROKEN)??;
    app.release.note(version.clone(), pressed, true).await;
    app.store
        .with(|db| store::note(db, &user, "releaseHeld", &version.name))?;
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
            id: format!("{build:032x}"),
            version: "1.2.3".into(),
            build,
            zip: "b".repeat(64),
            list: "c".repeat(64),
            time: 1000,
        }
    }

    const RUNNING: Option<(&str, Option<&str>)> = Some(("in_progress", None));
    const GOOD: Option<(&str, Option<&str>)> = Some(("completed", Some("success")));
    const BAD: Option<(&str, Option<&str>)> = Some(("completed", Some("failure")));

    fn seen(held: Option<Held>, run: Option<(&str, Option<&str>)>, out: u32) -> Seen {
        let run = run.map(|(status, conclusion)| Run {
            status: status.into(),
            conclusion: conclusion.map(Into::into),
            created_at: String::new(),
        });
        Seen {
            held,
            released: Released::default(),
            run,
            out,
            everybody: None,
        }
    }

    fn done(build: u32, is_back: bool) -> Option<Done> {
        let Held { id, version, .. } = held(build);
        Some(Done {
            id,
            version,
            build,
            at: 1510,
            is_back,
        })
    }

    fn sent(build: u32, is_hold: bool) -> Option<Sent> {
        Some(Sent {
            at: 1500,
            version: (&held(build)).into(),
            is_hold,
        })
    }

    #[test]
    fn it_says_out_only_when_the_list_does() {
        let is = |seen, began, sent, now| stands(&seen, began, sent, now).state;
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
            is(seen(Some(held(8)), BAD, 7), Some(900), None, 2000),
            State::Ready,
            "about another one"
        );
        assert_eq!(
            is(seen(Some(held(8)), BAD, 7), Some(1100), None, 2000),
            State::Failed
        );
        assert_eq!(
            is(seen(Some(held(8)), RUNNING, 7), Some(1100), None, 2000),
            State::Busy
        );
        // Pressed here.
        let sent = || sent(8, false);
        assert_eq!(
            is(seen(Some(held(8)), BAD, 7), Some(1100), sent(), 1510),
            State::Going,
            "the run is an older one"
        );
        assert_eq!(
            is(seen(Some(held(8)), BAD, 7), Some(1100), sent(), 1700),
            State::Failed,
            "it never began"
        );
        assert!(!stands(&seen(Some(held(8)), BAD, 7), Some(1100), sent(), 1700).has_mail);
        assert_eq!(
            is(seen(Some(held(8)), RUNNING, 7), Some(1502), sent(), 9000),
            State::Going
        );
        assert_eq!(
            is(seen(None, GOOD, 7), Some(1502), sent(), 9000),
            State::Going,
            "the list isn't there yet"
        );
        assert_eq!(
            is(seen(None, GOOD, 8), Some(1502), sent(), 9000),
            State::Out
        );
        let failed = stands(&seen(Some(held(8)), BAD, 7), Some(1502), sent(), 1510);
        assert!(failed.state == State::Failed && failed.has_mail && failed.can_hold);
        // The next one waits.
        let next = stands(&seen(Some(held(9)), GOOD, 8), Some(900), sent(), 9000);
        assert_eq!(
            (next.state, next.version),
            (State::Ready, Some((&held(9)).into()))
        );
    }

    #[test]
    fn a_held_version_and_one_taken_back_say_so() {
        let with = |mut seen: Seen, out: Option<Done>, held: Option<Done>| {
            seen.released = Released { out, held };
            seen
        };
        // For a day it can be taken back, also after a restart.
        let out = with(seen(None, GOOD, 8), done(8, false), None);
        for sent in [None, sent(8, false)] {
            let fresh = stands(&out, Some(1502), sent.clone(), 2000);
            assert!(fresh.state == State::Out && fresh.can_hold);
            let later = stands(&out, Some(1502), sent, 1510 + TAKES_BACK);
            assert!(later.state == State::Out && !later.can_hold);
        }
        let is = |seen: &Seen, began, sent, now| stands(seen, began, sent, now).state;
        assert_eq!(is(&out, Some(1502), sent(8, true), 1501), State::TakingBack);
        let back = with(seen(None, GOOD, 7), done(8, true), None);
        // Also when a stop did it, and somebody had released it here.
        for sent in [None, sent(8, true), sent(8, false)] {
            assert_eq!(is(&back, Some(1502), sent, 2000), State::Back);
        }
        let on_its_way = with(seen(None, GOOD, 8), done(8, true), None);
        assert_eq!(
            is(&on_its_way, Some(1502), None, 2000),
            State::TakingBack,
            "the list still offers it"
        );

        let before = seen(Some(held(8)), RUNNING, 7);
        assert_eq!(is(&before, Some(1502), sent(8, true), 2000), State::Holding);
        let kept = with(seen(Some(held(8)), GOOD, 7), done(7, false), done(8, false));
        assert_eq!(is(&kept, Some(1502), sent(8, true), 2000), State::Held);
        assert!(!stands(&kept, Some(1502), None, 2000).can_hold);
        // The hold didn't work, so it can still go out.
        let failed = stands(
            &seen(Some(held(8)), BAD, 7),
            Some(1502),
            sent(8, true),
            2000,
        );
        assert!(
            failed.state == State::Ready
                && failed.hold_failed
                && failed.has_mail
                && failed.can_hold
        );
        let failed = stands(
            &with(seen(None, BAD, 8), done(8, false), None),
            Some(1502),
            sent(8, true),
            2000,
        );
        assert!(failed.state == State::Out && failed.hold_failed);
        // Something newer went out by another way.
        assert_eq!(
            is(
                &with(seen(None, None, 9), done(8, false), None),
                None,
                None,
                2000
            ),
            State::Nothing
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
                "0".repeat(31) + "8"
            )
        );
    }
}
