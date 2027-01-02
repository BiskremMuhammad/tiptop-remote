//! The first step: Google or Apple, asked in the browser. It alone opens nothing.
use crate::{
    App,
    config::mailbox,
    fail::{Fail, Result},
    limits::{Rule, caller},
    releasers,
    secret::{Cookie, Hash, random, text},
    store::{self, Id, User},
    team, testers,
};
use axum::{
    Form, Json,
    extract::{State, rejection::FormRejection},
    http::{
        HeaderMap, StatusCode,
        header::{CONTENT_TYPE, SET_COOKIE},
    },
    response::{AppendHeaders, IntoResponse, Response},
};
use serde::Deserialize;
use serde_json::{Value, json};
use std::sync::Arc;
use url::Url;

/// Somebody is at Google or Apple. It belongs to one browser and one provider, and counts once.
pub struct Start {
    provider: &'static str,
    nonce: String,
    /// Somebody who is signed in adds this way to themselves, from this session.
    adds: Option<Hash>,
    /// Somebody came with the link from an invitation.
    link: Option<Hash>,
}

/// Google or Apple said who it is. Good for nothing but the second step.
pub struct Half {
    pub user: Id,
    /// Came with a recovery code: has to set up a new second step before anything else.
    pub is_recovered: bool,
}

#[derive(Deserialize)]
pub struct Which {
    provider: String,
    #[serde(default)]
    invitation: Option<String>,
}

pub async fn start(
    State(app): State<Arc<App>>,
    headers: HeaderMap,
    Json(which): Json<Which>,
) -> Result<Response> {
    app.limits.count(Rule::SignIn(caller(&headers)))?;
    let link = which.invitation.as_deref().map(crate::secret::hash);
    leave_for(&app, &which.provider, None, link)
}

pub fn leave_for(
    app: &App,
    provider: &str,
    adds: Option<Hash>,
    link: Option<Hash>,
) -> Result<Response> {
    let there = &app.checker(provider).ok_or(Fail::NOT_HERE)?.provider;
    let (cookie, nonce) = (text(&random::<32>()), text(&random::<32>()));
    let back = format!("{}/in/{}", app.config.origin(), there.name);
    let own = [
        ("client_id", &*there.client),
        ("redirect_uri", &back),
        ("response_mode", "form_post"),
        ("nonce", &nonce),
    ];
    let to = Url::parse_with_params(&there.page, own.iter().chain(there.asks))
        .map_err(|_| Fail::BROKEN)?;
    app.starts.put(
        crate::secret::hash(&cookie),
        Start {
            provider: there.name,
            nonce,
            adds,
            link,
        },
    );
    let cookie = Cookie::Start.set(&cookie, app.config.step_lives.as_secs());
    Ok((
        AppendHeaders([(SET_COOKIE, cookie)]),
        Json(json!({ "to": to.as_str() })),
    )
        .into_response())
}

#[derive(Deserialize)]
pub struct Answer {
    /// Missing when the person said no.
    id_token: Option<String>,
}

pub async fn google(
    state: State<Arc<App>>,
    headers: HeaderMap,
    form: Result<Form<Answer>, FormRejection>,
) -> Response {
    come_back(&state, "google", &headers, form).await
}
pub async fn apple(
    state: State<Arc<App>>,
    headers: HeaderMap,
    form: Result<Form<Answer>, FormRejection>,
) -> Response {
    come_back(&state, "apple", &headers, form).await
}

async fn come_back(
    app: &App,
    provider: &str,
    headers: &HeaderMap,
    form: Result<Form<Answer>, FormRejection>,
) -> Response {
    let mut cookies = vec![(SET_COOKIE, Cookie::Start.off())];
    // A stranger, a wrong token and one that is too late all get the same words.
    let to = match arrive(app, provider, headers, form).await {
        Ok(None) => "/",
        Ok(Some(half)) => {
            cookies.push((
                SET_COOKIE,
                Cookie::Half.set(&half, app.config.step_lives.as_secs()),
            ));
            "/"
        }
        Err(Fail::PROVIDER) => "/?later",
        Err(Fail::BUSY) => "/?busy",
        Err(_) => "/?no",
    };
    // The browser is still on its way from another site, and wouldn't send our strict cookies after a redirect. From a page of ours it does.
    let page = format!(
        r#"<!doctype html><html lang="en"><meta charset="utf-8"><meta http-equiv="refresh" content="0;url={to}"><title>Tiptop</title><p><a href="{to}">Go on</a>"#
    );
    (
        StatusCode::OK,
        AppendHeaders(cookies),
        [(CONTENT_TYPE, "text/html; charset=utf-8")],
        page,
    )
        .into_response()
}

async fn arrive(
    app: &App,
    provider: &str,
    headers: &HeaderMap,
    form: Result<Form<Answer>, FormRejection>,
) -> Result<Option<String>> {
    app.limits.count(Rule::SignIn(caller(headers)))?;
    // Spent now, whatever comes next.
    let start = Cookie::Start
        .read(headers)
        .and_then(|cookie| app.starts.take(&cookie))
        .ok_or(Fail::NO)?;
    if start.provider != provider {
        return Err(Fail::NO);
    }
    let token = form
        .ok()
        .and_then(|Form(answer)| answer.id_token)
        .ok_or(Fail::NO)?;
    let checker = app.checker(provider).ok_or(Fail::NO)?;
    let person = checker.person(&token, &start.nonce).await?;
    app.store.with(|db| {
        team::end_old(db)?;
        let known = store::by_way(db, provider, &person.subject)?;
        if let Some(session) = start.adds {
            let user = store::session(db, &session)?.ok_or(Fail::NO)?;
            // Already somebody's, or they have one of this provider.
            if known.is_some() || has_way(db, &user, provider)? {
                return Err(Fail::NO);
            }
            store::add_way(db, &user, provider, &person.subject)?;
            store::note(db, &user, "wayAdded", provider)?;
            return Ok(None);
        }
        // Only Google can vouch for a Gmail address, and the first ones are at Gmail.
        let first = person
            .email
            .as_deref()
            .filter(|email| provider == "google" && app.config.first.contains(&mailbox(email)));
        let mut user = known;
        if let (None, Some(email)) = (&user, first) {
            user = store::claim(db, provider, &person.subject, email, &mailbox(email))?;
        }
        let user = match (user, &person.email, start.link) {
            (Some(user), ..) => user,
            (None, Some(email), Some(link)) if person.is_vouched => {
                team::join(db, provider, &person.subject, email, &link)?
            }
            _ => return Err(Fail::NO),
        };
        let cookie = text(&random::<32>());
        app.halves.put(
            crate::secret::hash(&cookie),
            Half {
                user: user.id,
                is_recovered: false,
            },
        );
        Ok(Some(cookie))
    })
}

/// Good enough to write down. Whether it is somebody's, Google or Apple says when they come.
pub fn is_address(text: &str) -> bool {
    let is_plain = text.len() <= 254 && text.bytes().all(|byte| byte.is_ascii_graphic());
    is_plain
        && text.split_once('@').is_some_and(|(name, place)| {
            !name.is_empty()
                && !place.contains('@')
                && place.split('.').count() > 1
                && place.split('.').all(|part| !part.is_empty())
        })
}

pub fn has_way(db: &rusqlite::Transaction, user: &User, provider: &str) -> Result<bool> {
    let find = "SELECT count(*) FROM ways WHERE user = ?1 AND provider = ?2";
    let count: i64 = db.query_row(find, rusqlite::params![user.id, provider], |row| row.get(0))?;
    Ok(count > 0)
}

/// Whoever is in the middle of signing in, and their cookie.
pub fn half(
    app: &App,
    db: &rusqlite::Transaction,
    headers: &HeaderMap,
) -> Result<(User, bool, Hash)> {
    let cookie = Cookie::Half.read(headers).ok_or(Fail::OUT)?;
    let (id, is_recovered) = app
        .halves
        .look(&cookie, |half| (half.user, half.is_recovered))
        .ok_or(Fail::OUT)?;
    Ok((
        store::user(db, &id)?.ok_or(Fail::OUT)?,
        is_recovered,
        cookie,
    ))
}

pub async fn out(State(app): State<Arc<App>>, headers: HeaderMap) -> Result<Response> {
    if let Some(cookie) = Cookie::Half.read(&headers) {
        app.halves.take(&cookie);
    }
    if let Some(cookie) = Cookie::Session.read(&headers) {
        app.store.with(|db| {
            if let Some(user) = store::session(db, &cookie)? {
                store::note(db, &user, "signedOut", "")?;
            }
            store::end_session(db, &cookie)
        })?;
    }
    let off = AppendHeaders([
        (SET_COOKIE, Cookie::Half.off()),
        (SET_COOKIE, Cookie::Session.off()),
    ]);
    Ok((off, Json(json!({}))).into_response())
}

/// What the page needs to know about whoever looks at it.
pub async fn me(State(app): State<Arc<App>>, headers: HeaderMap) -> Result<Json<Value>> {
    app.store.with(|db| {
        if let Some(cookie) = Cookie::Session.read(&headers)
            && let Some(user) = store::session(db, &cookie)?
        {
            let mut me = inside(db, &user, &cookie)?;
            me["isReleaseSetUp"] = json!(app.release.is_set_up());
            return Ok(Json(me));
        }
        let Ok((user, is_recovered, _)) = half(&app, db, &headers) else {
            let ways: Vec<_> = app.checkers.iter().map(|one| one.provider.name).collect();
            return Ok(Json(json!({ "state": "out", "ways": ways })));
        };
        let has = |table| Ok::<_, Fail>(store::count(db, table, &user.id)? > 0);
        let (passkey, code) = (has("passkeys")?, has("authenticators")? && !user.is_super());
        // Which ones may be lost. Google or Apple alone doesn't show it.
        let names: Vec<String> = match is_recovered {
            true => db
                .prepare("SELECT name FROM passkeys WHERE user = ?1 ORDER BY made")?
                .query_map([user.id], |row| row.get(0))?
                .collect::<rusqlite::Result<_>>()?,
            false => vec![],
        };
        Ok(Json(json!({ "state": "half", "email": user.email, "role": user.role, "passkey": passkey, "code": code,
            "recovery": has("recovery")?, "passkeys": names, "mustSetUp": is_recovered || !(passkey || code) })))
    })
}

fn inside(db: &rusqlite::Transaction, user: &User, cookie: &Hash) -> Result<Value> {
    let list = |sql: &str,
                read: &dyn Fn(&rusqlite::Row) -> rusqlite::Result<Value>|
     -> Result<Vec<Value>> {
        Ok(db
            .prepare(sql)?
            .query_map([user.id], read)?
            .collect::<rusqlite::Result<_>>()?)
    };
    let ways = list(
        "SELECT provider FROM ways WHERE user = ?1 ORDER BY 1",
        &|row| Ok(json!(row.get::<_, String>(0)?)),
    )?;
    let passkeys = list(
        "SELECT id, name, made FROM passkeys WHERE user = ?1 ORDER BY made",
        &|row| {
            Ok(
                json!({ "id": text(&row.get::<_, Vec<u8>>(0)?), "name": row.get::<_, String>(1)?, "made": row.get::<_, i64>(2)? }),
            )
        },
    )?;
    let sessions = list(
        "SELECT hash, sessions.made, used, browser, name FROM sessions LEFT JOIN session_passkeys ON session = hash LEFT JOIN passkeys ON id = passkey
            WHERE sessions.user = ?1 ORDER BY used DESC",
        &|row| {
            Ok(
                json!({ "isThis": row.get::<_, Hash>(0)? == *cookie, "made": row.get::<_, i64>(1)?, "used": row.get::<_, i64>(2)?, "browser": row.get::<_, String>(3)?, "passkey": row.get::<_, Option<String>>(4)? }),
            )
        },
    )?;
    let log = list(
        "SELECT at, what, about FROM log WHERE user = ?1 ORDER BY id DESC LIMIT 20",
        &|row| {
            Ok(
                json!({ "at": row.get::<_, i64>(0)?, "what": row.get::<_, String>(1)?, "about": row.get::<_, String>(2)? }),
            )
        },
    )?;
    let release_keys = releasers::shown(db, user)?;
    let to_do = testers::may_see(user)
        .then(|| testers::to_do(db))
        .transpose()?;
    Ok(
        json!({ "state": "in", "email": user.email, "role": user.role, "ways": ways, "passkeys": passkeys, "testersToDo": to_do, "sessions": sessions, "log": log,
        "releaseKeys": release_keys,
        // Only for a page that was open before there could be more than one.
        "releaseKey": release_keys.first(),
        "code": store::count(db, "authenticators", &user.id)? > 0, "recoveryLeft": store::count(db, "recovery", &user.id)? }),
    )
}
