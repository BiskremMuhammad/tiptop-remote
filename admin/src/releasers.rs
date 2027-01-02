//! The passkeys that a super admin has only for releasing, up to three. They are apart from the ones for signing in, so neither can do the other's work.
//! This server never decides whose key counts for a release: whoever holds this machine could put in one of their own. That stands in the job's own file
//! in the update repository, and only the setup on the owner's Mac changes it. Here it is only read, so that the page can say which ones count.
use crate::{
    App,
    fail::{Fail, Result},
    job::Counted,
    release::PURPOSE,
    second::{Asked, New, browser, label, session},
    secret::{Cookie, Hash, text},
    store::{self, User, now},
};
use axum::{Json, extract::State as Shared, http::HeaderMap};
use base64::{
    Engine,
    prelude::{BASE64_STANDARD, BASE64_URL_SAFE_NO_PAD},
};
use rusqlite::{OptionalExtension, Transaction, params};
use serde::Serialize;
use serde_json::{Value, json};
use std::{
    sync::Arc,
    time::{Duration, Instant},
};
use webauthn_rs::prelude::*;

/// As many as the job and the signer take.
const MOST: usize = 3;
/// What stands before the point in the public half of a P-256 key, as openssl and everybody else writes it (SPKI).
pub const P256: [u8; 27] = [
    0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a,
    0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00, 0x04,
];
/// The page looks again while one waits for the Mac.
const LOOK_AGAIN: Duration = Duration::from_secs(10);

/// The first one stands in the table from before, so that the program from before can release with it. The others stand beside it.
const ALL: &str = "(SELECT user, id, name, key, made FROM release_keys UNION ALL SELECT user, id, name, key, made FROM more_release_keys)";
const TABLES: [&str; 2] = ["release_keys", "more_release_keys"];

#[derive(Clone)]
pub struct Key {
    pub id: Vec<u8>,
    pub name: String,
    /// The public half, as SPKI.
    pub key: Vec<u8>,
    made: i64,
}

pub fn all(db: &Transaction, user: &User) -> Result<Vec<Key>> {
    let find = format!("SELECT id, name, key, made FROM {ALL} WHERE user = ?1 ORDER BY made, id");
    let read = |row: &rusqlite::Row| {
        Ok(Key {
            id: row.get(0)?,
            name: row.get(1)?,
            key: row.get(2)?,
            made: row.get(3)?,
        })
    };
    let mut find = db.prepare(&find)?;
    let all: rusqlite::Result<_> = find.query_map([user.id], read)?.collect();
    Ok(all?)
}

/// None: it isn't there, or not any more.
pub fn one(db: &Transaction, user: &User, id: &[u8]) -> Result<Option<Key>> {
    Ok(all(db, user)?.into_iter().find(|one| one.id == id))
}

// Making one, its name, and removing it.

/// What a new one needs. Whoever calls this has checked the fresh passkey and the role.
pub fn new_key(app: &App, db: &Transaction, user: &User, cookie: Hash) -> Result<Value> {
    let known = all(db, user)?;
    if known.len() >= MOST {
        return Err(Fail::FULL);
    }
    let known = known.into_iter().map(|one| one.id).collect();
    // Its name is all that the device's sheet says about what the finger is for.
    // For somebody of its own: Apple keeps one passkey for each person and page, so for the same one it would replace the one for signing in.
    let (mut question, state) = app
        .passkeys
        .start_passkey_registration(Uuid::new_v4(), PURPOSE, PURPOSE, Some(known))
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
        let id: &[u8] = passkey.cred_id();
        let is_there = format!("SELECT count(*) FROM {ALL} WHERE id = ?1");
        if db.query_row(&is_there, [id], |row| row.get::<_, i64>(0))? > 0 {
            return Err(Fail::NO);
        }
        // Once more, because another browser may have been faster.
        if all(db, &user)?.len() >= MOST {
            return Err(Fail::FULL);
        }
        let name = label(&new.name).unwrap_or_else(|| browser(&headers));
        let table = TABLES[usize::from(store::count(db, TABLES[0], &user.id)? > 0)];
        let add =
            format!("INSERT INTO {table} (user, id, name, key, made) VALUES (?1, ?2, ?3, ?4, ?5)");
        db.execute(&add, params![user.id, id, name, key, now()])?;
        store::note(db, &user, "releaseKeyAdded", &name)?;
        Ok(Json(json!({})))
    })
}

/// Gives back the name from before. None: it isn't one of these.
pub fn rename(db: &Transaction, user: &User, id: &[u8], name: &str) -> Result<Option<String>> {
    let Some(before) = one(db, user, id)? else {
        return Ok(None);
    };
    for table in TABLES {
        let change = format!("UPDATE {table} SET name = ?3 WHERE user = ?1 AND id = ?2");
        db.execute(&change, params![user.id, id, name])?;
    }
    Ok(Some(before.name))
}

/// Only takes it off this page. Who shuts it out is the setup on the owner's Mac.
pub fn remove_key(
    db: &Transaction,
    user: &User,
    id: &str,
    counted: Option<Result<Counted>>,
) -> Result<()> {
    let id = BASE64_URL_SAFE_NO_PAD.decode(id);
    let id = id.map_err(|_| Fail::NOT_HERE)?;
    let (gone, rest): (Vec<Key>, Vec<Key>) =
        all(db, user)?.into_iter().partition(|one| one.id == id);
    let [gone] = &gone[..] else {
        return Err(Fail::NOT_HERE);
    };
    let mut next = rest.first();
    // Without the settings nothing is released from here, so nothing can be lost.
    if let Some(counted) = counted {
        // When nobody can say which ones count, it could be the last one.
        let counted = counted?;
        let other = rest.iter().find(|one| counted.has(one));
        if counted.has(gone) && other.is_none() {
            return Err(Fail::LAST);
        }
        next = other.or(next);
    }
    for table in [TABLES[0], TABLES[1], "release_keys_seen"] {
        let remove = format!("DELETE FROM {table} WHERE user = ?1 AND id = ?2");
        db.execute(&remove, params![user.id, id])?;
    }
    // The program from before knows only the first table, so one that counts stays in it.
    if let Some(next) = next
        && store::count(db, TABLES[0], &user.id)? == 0
    {
        db.execute("INSERT INTO release_keys (user, id, name, key, made) SELECT user, id, name, key, made FROM more_release_keys WHERE id = ?1", [&next.id])?;
        db.execute("DELETE FROM more_release_keys WHERE id = ?1", [&next.id])?;
    }
    store::note(db, user, "releaseKeyRemoved", &gone.name)
}

/// For "Your sign-in". The public half is no secret: the owner carries it to where it counts.
pub fn shown(db: &Transaction, user: &User) -> Result<Vec<Value>> {
    let show = |one: Key| json!({ "id": text(&one.id), "name": one.name, "key": BASE64_STANDARD.encode(one.key), "made": one.made });
    Ok(all(db, user)?.into_iter().map(show).collect())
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

/// It was used for a release. Until then the page says that nothing has shown yet that it works.
pub fn note_release(db: &Transaction, user: &User, id: &[u8]) -> Result<()> {
    let add = "INSERT INTO release_keys_seen (id, user, released) VALUES (?1, ?2, 1) ON CONFLICT (id) DO UPDATE SET released = 1";
    db.execute(add, params![id, user.id])?;
    Ok(())
}

// Which ones count.

/// What the job's file said last.
#[derive(Default)]
pub struct Seen(tokio::sync::Mutex<Option<(Instant, Result<Counted>)>>);

impl Counted {
    pub fn has(&self, one: &Key) -> bool {
        self.keys.contains(&one.key)
    }
}

/// None: releasing from here isn't set up.
pub async fn counted(app: &App) -> Option<Result<Counted>> {
    let job = app.release.job()?;
    let mut seen = app.release.counted.0.lock().await;
    if let Some((at, known)) = &*seen
        && at.elapsed() < LOOK_AGAIN
    {
        return Some(known.clone());
    }
    let asked = tokio::task::spawn_blocking(move || job.counted()).await;
    let new = asked.unwrap_or(Err(Fail::BROKEN));
    // Also when it failed: nobody asks GitHub faster for that.
    *seen = Some((Instant::now(), new.clone()));
    Some(new)
}

/// Before one is removed. Nobody from outside makes us ask GitHub.
pub async fn counted_for(app: &App, headers: &HeaderMap) -> Result<Option<Result<Counted>>> {
    let cookie = Cookie::Session.read(headers).ok_or(Fail::OUT)?;
    app.store
        .with(|db| store::is_session(db, &cookie))?
        .then_some(())
        .ok_or(Fail::OUT)?;
    Ok(counted(app).await)
}

/// Which ones the finger may be asked for. What is known to be refused isn't offered. But a look that fails, or one that finds none of ours,
/// never keeps anybody from releasing: then all are offered, and the job decides.
pub fn offered(mut all: Vec<Key>, counted: Option<&Counted>) -> Vec<Key> {
    if let Some(counted) = counted
        && all.iter().any(|one| counted.has(one))
    {
        all.retain(|one| counted.has(one));
    }
    all
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
enum Stands {
    Counts,
    /// The setup on the Mac has to take it first.
    NotYet,
    /// It counted, and doesn't any more. It never will again.
    Gone,
}

/// Which ones of whoever looks count, for the page. It doesn't keep a session alive, and only reads.
pub async fn stand(Shared(app): Shared<Arc<App>>, headers: HeaderMap) -> Result<Json<Value>> {
    let cookie = Cookie::Session.read(&headers).ok_or(Fail::OUT)?;
    let user = app
        .store
        .with(|db| store::watcher(db, &cookie))?
        .ok_or(Fail::OUT)?;
    if !user.is_super() {
        return Err(Fail::NOT_YOURS);
    }
    let counted = match counted(&app).await {
        None => return Ok(Json(json!({ "state": "off" }))),
        Some(Err(_)) => return Ok(Json(json!({ "state": "unknown" }))),
        Some(Ok(counted)) => counted,
    };
    app.store.with(|db| {
        // So that one that was taken away later isn't taken for a new one.
        let (mut find, mut others) = (
            db.prepare(&format!("SELECT user, id, key FROM {ALL}"))?,
            counted.keys.clone(),
        );
        let mut rows = find.query([])?;
        while let Some(row) = rows.next()? {
            let (whose, id, key): (store::Id, Vec<u8>, Vec<u8>) =
                (row.get(0)?, row.get(1)?, row.get(2)?);
            if counted.keys.contains(&key) {
                others.retain(|other| *other != key);
                db.execute(
                    "INSERT INTO release_keys_seen (id, user, counted) VALUES (?1, ?2, 1) ON CONFLICT (id) DO UPDATE SET counted = 1",
                    params![id, whose],
                )?;
            }
        }
        let mut keys = serde_json::Map::new();
        for one in all(db, &user)? {
            let find = "SELECT 1 FROM release_keys_seen WHERE id = ?1 AND counted = 1";
            let was_seen = db
                .query_row(find, [&one.id], |_| Ok(()))
                .optional()?
                .is_some();
            let stands = match was_seen {
                _ if counted.has(&one) => Stands::Counts,
                true => Stands::Gone,
                false => Stands::NotYet,
            };
            keys.insert(text(&one.id), json!(stands));
        }
        let mut find = db.prepare("SELECT id FROM release_keys_seen WHERE user = ?1 AND released = 1")?;
        let released = find.query_map([user.id], |row| Ok(text(&row.get::<_, Vec<u8>>(0)?)))?;
        let released: Vec<String> = released.collect::<rusqlite::Result<_>>()?;
        Ok(Json(json!({
            // The job from before knows only one, and can't be told of another.
            "state": if counted.is_list { "list" } else { "one" },
            "keys": keys,
            "others": others.len(),
            "released": released,
        })))
    })
}
