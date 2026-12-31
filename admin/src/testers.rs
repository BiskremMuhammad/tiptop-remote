//! Who gets new versions first. Only super admins and admins see or change it, each change with a fresh passkey.
//! It writes to nobody and to no store: for the Mac our website's list has to follow, and at the stores a person does it.
use crate::{
    App,
    config::{Config, mailbox},
    fail::{Fail, Result},
    login::is_address,
    secret::{Cookie, random},
    store::{self, User, now},
};
use axum::{Json, extract::State, http::HeaderMap};
use rusqlite::{Transaction, params};
use serde::Deserialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{collections::HashSet, sync::Arc, time::Instant};
use tokio::sync::Mutex;

/// The Mac app takes a list of 100000 bytes at most.
const MOST: i64 = 1000;

#[derive(Clone, Copy, Debug, Deserialize, Eq, Hash, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum Platform {
    Mac,
    Iphone,
    Android,
}

impl Platform {
    const ALL: [Platform; 3] = [Platform::Mac, Platform::Iphone, Platform::Android];

    fn name(self) -> &'static str {
        match self {
            Platform::Mac => "mac",
            Platform::Iphone => "iphone",
            Platform::Android => "android",
        }
    }
}

// MARK: Changing. Whoever calls these has checked the fresh passkey and the role.

/// Adds somebody, or changes on what they test. Without any platform they are removed.
pub fn set(
    db: &Transaction,
    config: &Config,
    by: &User,
    email: &str,
    on: &[Platform],
    is_new: bool,
) -> Result<()> {
    let email = email.trim().to_ascii_lowercase();
    let tester = mailbox(&email);
    if !is_address(&email) {
        return Err(Fail::NO_ADDRESS);
    }
    if !config.takes_testers && !on.is_empty() && !config.first.contains(&tester) {
        return Err(Fail::NOT_YET);
    }
    let count = |sql: &str| Ok::<i64, Fail>(db.query_row(sql, [&tester], |row| row.get(0))?);
    let is_there = count("SELECT count(*) FROM testers WHERE mailbox = ?1")? > 0;
    if is_new {
        if count("SELECT count(*) FROM tests WHERE tester = ?1 AND state <> 'leaving'")? > 0 {
            return Err(Fail::ALREADY_TESTS);
        }
        if on.is_empty() {
            return Err(Fail::NO_PLATFORM);
        }
        let all: i64 = db.query_row("SELECT count(*) FROM testers", [], |row| row.get(0))?;
        if !is_there && all >= MOST {
            return Err(Fail::TOO_MANY_TESTERS);
        }
        db.execute(
            "INSERT OR IGNORE INTO testers (mailbox, email, made) VALUES (?1, ?2, ?3)",
            params![tester, email, now()],
        )?;
    } else if !is_there {
        return Err(Fail::NOT_HERE);
    }
    for platform in Platform::ALL {
        let name = platform.name();
        if on.contains(&platform) {
            let number = (platform == Platform::Mac).then(|| hex(&random::<16>()));
            // Whoever was about to leave a store is still there. The Mac's list may not have them any more.
            db.execute(
                "INSERT INTO tests (tester, platform, state, number) VALUES (?1, ?2, 'wanted', ?3)
                    ON CONFLICT (tester, platform) DO UPDATE SET state = iif(platform = 'mac', 'wanted', 'done') WHERE state = 'leaving'",
                params![tester, name, number],
            )?;
        } else {
            // Nobody has done anything at the store yet, so there is nothing to undo.
            db.execute(
                "DELETE FROM tests WHERE tester = ?1 AND platform = ?2 AND platform <> 'mac' AND state = 'wanted'",
                params![tester, name],
            )?;
            db.execute(
                "UPDATE tests SET state = 'leaving' WHERE tester = ?1 AND platform = ?2",
                params![tester, name],
            )?;
        }
    }
    forget_gone(db)?;
    // Without the address: the log stays for 90 days, and a tester's address goes when they do.
    let what = match (is_new, on.is_empty()) {
        (true, _) => "testerAdded",
        (_, true) => "testerRemoved",
        _ => "testerChanged",
    };
    store::note(db, by, what, "")
}

/// Somebody did at the store what the page asked for.
pub fn done(db: &Transaction, by: &User, email: &str, platform: Platform) -> Result<()> {
    // Of the Mac our website's list tells, never a person.
    if platform == Platform::Mac {
        return Err(Fail::NOT_HERE);
    }
    let which = params![mailbox(email), platform.name()];
    let gone = db.execute(
        "DELETE FROM tests WHERE tester = ?1 AND platform = ?2 AND state = 'leaving'",
        which,
    )?;
    let added = db.execute(
        "UPDATE tests SET state = 'done' WHERE tester = ?1 AND platform = ?2 AND state = 'wanted'",
        which,
    )?;
    if gone + added == 0 {
        return Err(Fail::NOT_HERE);
    }
    forget_gone(db)?;
    store::note(db, by, "testerAtStore", platform.name())
}

/// Nothing is left to do for them, so their address goes.
fn forget_gone(db: &Transaction) -> Result<()> {
    db.execute(
        "DELETE FROM testers WHERE mailbox NOT IN (SELECT tester FROM tests)",
        [],
    )?;
    Ok(())
}

// MARK: The Mac's list

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

/// As the app does it: of the 32 letters as text.
fn hashed(number: &str) -> String {
    hex(&Sha256::digest(number.as_bytes()))
}

/// What our website's list says right now. None when there is no right answer.
type Online = Option<Arc<HashSet<String>>>;

#[derive(Default)]
pub struct Website(Mutex<Option<(Instant, Online)>>);

fn read(text: &str) -> Option<HashSet<String>> {
    #[derive(Deserialize)]
    struct List {
        testers: Vec<String>,
    }
    let list: List = serde_json::from_str(text).ok()?;
    let is_hash = |one: &String| {
        one.len() == 64
            && one
                .bytes()
                .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
    };
    (list.testers.iter().all(is_hash)).then(|| list.testers.into_iter().collect())
}

async fn online(app: &App) -> Online {
    // Held while asking, so many at once ask once.
    let mut last = app.website.0.lock().await;
    if let Some((asked, online)) = &*last
        && asked.elapsed() < app.config.list_lives
    {
        return online.clone();
    }
    let answer = app.board.testers_online().await;
    let online = answer.ok().and_then(|text| read(&text)).map(Arc::new);
    *last = Some((Instant::now(), online.clone()));
    online
}

/// Whoever left and isn't in the website's list any more is gone. Without an answer nobody is.
fn settle(db: &Transaction, online: &Online) -> Result<()> {
    let Some(online) = online else { return Ok(()) };
    let find = "SELECT number FROM tests WHERE platform = 'mac' AND state = 'leaving'";
    let leaving: Vec<String> = db
        .prepare(find)?
        .query_map([], |row| row.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    for number in leaving {
        if !online.contains(&hashed(&number)) {
            db.execute("DELETE FROM tests WHERE number = ?1", [number])?;
        }
    }
    forget_gone(db)
}

/// The list as it should be, in the form that the website has it. The owner's Mac takes it from here and publishes it, so it says nothing that isn't public then.
/// It has no address, and no number: with a hash nobody gets in.
pub async fn list(State(app): State<Arc<App>>) -> Result<Json<Value>> {
    let online = online(&app).await;
    app.store.with(|db| {
        settle(db, &online)?;
        let find = "SELECT number FROM tests WHERE platform = 'mac' AND state <> 'leaving'";
        let mut all: Vec<String> = db
            .prepare(find)?
            .query_map([], |row| Ok(hashed(&row.get::<_, String>(0)?)))?
            .collect::<rusqlite::Result<_>>()?;
        all.sort();
        Ok(Json(json!({ "testers": all })))
    })
}

// MARK: Showing

pub fn may_see(user: &User) -> bool {
    user.is_super() || user.role == "admin"
}

/// For how many people somebody has to do something at a store by hand, and at which.
pub fn to_do(db: &Transaction) -> Result<Value> {
    let waits = "FROM tests WHERE platform <> 'mac' AND state <> 'done'";
    let people: i64 = db.query_row(
        &format!("SELECT count(DISTINCT tester) {waits}"),
        [],
        |row| row.get(0),
    )?;
    let at: Vec<String> = db
        .prepare(&format!(
            "SELECT DISTINCT platform {waits} ORDER BY platform DESC"
        ))?
        .query_map([], |row| row.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    Ok(json!({ "people": people, "at": at }))
}

pub async fn testers(State(app): State<Arc<App>>, headers: HeaderMap) -> Result<Json<Value>> {
    let may_see = |db: &Transaction| {
        let cookie = Cookie::Session.read(&headers).ok_or(Fail::OUT)?;
        let me = store::session(db, &cookie)?.ok_or(Fail::OUT)?;
        if self::may_see(&me) {
            Ok(())
        } else {
            Err(Fail::NOT_YOURS)
        }
    };
    app.store.with(may_see)?;
    let online = online(&app).await;
    app.store.with(|db| {
        // Once more: the website may have taken its time.
        may_see(db)?;
        settle(db, &online)?;
        let mut testers: Vec<Value> = vec![];
        let mut find = db.prepare(
            "SELECT mailbox, email, made, platform, state, number FROM testers JOIN tests ON tester = mailbox ORDER BY made, mailbox",
        )?;
        let mut rows = find.query([])?;
        let mut last = String::new();
        while let Some(row) = rows.next()? {
            let mailbox: String = row.get(0)?;
            if mailbox != last {
                testers.push(json!({ "email": row.get::<_, String>(1)?, "made": row.get::<_, i64>(2)?, "on": {} }));
                last = mailbox;
            }
            let (platform, state): (String, String) = (row.get(3)?, row.get(4)?);
            let mut on = json!({ "state": state });
            // Earlier the app would forget the link again.
            if let Some(number) = row.get::<_, Option<String>>(5)?
                && state == "wanted"
                && online.as_ref().is_some_and(|all| all.contains(&hashed(&number)))
            {
                on = json!({ "state": "done", "number": number });
            }
            if let Some(tester) = testers.last_mut() {
                tester["on"][platform] = on;
            }
        }
        Ok(Json(json!({ "testers": testers, "isListOnline": online.is_some(), "isOpen": app.config.takes_testers })))
    })
}
