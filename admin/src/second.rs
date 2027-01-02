//! The second step, and everything that asks for a fresh proof. A passkey counts as both steps, because it always demands the finger,
//! the face or the device's password. What a passkey signs is checked by webauthn-rs, never by us.
use crate::{
    App,
    fail::{Fail, Result},
    limits::{Rule, caller},
    login::{half, has_way, leave_for},
    release, releasers,
    secret::{Cookie, Hash, hash, random, text},
    store::{self, Id, User, now},
    team::{self, Role},
    testers::{self, Platform},
};
use axum::{
    Json,
    extract::State,
    http::{
        HeaderMap,
        header::{SET_COOKIE, USER_AGENT},
    },
    response::{AppendHeaders, IntoResponse, Response},
};
use base64::{Engine, prelude::BASE64_URL_SAFE_NO_PAD};
use rusqlite::{OptionalExtension, Transaction, params};
use serde::Deserialize;
use serde_json::{Value, json};
use std::sync::Arc;
use totp_rs::{Builder, Secret, Totp};
use uuid::Uuid;
use webauthn_rs::prelude::*;

const RECOVERY_CODES: usize = 10;
const MOST_PASSKEYS: i64 = 20;

/// What we asked a browser, by the hash of its cookie. Only the last question of each counts, and only once.
pub enum Asked {
    SignIn(DiscoverableAuthentication),
    Second(PasskeyAuthentication),
    /// The proof is good for exactly this.
    Proof(What, PasskeyAuthentication),
    NewPasskey(PasskeyRegistration),
    /// Only for releasing, see `releasers`.
    NewReleaseKey(PasskeyRegistration),
    Release(release::Question),
}

/// What needs a fresh proof.
#[derive(Clone, Debug, Deserialize, PartialEq)]
#[serde(tag = "what", rename_all = "camelCase", deny_unknown_fields)]
pub enum What {
    AddPasskey,
    RemovePasskey { id: String },
    AddCode,
    RemoveCode,
    NewRecovery,
    AddWay { provider: String },
    RemoveWay { provider: String },
    Invite { email: String, role: Role },
    TakeBack { email: String },
    SetRole { id: String, role: Role },
    RemoveMember { id: String },
    AddTester { email: String, on: Vec<Platform> },
    SetTester { email: String, on: Vec<Platform> },
    TesterDone { email: String, on: Platform },
    AddReleaseKey,
    RemoveReleaseKey { id: String },
}

impl What {
    /// Everything about oneself is for everybody. About others, and for what goes to everybody, it takes the role, and always a passkey: never a code.
    fn may(&self, user: &User) -> Result<bool> {
        let (is_about_others, may) = match self {
            What::Invite { .. }
            | What::TakeBack { .. }
            | What::SetRole { .. }
            | What::RemoveMember { .. }
            | What::AddReleaseKey
            | What::RemoveReleaseKey { .. } => (true, user.is_super()),
            What::AddTester { .. } | What::SetTester { .. } | What::TesterDone { .. } => {
                (true, testers::may_see(user))
            }
            _ => (false, true),
        };
        if may {
            Ok(is_about_others)
        } else {
            Err(Fail::NOT_YOURS)
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Proof {
    Passkey(Box<PublicKeyCredential>),
    Code(String),
    Recovery(String),
}

#[derive(Deserialize)]
pub struct Do {
    #[serde(rename = "do")]
    what: What,
    proof: Proof,
}

#[derive(Deserialize)]
pub struct New {
    pub name: String,
    pub passkey: RegisterPublicKeyCredential,
}

/// One for signing in, or one for releasing: no two have the same id.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Rename {
    id: String,
    name: String,
}

#[derive(Deserialize)]
pub struct Typed {
    code: String,
}

// MARK: Signing in

/// Signing in with a passkey alone: the browser shows which ones there are.
pub async fn ask_sign_in(State(app): State<Arc<App>>, headers: HeaderMap) -> Result<Response> {
    app.limits.count(Rule::SignIn(caller(&headers)))?;
    let (mut question, state) = app
        .passkeys
        .start_discoverable_authentication()
        .map_err(|_| Fail::BROKEN)?;
    // "Conditional" waits in a text field. Ours is a button.
    question.mediation = None;
    let cookie = text(&random::<32>());
    app.asked.put(hash(&cookie), Asked::SignIn(state));
    Ok((
        AppendHeaders([(
            SET_COOKIE,
            Cookie::Asked.set(&cookie, crate::ASKED.as_secs()),
        )]),
        Json(question),
    )
        .into_response())
}

pub async fn sign_in(
    State(app): State<Arc<App>>,
    headers: HeaderMap,
    Json(answer): Json<PublicKeyCredential>,
) -> Result<Response> {
    app.limits.count(Rule::SignIn(caller(&headers)))?;
    let asked = Cookie::Asked
        .read(&headers)
        .and_then(|cookie| app.asked.take(&cookie));
    let Some(Asked::SignIn(state)) = asked else {
        return Err(Fail::NO);
    };
    let (user, id) = app
        .passkeys
        .identify_discoverable_authentication(&answer)
        .map_err(|_| Fail::NO)?;
    app.store.with(|db| {
        // Has to be the passkey of exactly this person.
        let passkey = passkeys(db, user.as_bytes())?
            .into_iter()
            .find(|one| one.cred_id() == id)
            .ok_or(Fail::NO)?;
        let result = app
            .passkeys
            .finish_discoverable_authentication_v2(&answer, state, &passkey)
            .map_err(|_| Fail::NO)?;
        remember(db, passkey, &result)?;
        let user = store::user(db, user.as_bytes())?.ok_or(Fail::NO)?;
        begin(db, &user, How::Passkey(id.to_vec()), &headers, json!({}))
    })
}

/// The second step after Google or Apple, with a passkey.
pub async fn ask_second(
    State(app): State<Arc<App>>,
    headers: HeaderMap,
) -> Result<Json<RequestChallengeResponse>> {
    app.store.with(|db| {
        let (user, _, cookie) = half(&app, db, &headers)?;
        let (question, state) = app
            .passkeys
            .start_passkey_authentication(&passkeys(db, &user.id)?)
            .map_err(|_| Fail::NO)?;
        app.asked.put(cookie, Asked::Second(state));
        Ok(Json(question))
    })
}

pub async fn second(
    State(app): State<Arc<App>>,
    headers: HeaderMap,
    Json(proof): Json<Proof>,
) -> Result<Response> {
    app.store.with(|db| {
        let (user, _, cookie) = half(&app, db, &headers)?;
        let how = match proof {
            Proof::Passkey(answer) => {
                let Some(Asked::Second(state)) = app.asked.take(&cookie) else {
                    return Err(Fail::NO);
                };
                How::Passkey(check_passkey(&app, db, &user, &answer, &state)?)
            }
            // A page that only looks like ours could pass a code on. A passkey it can't.
            Proof::Code(_) if user.is_super() => return Err(Fail::NO),
            Proof::Code(code) => {
                app.guess(&user, check_code(db, &user, &code))?;
                How::Code
            }
            // Not in yet: whoever needs one has lost the rest, and sets up a new second step first.
            Proof::Recovery(code) => {
                app.guess(&user, check_recovery(db, &user, &code))?;
                app.halves
                    .look(&cookie, |half| half.is_recovered = true)
                    .ok_or(Fail::OUT)?;
                store::note(db, &user, "recoveryUsed", "")?;
                return Ok(Json(json!({})).into_response());
            }
        };
        app.halves.take(&cookie);
        begin(db, &user, how, &headers, json!({}))
    })
}

/// The second step that somebody took.
enum How {
    /// Its id.
    Passkey(Vec<u8>),
    Code,
}

/// Both steps are done. A new cookie each time, and the one before ends.
fn begin(
    db: &Transaction,
    user: &User,
    how: How,
    headers: &HeaderMap,
    answer: Value,
) -> Result<Response> {
    if let Some(before) = Cookie::Session.read(headers) {
        store::end_session(db, &before)?;
    }
    team::end_old(db)?;
    let (cookie, browser) = (text(&random::<32>()), browser(headers));
    db.execute(
        "INSERT INTO sessions (hash, user, made, used, browser) VALUES (?1, ?2, ?3, ?3, ?4)",
        params![hash(&cookie), user.id, now(), browser],
    )?;
    let how = match how {
        How::Passkey(id) => {
            db.execute(
                "INSERT INTO session_passkeys (session, passkey) VALUES (?1, ?2)",
                params![hash(&cookie), id],
            )?;
            let find = "SELECT name FROM passkeys WHERE id = ?1";
            let name: String = db.query_row(find, [id], |row| row.get(0))?;
            format!("“{name}”")
        }
        How::Code => "code".into(),
    };
    store::note(db, user, "signedIn", &format!("{how}, {browser}"))?;
    let cookies = [
        Cookie::Session.set(&cookie, store::LONGEST as u64 / 1000),
        Cookie::Half.off(),
        Cookie::Asked.off(),
    ];
    Ok((
        AppendHeaders(cookies.map(|line| (SET_COOKIE, line))),
        Json(answer),
    )
        .into_response())
}

/// Only from words of ours: what a browser says about itself is free text.
pub fn browser(headers: &HeaderMap) -> String {
    let says = headers
        .get(USER_AGENT)
        .and_then(|text| text.to_str().ok())
        .unwrap_or_default();
    let first = |words: &[(&str, &'static str)]| {
        words
            .iter()
            .find(|(part, _)| says.contains(part))
            .map(|(_, name)| *name)
    };
    let name = first(&[
        ("Edg", "Edge"),
        ("Firefox", "Firefox"),
        ("Chrome", "Chrome"),
        ("CriOS", "Chrome"),
        ("Safari", "Safari"),
    ]);
    let on = first(&[
        ("iPhone", "iPhone"),
        ("iPad", "iPad"),
        ("Android", "Android"),
        ("Mac OS X", "Mac"),
        ("Windows", "Windows"),
        ("Linux", "Linux"),
    ]);
    format!(
        "{} on {}",
        name.unwrap_or("A browser"),
        on.unwrap_or("a device")
    )
}

// MARK: Setting up

/// While signing in, without a second step yet or after a recovery code. Gives what a new passkey or authenticator needs.
pub async fn set_up(
    State(app): State<Arc<App>>,
    headers: HeaderMap,
    Json(what): Json<What>,
) -> Result<Json<Value>> {
    app.store.with(|db| {
        let (user, is_recovered, cookie) = half(&app, db, &headers)?;
        may_set_up(db, &user, is_recovered)?;
        match what {
            What::AddPasskey => new_passkey(&app, db, &user, cookie),
            What::AddCode => {
                code_is_enough(db, &user)?;
                new_code(&app, &user, cookie)
            }
            _ => Err(Fail::NO),
        }
        .map(Json)
    })
}

/// Whoever still has a passkey, also a lost one, would be asked for it at every change. So they make a new one, and can then remove the lost one.
fn code_is_enough(db: &Transaction, user: &User) -> Result<()> {
    if user.is_super() || store::count(db, "passkeys", &user.id)? > 0 {
        Err(Fail::PASSKEY_FIRST)
    } else {
        Ok(())
    }
}

fn may_set_up(db: &Transaction, user: &User, is_recovered: bool) -> Result<()> {
    let has_none = store::count(db, "passkeys", &user.id)?
        + store::count(db, "authenticators", &user.id)?
        == 0;
    if is_recovered || has_none {
        Ok(())
    } else {
        Err(Fail::NO)
    }
}

fn new_passkey(app: &App, db: &Transaction, user: &User, cookie: Hash) -> Result<Value> {
    let known = passkeys(db, &user.id)?;
    if known.len() as i64 >= MOST_PASSKEYS {
        return Err(Fail::FULL);
    }
    let known = known.iter().map(|one| one.cred_id().clone()).collect();
    let id = Uuid::from_bytes(user.id);
    let (mut question, state) = app
        .passkeys
        .start_passkey_registration(id, &user.email, &user.email, Some(known))
        .map_err(|_| Fail::BROKEN)?;
    // So that the browser finds it before anybody has said who they are. Only a wish: it changes nothing in what we check.
    if let Some(wishes) = &mut question.public_key.authenticator_selection {
        wishes.resident_key = Some(webauthn_rs_proto::ResidentKeyRequirement::Required);
        wishes.require_resident_key = true;
    }
    app.asked.put(cookie, Asked::NewPasskey(state));
    serde_json::to_value(question).map_err(|_| Fail::BROKEN)
}

fn new_code(app: &App, user: &User, cookie: Hash) -> Result<Value> {
    let secret = random::<20>();
    let code = authenticator(&secret, &user.email)?;
    let answer = json!({ "secret": Secret::from(secret).to_base32(), "picture": code.to_qr_base64().map_err(|_| Fail::BROKEN)? });
    app.new_codes.put(cookie, secret);
    Ok(answer)
}

/// The browser made the passkey.
pub async fn add_passkey(
    State(app): State<Arc<App>>,
    headers: HeaderMap,
    Json(new): Json<New>,
) -> Result<Response> {
    app.store.with(|db| {
        let who = who(&app, db, &headers)?;
        let Some(Asked::NewPasskey(state)) = app.asked.take(&who.cookie) else { return Err(Fail::NO) };
        let passkey = app.passkeys.finish_passkey_registration(&new.passkey, &state).map_err(|_| Fail::NO)?;
        let name = label(&new.name).unwrap_or_else(|| browser(&headers));
        let body = serde_json::to_string(&passkey).map_err(|_| Fail::BROKEN)?;
        let add = "INSERT OR IGNORE INTO passkeys (id, user, name, body, made) VALUES (?1, ?2, ?3, ?4, ?5)";
        if db.execute(add, params![passkey.cred_id(), who.user.id, name, body, now()])? == 0 {
            return Err(Fail::NO);
        }
        store::note(db, &who.user, "passkeyAdded", &name)?;
        let id = passkey.cred_id().to_vec();
        settled(&app, db, who, How::Passkey(id), &headers)
    })
}

/// What a person may call a passkey. None when nothing is left of it.
pub fn label(typed: &str) -> Option<String> {
    // The second group shows nothing, or turns around what stands next to it.
    let is_seen = |sign: &char| {
        !sign.is_control()
            && !matches!(sign, '\u{200b}'..='\u{200f}' | '\u{2028}'..='\u{202e}' | '\u{2060}'..='\u{2069}' | '\u{feff}')
    };
    let name: String = typed.trim().chars().filter(is_seen).take(40).collect();
    let name = name.trim();
    (!name.is_empty()).then(|| name.into())
}

/// Only the label: what a passkey may do stands nowhere near it. So it needs no fresh proof, and the log keeps both names.
pub async fn rename(
    State(app): State<Arc<App>>,
    headers: HeaderMap,
    Json(Rename { id, name }): Json<Rename>,
) -> Result<Json<Value>> {
    let name = label(&name).ok_or(Fail::NO_NAME)?;
    app.store.with(|db| {
        let (user, _) = session(db, &headers)?;
        let id = BASE64_URL_SAFE_NO_PAD.decode(id);
        let id = id.map_err(|_| Fail::NOT_HERE)?;
        let find = "SELECT name FROM passkeys WHERE user = ?1 AND id = ?2";
        let before: Option<String> = db
            .query_row(find, params![user.id, id], |row| row.get(0))
            .optional()?;
        let (before, what) = match before {
            Some(before) => {
                let change = "UPDATE passkeys SET name = ?3 WHERE user = ?1 AND id = ?2";
                db.execute(change, params![user.id, id, name])?;
                (before, "passkeyRenamed")
            }
            None => {
                let before = releasers::rename(db, &user, &id, &name)?;
                (before.ok_or(Fail::NOT_HERE)?, "releaseKeyRenamed")
            }
        };
        if before != name {
            store::note(db, &user, what, &format!("“{before}” is now “{name}”"))?;
        }
        Ok(Json(json!({ "name": name })))
    })
}

/// The person typed the first code of their new authenticator. It replaces the one before.
pub async fn add_code(
    State(app): State<Arc<App>>,
    headers: HeaderMap,
    Json(typed): Json<Typed>,
) -> Result<Response> {
    app.store.with(|db| {
        let who = who(&app, db, &headers)?;
        if !who.is_in {
            code_is_enough(db, &who.user)?;
        }
        let secret = app
            .new_codes
            .look(&who.cookie, |secret| *secret)
            .ok_or(Fail::NO)?;
        let step = app.guess(&who.user, code_step(&secret, &typed.code))?;
        app.new_codes.take(&who.cookie);
        db.execute(
            "INSERT OR REPLACE INTO authenticators (user, secret, step) VALUES (?1, ?2, ?3)",
            params![who.user.id, secret, step],
        )?;
        store::note(db, &who.user, "codeAdded", "")?;
        settled(&app, db, who, How::Code, &headers)
    })
}

struct Who {
    user: User,
    cookie: Hash,
    is_in: bool,
}

/// Whoever may finish a new second step: somebody signed in who has proved it, or somebody who has to set it up.
fn who(app: &App, db: &Transaction, headers: &HeaderMap) -> Result<Who> {
    if let Ok((user, cookie)) = session(db, headers) {
        return Ok(Who {
            user,
            cookie,
            is_in: true,
        });
    }
    let (user, is_recovered, cookie) = half(app, db, headers)?;
    // Once more, because another browser may have been faster.
    may_set_up(db, &user, is_recovered)?;
    Ok(Who {
        user,
        cookie,
        is_in: false,
    })
}

/// A new second step is there. Whoever was still signing in is in now, with new recovery codes, and nobody else is: what was lost may still be signed in.
fn settled(
    app: &App,
    db: &Transaction,
    who: Who,
    how: How,
    headers: &HeaderMap,
) -> Result<Response> {
    if who.is_in {
        return Ok(Json(json!({})).into_response());
    }
    app.halves.take(&who.cookie);
    team::settled(db, &who.user)?;
    db.execute("DELETE FROM sessions WHERE user = ?1", [who.user.id])?;
    let codes = new_recovery(db, &who.user)?;
    begin(db, &who.user, how, headers, json!({ "recovery": codes }))
}

// MARK: With a fresh proof

pub fn session(db: &Transaction, headers: &HeaderMap) -> Result<(User, Hash)> {
    let cookie = Cookie::Session.read(headers).ok_or(Fail::OUT)?;
    Ok((store::session(db, &cookie)?.ok_or(Fail::OUT)?, cookie))
}

/// Whoever has a passkey gets a question for it, good for exactly $what.
pub async fn ask(
    State(app): State<Arc<App>>,
    headers: HeaderMap,
    Json(what): Json<What>,
) -> Result<Json<Value>> {
    app.store.with(|db| {
        let (user, cookie) = session(db, &headers)?;
        let is_about_others = what.may(&user)?;
        let known = passkeys(db, &user.id)?;
        if known.is_empty() && is_about_others {
            return Err(Fail::PASSKEY_FIRST);
        }
        if known.is_empty() {
            return Ok(Json(json!({ "code": true })));
        }
        let (question, state) = app
            .passkeys
            .start_passkey_authentication(&known)
            .map_err(|_| Fail::BROKEN)?;
        app.asked.put(cookie, Asked::Proof(what, state));
        serde_json::to_value(question)
            .map(Json)
            .map_err(|_| Fail::BROKEN)
    })
}

pub async fn act(
    State(app): State<Arc<App>>,
    headers: HeaderMap,
    Json(Do { what, proof }): Json<Do>,
) -> Result<Response> {
    let counted = match what {
        What::RemoveReleaseKey { .. } => releasers::counted_for(&app, &headers).await?,
        _ => None,
    };
    app.store.with(|db| {
        let (user, cookie) = session(db, &headers)?;
        if what.may(&user)? && !matches!(proof, Proof::Passkey(_)) {
            return Err(Fail::PASSKEY_FIRST);
        }
        prove(&app, db, &user, &cookie, &what, proof)?;
        let answer = match what {
            What::AddPasskey => new_passkey(&app, db, &user, cookie)?,
            What::AddCode => new_code(&app, &user, cookie)?,
            What::NewRecovery => json!({ "recovery": new_recovery(db, &user)? }),
            What::RemovePasskey { id } => {
                let id = BASE64_URL_SAFE_NO_PAD
                    .decode(id)
                    .map_err(|_| Fail::NOT_HERE)?;
                let left = store::count(db, "passkeys", &user.id)? - 1;
                if left == 0
                    && (user.is_super() || store::count(db, "authenticators", &user.id)? == 0)
                {
                    return Err(Fail::LAST);
                }
                let remove = "DELETE FROM passkeys WHERE id = ?1 AND user = ?2 RETURNING name";
                let name: Option<String> = db
                    .query_row(remove, params![id, user.id], |row| row.get(0))
                    .optional()?;
                store::note(db, &user, "passkeyRemoved", &name.ok_or(Fail::NOT_HERE)?)?;
                end_others(db, &user, &cookie)?;
                json!({})
            }
            What::RemoveCode => {
                if store::count(db, "passkeys", &user.id)? == 0 {
                    return Err(Fail::LAST);
                }
                db.execute("DELETE FROM authenticators WHERE user = ?1", [user.id])?;
                store::note(db, &user, "codeRemoved", "")?;
                end_others(db, &user, &cookie)?;
                json!({})
            }
            What::AddWay { provider } => {
                if has_way(db, &user, &provider)? {
                    return Err(Fail::NO);
                }
                return leave_for(&app, &provider, Some(cookie), None);
            }
            What::RemoveWay { provider } => {
                if store::count(db, "ways", &user.id)? <= 1 {
                    return Err(Fail::LAST);
                }
                if db.execute(
                    "DELETE FROM ways WHERE user = ?1 AND provider = ?2",
                    params![user.id, provider],
                )? == 0
                {
                    return Err(Fail::NOT_HERE);
                }
                store::note(db, &user, "wayRemoved", &provider)?;
                end_others(db, &user, &cookie)?;
                json!({})
            }
            What::Invite { email, role } => team::invite(db, &user, &email, role)?,
            What::TakeBack { email } => {
                team::take_back(db, &user, &email)?;
                json!({})
            }
            What::SetRole { id, role } => {
                team::set_role(db, &user, &id, role)?;
                json!({})
            }
            What::RemoveMember { id } => {
                team::remove(db, &user, &id, &app.config.first)?;
                json!({})
            }
            What::AddTester { email, on } => {
                testers::set(db, &user, &email, &on, true)?;
                json!({})
            }
            What::SetTester { email, on } => {
                testers::set(db, &user, &email, &on, false)?;
                json!({})
            }
            What::TesterDone { email, on } => {
                testers::done(db, &user, &email, on)?;
                json!({})
            }
            What::AddReleaseKey => releasers::new_key(&app, db, &user, cookie)?,
            What::RemoveReleaseKey { id } => {
                releasers::remove_key(db, &user, &id, counted)?;
                json!({})
            }
        };
        Ok(Json(answer).into_response())
    })
}

/// Whoever has a passkey proves with it. A code can't: else the weaker way could make itself the stronger one.
/// Only for another passkey a recovery code does too, because the first one may be lost.
fn prove(
    app: &App,
    db: &Transaction,
    user: &User,
    cookie: &Hash,
    what: &What,
    proof: Proof,
) -> Result<()> {
    let has_passkey = store::count(db, "passkeys", &user.id)? > 0;
    match proof {
        Proof::Passkey(answer) => match app.asked.take(cookie) {
            Some(Asked::Proof(asked, state)) if asked == *what => {
                check_passkey(app, db, user, &answer, &state).map(drop)
            }
            _ => Err(Fail::NO),
        },
        Proof::Recovery(code) if !has_passkey || *what == What::AddPasskey => {
            app.guess(user, check_recovery(db, user, &code))?;
            store::note(db, user, "recoveryUsed", "")
        }
        Proof::Code(code) if !has_passkey => app.guess(user, check_code(db, user, &code)),
        _ => Err(Fail::NO),
    }
}

pub async fn out_everywhere(State(app): State<Arc<App>>, headers: HeaderMap) -> Result<Response> {
    app.store.with(|db| {
        let (user, _) = session(db, &headers)?;
        db.execute("DELETE FROM sessions WHERE user = ?1", [user.id])?;
        store::note(db, &user, "signedOutEverywhere", "")
    })?;
    Ok((
        AppendHeaders([(SET_COOKIE, Cookie::Session.off())]),
        Json(json!({})),
    )
        .into_response())
}

/// After something was taken away, whoever used it is out.
fn end_others(db: &Transaction, user: &User, this: &Hash) -> Result<()> {
    db.execute(
        "DELETE FROM sessions WHERE user = ?1 AND hash <> ?2",
        params![user.id, this],
    )?;
    Ok(())
}

// MARK: Checks

fn passkeys(db: &Transaction, user: &Id) -> Result<Vec<Passkey>> {
    let mut find = db.prepare("SELECT body FROM passkeys WHERE user = ?1 ORDER BY made")?;
    let all: Vec<String> = find
        .query_map([user], |row| row.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    all.iter()
        .map(|body| serde_json::from_str(body).map_err(|_| Fail::BROKEN))
        .collect()
}

/// Gives back which one it was.
fn check_passkey(
    app: &App,
    db: &Transaction,
    user: &User,
    answer: &PublicKeyCredential,
    state: &PasskeyAuthentication,
) -> Result<Vec<u8>> {
    let result = app
        .passkeys
        .finish_passkey_authentication(answer, state)
        .map_err(|_| Fail::NO)?;
    // Looked up again: it may have been removed since the question.
    let passkey = passkeys(db, &user.id)?
        .into_iter()
        .find(|one| one.cred_id() == result.cred_id())
        .ok_or(Fail::NO)?;
    remember(db, passkey, &result)?;
    Ok(result.cred_id().to_vec())
}

fn remember(db: &Transaction, mut passkey: Passkey, result: &AuthenticationResult) -> Result<()> {
    if passkey.update_credential(result) == Some(true) {
        let body = serde_json::to_string(&passkey).map_err(|_| Fail::BROKEN)?;
        db.execute(
            "UPDATE passkeys SET body = ?2 WHERE id = ?1",
            params![passkey.cred_id(), body],
        )?;
    }
    Ok(())
}

fn authenticator(secret: &[u8; 20], email: &str) -> Result<Totp> {
    let made = Builder::new()
        .with_secret(*secret)
        .with_issuer(Some("Tiptop Dashboard"))
        .with_account_name(email)
        .build();
    made.map_err(|_| Fail::BROKEN)
}

/// The time step whose code this is.
fn code_step(secret: &[u8; 20], code: &str) -> Result<i64> {
    let code: String = code.chars().filter(|sign| !sign.is_whitespace()).collect();
    let step = authenticator(secret, "")?.check(&code, now() as u64 / 1000);
    step.map(|step| step as i64).ok_or(Fail::NO)
}

fn check_code(db: &Transaction, user: &User, code: &str) -> Result<()> {
    let find = "SELECT secret, step FROM authenticators WHERE user = ?1";
    let found: Option<([u8; 20], i64)> = db
        .query_row(find, [user.id], |row| Ok((row.get(0)?, row.get(1)?)))
        .optional()?;
    let (secret, last) = found.ok_or(Fail::NO)?;
    let step = code_step(&secret, code)?;
    if step <= last {
        return Err(Fail::NO);
    }
    db.execute(
        "UPDATE authenticators SET step = ?2 WHERE user = ?1",
        params![user.id, step],
    )?;
    Ok(())
}

/// 80 random bits each, so their plain hash gives nothing away. The ones before stop working.
fn new_recovery(db: &Transaction, user: &User) -> Result<Vec<String>> {
    db.execute("DELETE FROM recovery WHERE user = ?1", [user.id])?;
    let mut codes = vec![];
    for _ in 0..RECOVERY_CODES {
        let code = Secret::from(random::<10>()).to_base32();
        db.execute(
            "INSERT INTO recovery (user, hash) VALUES (?1, ?2)",
            params![user.id, hash(&code)],
        )?;
        codes.push([&code[..4], &code[4..8], &code[8..12], &code[12..]].join("-"));
    }
    store::note(db, user, "recoveryMade", "")?;
    Ok(codes)
}

fn check_recovery(db: &Transaction, user: &User, code: &str) -> Result<()> {
    let code: String = code
        .chars()
        .filter(char::is_ascii_alphanumeric)
        .collect::<String>()
        .to_ascii_uppercase();
    let used = db.execute(
        "DELETE FROM recovery WHERE user = ?1 AND hash = ?2",
        params![user.id, hash(&code)],
    )?;
    if used == 1 { Ok(()) } else { Err(Fail::NO) }
}

impl App {
    /// Five wrong codes, then one more every three minutes. The data is locked meanwhile, so many at once don't get more.
    fn guess<T>(&self, user: &User, check: Result<T>) -> Result<T> {
        let rule = Rule::Guess(user.id);
        // Also a right one doesn't count any more: else the answer would tell that it was right.
        self.limits.check(rule)?;
        if check.is_err() {
            self.limits.count(rule)?;
        }
        check
    }
}
