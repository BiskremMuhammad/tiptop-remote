//! The passkey that a super admin has only for releasing. It is apart from the one for signing in, so neither can do the other's work.
//! This server never decides whose key counts for a release: whoever holds this machine could put in one of their own. That stands in the update repository.
use crate::{
    App,
    fail::{Fail, Result},
    second::{Asked, New, browser, session},
    secret::Hash,
    store::{self, User, now},
};
use axum::{Json, extract::State, http::HeaderMap};
use base64::{Engine, prelude::BASE64_STANDARD};
use rusqlite::{OptionalExtension, Transaction, params};
use serde_json::{Value, json};
use std::sync::Arc;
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
    app.asked.put(cookie, Asked::NewReleaseKey(state));
    serde_json::to_value(question).map_err(|_| Fail::BROKEN)
}

/// The browser made it.
pub async fn add_key(
    State(app): State<Arc<App>>,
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
