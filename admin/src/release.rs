//! The button that brings a version out to everybody, and takes it back. Whose passkey may press it stands in `releasers`.
use crate::{
    App, board,
    fail::{Fail, Result},
    job::{self, Done, Held, Job, Platform, Released, Settings},
    releasers::{self, Key, P256},
    second::{Asked, session},
    secret::Cookie,
    store::{self, now},
};
use aws_lc_rs::signature::{ECDSA_P256_SHA256_ASN1, UnparsedPublicKey};
use axum::{Json, extract::State as Shared, http::HeaderMap};
use base64::{
    Engine,
    prelude::{BASE64_STANDARD, BASE64_URL_SAFE_NO_PAD},
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    sync::{Arc, Mutex, PoisonError},
    time::{Duration, Instant},
};
use webauthn_rs::prelude::*;

/// What the passkey is for: its name, and the first of the lines that it signs.
pub const PURPOSE: &str = "Release to everybody";
/// The page asks often while a version goes out.
const LOOK_AGAIN: Duration = Duration::from_secs(10);
/// How long a press waits for the list of those that count.
const COUNTED_WITHIN: Duration = Duration::from_secs(3);
/// Seconds until the job that was started has to be seen at GitHub.
const JOB_BEGINS: i64 = 120;
/// Seconds until what the job did has to be seen.
const PUBLISHES: i64 = 1800;
/// How long the job takes a version back.
const TAKES_BACK: i64 = 24 * 3600;

pub struct Releases {
    job: Option<Arc<Job>>,
    /// In the order of `Platform::ALL`.
    each: [One; 2],
    /// Whose passkeys the job takes.
    pub counted: releasers::Seen,
}

/// One platform.
#[derive(Default)]
struct One {
    seen: tokio::sync::Mutex<Option<(Instant, Result<Seen>)>>,
    /// What was pressed here last. After a restart what the job wrote down has to do.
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
    runs: Vec<Run>,
    /// The build that everybody gets, and its name. 0 and none: nobody gets anything yet.
    out: u32,
    everybody: Option<board::Version>,
}

#[derive(Clone, Copy)]
struct Run {
    /// In seconds.
    began: i64,
    is_running: bool,
    is_good: bool,
}

/// What the passkey was asked to sign. It counts once.
pub struct Question {
    held: Held,
    text: String,
    /// Any of these may answer.
    keys: Vec<Key>,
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
    /// The job runs, and nobody pressed anything about this here.
    Busy,
    /// Nothing new goes out until the owner allows it on the Mac.
    Stopped,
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
    /// Whether any version ever went out from here.
    was_out: bool,
}

impl Releases {
    pub fn new(settings: Option<Settings>) -> Self {
        Releases {
            job: settings.map(|settings| Arc::new(Job::new(settings))),
            each: Default::default(),
            counted: Default::default(),
        }
    }

    pub fn job(&self) -> Option<Arc<Job>> {
        self.job.clone()
    }

    pub fn is_set_up(&self) -> bool {
        self.job.is_some()
    }

    fn of(&self, platform: Platform) -> &One {
        &self.each[platform as usize]
    }
}

impl One {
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
async fn look(app: &App, of: Platform, is_fresh: bool) -> Result<(Now, Option<Held>)> {
    let job = app.release.job.clone().ok_or(Fail::NOT_HERE)?;
    if app.board.list_for(of).is_none() {
        return Err(Fail::NOT_HERE);
    }
    let one = app.release.of(of);
    let mut seen = one.seen.lock().await;
    let known = seen
        .as_ref()
        .filter(|(at, _)| !is_fresh && at.elapsed() < LOOK_AGAIN);
    let now_seen = if let Some((_, known)) = known {
        known.clone()
    } else {
        let asks = tokio::task::spawn_blocking(move || {
            Ok((job.held(of)?, job.released(of)?, job.runs()?))
        });
        let (asked, out) = tokio::join!(asks, app.board.everybody(of));
        let asked = asked.unwrap_or(Err(Fail::BROKEN));
        let new = asked.and_then(|(held, released, runs)| {
            let everybody = out.ok_or(Fail::GITHUB)?;
            let runs = timed(app, runs)?;
            let out = everybody.as_ref().map_or(0, |one| one.build);
            Ok(Seen {
                held,
                released,
                runs,
                out,
                everybody,
            })
        });
        // Also when it failed: nobody asks GitHub faster for that.
        *seen = Some((Instant::now(), new.clone()));
        new
    }?;
    let mut now = stands(&now_seen, one.sent(), now() / 1000);
    now.everybody = now_seen.everybody;
    now.was_out = now_seen.released.out.is_some();
    Ok((now, now_seen.held))
}

fn timed(app: &App, runs: Vec<job::Run>) -> Result<Vec<Run>> {
    app.store.with(|db| {
        let mut find = db.prepare("SELECT unixepoch(?1)")?;
        let mut all = vec![];
        for run in runs {
            let began = find.query_row([&run.created_at], |row| row.get(0))?;
            let Some(began) = began else { continue };
            let is_running = run.status != "completed";
            let is_good = run.conclusion.as_deref() == Some("success");
            all.push(Run {
                began,
                is_running,
                is_good,
            });
        }
        Ok(all)
    })
}

/// The first run after a press. GitHub's clock may be a little behind ours.
fn run_of(runs: &[Run], pressed: i64) -> Option<&Run> {
    let after = runs.iter().filter(|run| run.began >= pressed - 5);
    after.min_by_key(|run| run.began)
}

/// $sent: what was pressed here.
fn stands(seen: &Seen, sent: Option<Sent>, now: i64) -> Now {
    let mut all = before_a_stop(seen, sent, now);
    let is_over = !matches!(
        all.state,
        State::Out | State::Going | State::Holding | State::TakingBack | State::Busy
    );
    if seen.released.is_stopped() && is_over {
        all = Now {
            state: State::Stopped,
            ..Now::default()
        };
    }
    all
}

fn before_a_stop(seen: &Seen, sent: Option<Sent>, now: i64) -> Now {
    let (released, out) = (&seen.released, seen.out);
    let went = |id: &str| released.out.as_ref().filter(|one| one.id == id);
    let is_back = |id: &str| went(id).is_some_and(|one| one.is_back);
    let is_held = |id: &str| released.held.as_ref().is_some_and(|one| one.id == id);
    let can_take_back =
        |id: &str| went(id).is_some_and(|one| !one.is_back && now - one.at < TAKES_BACK);
    let run = sent.as_ref().and_then(|sent| run_of(&seen.runs, sent.at));
    let is_refused = run.is_some_and(|run| !run.is_running && !run.is_good);

    let mut failed_hold = None;
    // Over when it was held or taken back since, or when a newer one waits.
    let sent = sent.filter(|sent| {
        let id = &sent.version.id;
        let is_past = seen.held.as_ref().is_some_and(|held| held.id != *id);
        !is_back(id) && !is_held(id) && !(is_past && !run.is_some_and(|run| run.is_running))
    });
    if let Some(sent) = sent {
        let (id, version) = (&sent.version.id, Some(sent.version.clone()));
        let is_under_way = match run {
            // What it did only needs to come online.
            Some(run) => run.is_running || run.is_good && now - sent.at <= PUBLISHES,
            None => now - sent.at <= JOB_BEGINS,
        };
        if is_under_way && (sent.is_hold || out < sent.version.build) {
            let state = match sent.is_hold {
                true if went(id).is_some() => State::TakingBack,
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
            failed_hold = Some(sent);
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
                has_mail: is_refused,
                ..Now::default()
            };
        }
    }

    let mut all = if seen.runs.iter().any(|run| run.is_running) {
        Now {
            state: State::Busy,
            ..Now::default()
        }
    } else if let Some(held) = waits(seen) {
        // A run that failed may have been for something else: a try of the setup, or another platform.
        Now {
            state: State::Ready,
            version: Some(held.into()),
            can_hold: true,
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
                () if out < one.build && now - one.at < PUBLISHES => State::Going,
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
    if let Some(sent) = failed_hold
        && all.version.as_ref() == Some(&sent.version)
    {
        (all.hold_failed, all.has_mail) = (true, is_refused);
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
    let mut all = serde_json::Map::new();
    for of in Platform::ALL {
        let is_off = !app.release.is_set_up() || app.board.list_for(of).is_none();
        let one = match is_off {
            true => json!({ "state": "off" }),
            // One that can't be seen doesn't hide the other.
            false => match look(&app, of, false).await {
                Ok((now, _)) => json!(now),
                Err(_) => json!({ "state": "unknown" }),
            },
        };
        all.insert(of.name().into(), one);
    }
    Ok(Json(all.into()))
}

/// The version that the page showed when somebody pressed.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Wish {
    #[serde(rename = "for")]
    platform: Platform,
    id: String,
}

/// The question to the release passkey. That one is the fresh proof here, so there is one finger and not two.
pub async fn ask(
    Shared(app): Shared<Arc<App>>,
    headers: HeaderMap,
    Json(wish): Json<Wish>,
) -> Result<Json<Value>> {
    let keys = app.store.with(|db| {
        let (user, _) = session(db, &headers)?;
        if !user.is_super() {
            return Err(Fail::NOT_YOURS);
        }
        Some(releasers::all(db, &user)?)
            .filter(|all| !all.is_empty())
            .ok_or(Fail::NO_RELEASE_KEY)
    })?;
    // Which ones count is only good to know here, so it never holds a release up.
    let counted = tokio::time::timeout(COUNTED_WITHIN, releasers::counted(&app));
    let (looked, counted) = tokio::join!(look(&app, wish.platform, true), counted);
    let (now_at, held) = looked?;
    let counted = counted.ok().flatten().and_then(Result::ok);
    let keys = releasers::offered(keys, counted.as_ref());
    let can_go = matches!(now_at.state, State::Ready | State::Failed);
    let held = held
        .filter(|held| can_go && held.id == wish.id)
        .ok_or(Fail::ANOTHER)?;
    let text = lines(&held, now() / 1000);
    let question = question(&app, &text, &keys);
    let cookie = Cookie::Session.read(&headers).ok_or(Fail::OUT)?;
    let asked = Question { held, text, keys };
    app.asked.put(cookie, Asked::Release(asked));
    Ok(Json(question))
}

/// What the browser asks the finger for: to sign $text with one of $keys.
fn question(app: &App, text: &str, keys: &[Key]) -> Value {
    let one =
        |key: &Key| json!({ "type": "public-key", "id": BASE64_URL_SAFE_NO_PAD.encode(&key.id) });
    let allowed: Vec<_> = keys.iter().map(one).collect();
    json!({ "publicKey": {
        "challenge": BASE64_URL_SAFE_NO_PAD.encode(text),
        "rpId": app.config.host,
        "allowCredentials": allowed,
        "userVerification": "required",
        "timeout": crate::ASKED.as_millis() as u64,
    } })
}

/// What was signed, as the job takes it.
fn yes(platform: Platform, answer: &PublicKeyCredential) -> Value {
    let said = &answer.response;
    json!({
        "for": platform,
        "auth": BASE64_STANDARD.encode(&said.authenticator_data),
        "client": BASE64_STANDARD.encode(&said.client_data_json),
        "sign": BASE64_STANDARD.encode(&said.signature),
    })
}

/// The job builds the same lines from its own files.
fn lines(held: &Held, time: i64) -> String {
    let Held {
        platform,
        id,
        version,
        build,
        zip,
        list,
        ..
    } = held;
    let platform = platform.name();
    format!("{PURPOSE}\n{platform}\n{id}\n{version}\n{build}\n{zip}\n{list}\n{time}")
}

pub async fn release(
    Shared(app): Shared<Arc<App>>,
    headers: HeaderMap,
    Json(answer): Json<PublicKeyCredential>,
) -> Result<Json<Value>> {
    let job = app.release.job.clone().ok_or(Fail::NOT_HERE)?;
    let (user, asked, left) = app.store.with(|db| {
        let (user, cookie) = session(db, &headers)?;
        let Some(Asked::Release(asked)) = app.asked.take(&cookie) else {
            return Err(Fail::NO);
        };
        if !user.is_super() {
            return Err(Fail::NOT_YOURS);
        }
        let left = releasers::all(db, &user)?;
        Ok((user, asked, left))
    })?;
    let Question { held, text, keys } = asked;
    let by = signed_by(&app, &text, &keys, &answer).ok_or(Fail::NO)?;
    let by = by.id.clone();
    // Not there any more: removed since.
    let name = left.into_iter().find(|one| one.id == by);
    let name = name.ok_or(Fail::NO)?.name;
    let yes = yes(held.platform, &answer);
    let pressed = now() / 1000;
    tokio::task::spawn_blocking(move || job.start(&yes))
        .await
        .map_err(|_| Fail::BROKEN)??;
    let one = app.release.of(held.platform);
    one.note((&held).into(), pressed, false).await;
    app.store.with(|db| {
        let what = named(held.platform, &held.version);
        releasers::note_release(db, &user, &by)?;
        store::note(db, &user, "released", &format!("{what}, with “{name}”"))
    })?;
    Ok(Json(json!({})))
}

/// For the log.
fn named(platform: Platform, version: &str) -> String {
    match platform {
        Platform::Mac => version.into(),
        Platform::Windows => format!("{version} for Windows"),
    }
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
    let (now_at, _) = look(&app, wish.platform, true).await?;
    let version = now_at
        .version
        .filter(|one| now_at.can_hold && one.id == wish.id);
    let version = version.ok_or(Fail::ANOTHER)?;
    let (pressed, word) = (
        now() / 1000,
        json!({ "for": wish.platform, "hold": version.id }),
    );
    tokio::task::spawn_blocking(move || job.start(&word))
        .await
        .map_err(|_| Fail::BROKEN)??;
    let one = app.release.of(wish.platform);
    one.note(version.clone(), pressed, true).await;
    app.store.with(|db| {
        store::note(
            db,
            &user,
            "releaseHeld",
            &named(wish.platform, &version.name),
        )
    })?;
    Ok(Json(json!({})))
}

/// Which of $keys signed exactly $text, if one did. Only saves a useless start: the job looks at all of it again, and its word counts.
fn signed_by<'a>(
    app: &App,
    text: &str,
    keys: &'a [Key],
    answer: &PublicKeyCredential,
) -> Option<&'a Key> {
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
    let says: Client = serde_json::from_slice(client).ok()?;
    let id: &[u8] = answer.raw_id.as_ref();
    let key = keys.iter().find(|one| one.id == id)?;
    let signed = [auth, &Sha256::digest(client)].concat();
    let point = &key.key[P256.len() - 1..];
    // A person is there (1), and showed who they are (4).
    let is_signed = auth.len() >= 37
        && auth[..32] == Sha256::digest(&app.config.host)[..]
        && auth[32] & 5 == 5
        && says.r#type == "webauthn.get"
        && says.challenge == BASE64_URL_SAFE_NO_PAD.encode(text)
        && says.origin == app.config.origin()
        && !says.is_framed
        && UnparsedPublicKey::new(&ECDSA_P256_SHA256_ASN1, point)
            .verify(&signed, &said.signature)
            .is_ok();
    is_signed.then_some(key)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn held(build: u32) -> Held {
        Held {
            platform: Platform::Mac,
            id: format!("{build:032x}"),
            version: "1.2.3".into(),
            build,
            zip: "b".repeat(64),
            list: "c".repeat(64),
            time: 1000,
        }
    }

    fn run(began: i64, is_running: bool, is_good: bool) -> Vec<Run> {
        vec![Run {
            began,
            is_running,
            is_good,
        }]
    }

    fn seen(held: Option<Held>, runs: Vec<Run>, out: u32) -> Seen {
        Seen {
            held,
            released: Released::default(),
            runs,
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
        let is = |seen, sent, now| stands(&seen, sent, now).state;
        // Nothing was pressed here, also after a restart.
        assert_eq!(is(seen(None, vec![], 7), None, 2000), State::Nothing);
        assert_eq!(
            is(seen(Some(held(7)), vec![], 7), None, 2000),
            State::Nothing
        );
        assert_eq!(is(seen(Some(held(8)), vec![], 7), None, 2000), State::Ready);
        let failed = || run(1100, false, false);
        assert_eq!(
            is(seen(Some(held(8)), failed(), 7), None, 2000),
            State::Ready,
            "it may have been a try"
        );
        assert_eq!(
            is(seen(Some(held(8)), run(1100, true, false), 7), None, 2000),
            State::Busy
        );
        // Pressed here.
        let sent = || sent(8, false);
        assert_eq!(
            is(seen(Some(held(8)), failed(), 7), sent(), 1510),
            State::Going,
            "the run is an older one"
        );
        let never = stands(&seen(Some(held(8)), failed(), 7), sent(), 1700);
        assert!(
            never.state == State::Failed && !never.has_mail,
            "it never began"
        );
        assert_eq!(
            is(seen(Some(held(8)), run(1502, true, false), 7), sent(), 9000),
            State::Going
        );
        let good = || run(1502, false, true);
        assert_eq!(
            is(seen(None, good(), 7), sent(), 2000),
            State::Going,
            "the list isn't there yet"
        );
        assert_eq!(
            is(seen(None, good(), 7), sent(), 9000),
            State::Failed,
            "it never came"
        );
        assert_eq!(is(seen(None, good(), 8), sent(), 9000), State::Out);
        let refused = || run(1502, false, false);
        let all = stands(&seen(Some(held(8)), refused(), 7), sent(), 1510);
        assert!(all.state == State::Failed && all.has_mail && all.can_hold);
        // What ran after ours says nothing about ours.
        let both = [run(1900, false, true), refused()].concat();
        assert_eq!(
            is(seen(Some(held(8)), both, 7), sent(), 2000),
            State::Failed
        );
        let both = [run(1900, false, false), good()].concat();
        assert_eq!(is(seen(Some(held(8)), both, 7), sent(), 2000), State::Going);
        // The next one waits.
        let next = stands(&seen(Some(held(9)), good(), 8), sent(), 9000);
        assert_eq!(
            (next.state, next.version),
            (State::Ready, Some((&held(9)).into()))
        );
    }

    #[test]
    fn a_held_version_one_taken_back_and_a_stop_say_so() {
        let with = |mut seen: Seen, out: Option<Done>, held: Option<Done>| {
            (seen.released.out, seen.released.held) = (out, held);
            seen
        };
        let good = || run(1502, false, true);
        // For a day it can be taken back, also after a restart.
        let out = with(seen(None, good(), 8), done(8, false), None);
        for sent in [None, sent(8, false)] {
            let fresh = stands(&out, sent.clone(), 2000);
            assert!(fresh.state == State::Out && fresh.can_hold);
            let later = stands(&out, sent, 1510 + TAKES_BACK);
            assert!(later.state == State::Out && !later.can_hold);
        }
        let is = |seen: &Seen, sent, now| stands(seen, sent, now).state;
        assert_eq!(is(&out, sent(8, true), 1501), State::TakingBack);
        let back = with(seen(None, good(), 7), done(8, true), None);
        // Also when a stop did it, and somebody had released it here.
        for sent in [None, sent(8, true), sent(8, false)] {
            assert_eq!(is(&back, sent, 2000), State::Back);
        }
        let on_its_way = with(seen(None, good(), 8), done(8, true), None);
        assert_eq!(
            is(&on_its_way, None, 2000),
            State::TakingBack,
            "the list still offers it"
        );

        let before = seen(Some(held(8)), run(1502, true, false), 7);
        assert_eq!(is(&before, sent(8, true), 2000), State::Holding);
        let kept = with(
            seen(Some(held(8)), good(), 7),
            done(7, false),
            done(8, false),
        );
        assert_eq!(is(&kept, sent(8, true), 2000), State::Held);
        assert!(!stands(&kept, None, 2000).can_hold);
        // The hold didn't work, so it can still go out.
        let refused = || run(1502, false, false);
        let failed = stands(&seen(Some(held(8)), refused(), 7), sent(8, true), 2000);
        assert!(
            failed.state == State::Ready
                && failed.hold_failed
                && failed.has_mail
                && failed.can_hold
        );
        let failed = stands(
            &with(seen(None, refused(), 8), done(8, false), None),
            sent(8, true),
            2000,
        );
        assert!(failed.state == State::Out && failed.hold_failed);
        // Something newer went out by another way.
        assert_eq!(
            is(
                &with(seen(None, vec![], 9), done(8, false), None),
                None,
                2000
            ),
            State::Nothing
        );

        for (word, state) in [
            ("null", State::Back),
            ("false", State::Back),
            ("{\"at\": 1}", State::Stopped),
            ("true", State::Stopped),
        ] {
            let mut stopped = back.clone();
            let text = format!("{{\"out\": null, \"held\": null, \"stop\": {word}}}");
            let Released { out, held, .. } = back.released.clone();
            stopped.released = Released {
                out,
                held,
                ..serde_json::from_str(&text).unwrap()
            };
            assert_eq!(is(&stopped, None, 2000), state, "{word}");
        }
    }

    #[test]
    fn what_is_signed_stays_as_the_job_builds_it() {
        let (b, c) = ("b".repeat(64), "c".repeat(64));
        let lines = lines(&held(8), 1_800_000_000);
        assert_eq!(
            lines,
            format!(
                "Release to everybody\nmac\n{}\n1.2.3\n8\n{b}\n{c}\n1800000000",
                "0".repeat(31) + "8"
            )
        );
    }
}
