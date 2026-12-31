//! Who may use the dashboard. Only a super admin sees or changes it, each change with a fresh passkey.
use crate::{
    App,
    config::mailbox,
    fail::{Fail, Result},
    login::is_address,
    secret::{Cookie, Hash, hash, random, text},
    store::{self, Id, User, now},
};
use axum::{Json, extract::State, http::HeaderMap};
use base64::{Engine, prelude::BASE64_URL_SAFE_NO_PAD};
use rusqlite::{OptionalExtension, Transaction, params};
use serde::Deserialize;
use serde_json::{Value, json};
use std::sync::Arc;

const LIVES: i64 = 7 * 24 * 60 * 60 * 1000;

#[derive(Clone, Copy, Debug, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum Role {
    Super,
    Admin,
    Support,
    Viewer,
}

impl Role {
    fn name(self) -> &'static str {
        match self {
            Role::Super => "super",
            Role::Admin => "admin",
            Role::Support => "support",
            Role::Viewer => "viewer",
        }
    }
}

// MARK: Joining

/// Invitations that ended go, and with them whoever came but never set up a second step: until then their Google or Apple login alone is enough.
pub fn end_old(db: &Transaction) -> Result<()> {
    end(db, "ends <= ?1", now())
}

/// $which is one of our own words.
fn end(db: &Transaction, which: &'static str, value: impl rusqlite::ToSql) -> Result<()> {
    db.execute(
        &format!("DELETE FROM users WHERE id IN (SELECT user FROM invitations WHERE {which})"),
        [&value],
    )?;
    db.execute(&format!("DELETE FROM invitations WHERE {which}"), [&value])?;
    Ok(())
}

/// Somebody new came with the link from an invitation. It counts once, and only for its own address.
pub fn join(
    db: &Transaction,
    provider: &str,
    subject: &str,
    email: &str,
    link: &Hash,
) -> Result<User> {
    let mailbox = mailbox(email);
    let find = "SELECT role FROM invitations WHERE hash = ?1 AND mailbox = ?2 AND user IS NULL AND ends > ?3";
    let role: Option<String> = db
        .query_row(find, params![link, mailbox, now()], |row| row.get(0))
        .optional()?;
    let role = role.ok_or(Fail::NO)?;
    if is_member(db, &mailbox)? {
        return Err(Fail::NO);
    }
    let user = store::add_user(db, provider, subject, email, &role)?;
    db.execute(
        "UPDATE invitations SET user = ?2 WHERE hash = ?1",
        params![link, user.id],
    )?;
    store::note(db, &user, "joined", provider)?;
    Ok(user)
}

/// They have a second step now, so they stay.
pub fn settled(db: &Transaction, user: &User) -> Result<()> {
    db.execute("DELETE FROM invitations WHERE user = ?1", [user.id])?;
    Ok(())
}

fn is_member(db: &Transaction, address: &str) -> Result<bool> {
    let mut find = db.prepare("SELECT email FROM users")?;
    let all: Vec<String> = find
        .query_map([], |row| row.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    Ok(all.iter().any(|email| mailbox(email) == address))
}

// MARK: Changing. Whoever calls these has checked the fresh passkey of a super admin.

/// Gives back what stands in the link. We keep only its hash, so it is seen this once. A new one for the same address replaces the one before.
pub fn invite(db: &Transaction, by: &User, email: &str, role: Role) -> Result<Value> {
    let email = email.trim().to_ascii_lowercase();
    let mailbox = mailbox(&email);
    if !is_address(&email) {
        return Err(Fail::NO_ADDRESS);
    }
    if is_member(db, &mailbox)? {
        return Err(Fail::ALREADY);
    }
    let link = text(&random::<32>());
    let ends = now() + LIVES;
    db.execute(
        "INSERT OR REPLACE INTO invitations (mailbox, email, role, hash, maker, ends) VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        params![mailbox, email, role.name(), hash(&link), by.id, ends],
    )?;
    note(db, by, "invited", role.name(), &email)?;
    Ok(json!({ "invitation": link, "email": email }))
}

pub fn take_back(db: &Transaction, by: &User, email: &str) -> Result<()> {
    // Not one that somebody came with already: they are a member then.
    let remove =
        "DELETE FROM invitations WHERE mailbox = ?1 AND user IS NULL RETURNING email, role";
    let (email, role): (String, String) = db
        .query_row(remove, [mailbox(email)], |row| {
            Ok((row.get(0)?, row.get(1)?))
        })
        .optional()?
        .ok_or(Fail::NOT_HERE)?;
    note(db, by, "invitationTakenBack", &role, &email)
}

pub fn set_role(db: &Transaction, by: &User, id: &str, role: Role) -> Result<()> {
    let user = other(db, by, id)?;
    // Their authenticator doesn't count any more then.
    if role == Role::Super && store::count(db, "passkeys", &user.id)? == 0 {
        return Err(Fail::THEIR_PASSKEY_FIRST);
    }
    if user.role == role.name() {
        return Ok(());
    }
    db.execute(
        "UPDATE users SET role = ?2 WHERE id = ?1",
        params![user.id, role.name()],
    )?;
    // They sign in again, in the way that the new role asks for.
    db.execute("DELETE FROM sessions WHERE user = ?1", [user.id])?;
    end(db, "maker = ?1", user.id)?;
    note(db, by, "roleGiven", role.name(), &user.email)
}

/// $first are the addresses of the first super admins.
pub fn remove(db: &Transaction, by: &User, id: &str, first: &[String]) -> Result<()> {
    let user = other(db, by, id)?;
    // They may have come another way than by the settings. Then these must not bring them back.
    let mailbox = mailbox(&user.email);
    if first.contains(&mailbox) {
        db.execute(
            "INSERT OR IGNORE INTO claimed (mailbox) VALUES (?1)",
            [mailbox],
        )?;
    }
    end(db, "maker = ?1", user.id)?;
    // Their sessions, passkeys and all else go along.
    db.execute("DELETE FROM users WHERE id = ?1", [user.id])?;
    note(db, by, "memberRemoved", &user.role, &user.email)
}

/// Never oneself. So whoever does this is still there afterwards, and the last super admin can't go.
fn other(db: &Transaction, by: &User, id: &str) -> Result<User> {
    let id: Option<Id> = BASE64_URL_SAFE_NO_PAD
        .decode(id)
        .ok()
        .and_then(|id| id.try_into().ok());
    let user = store::user(db, &id.ok_or(Fail::NOT_HERE)?)?.ok_or(Fail::NOT_HERE)?;
    if user.id == by.id {
        return Err(Fail::YOURSELF);
    }
    Ok(user)
}

/// The page reads it back as the role, a space and the address. An address has no spaces.
fn note(db: &Transaction, by: &User, what: &str, role: &str, email: &str) -> Result<()> {
    store::note(db, by, what, &format!("{role} {email}"))
}

// MARK: Showing

pub async fn team(State(app): State<Arc<App>>, headers: HeaderMap) -> Result<Json<Value>> {
    app.store.with(|db| {
        let cookie = Cookie::Session.read(&headers).ok_or(Fail::OUT)?;
        let me = store::session(db, &cookie)?.ok_or(Fail::OUT)?;
        if !me.is_super() {
            return Err(Fail::NOT_YOURS);
        }
        end_old(db)?;
        let list = |sql: &str, read: &dyn Fn(&rusqlite::Row) -> rusqlite::Result<Value>| {
            Ok::<Vec<Value>, Fail>(
                db.prepare(sql)?
                    .query_map([], read)?
                    .collect::<rusqlite::Result<_>>()?,
            )
        };
        let people = list(
            "SELECT id, email, role,
                EXISTS (SELECT 1 FROM passkeys WHERE user = users.id),
                EXISTS (SELECT 1 FROM authenticators WHERE user = users.id),
                (SELECT max(at) FROM (SELECT max(used) AS at FROM sessions WHERE user = users.id UNION ALL SELECT max(at) FROM log WHERE user = users.id)),
                (SELECT ends FROM invitations WHERE user = users.id)
                FROM users ORDER BY made, email",
            &|row| {
                let id: Id = row.get(0)?;
                Ok(json!({ "id": text(&id), "isYou": id == me.id, "email": row.get::<_, String>(1)?, "role": row.get::<_, String>(2)?,
                    "passkey": row.get::<_, bool>(3)?, "code": row.get::<_, bool>(4)?, "last": row.get::<_, Option<i64>>(5)?, "ends": row.get::<_, Option<i64>>(6)? }))
            },
        )?;
        let invitations = list(
            "SELECT email, role, ends, (SELECT email FROM users WHERE id = maker) FROM invitations WHERE user IS NULL ORDER BY ends",
            &|row| Ok(json!({ "email": row.get::<_, String>(0)?, "role": row.get::<_, String>(1)?, "ends": row.get::<_, i64>(2)?, "by": row.get::<_, String>(3)? })),
        )?;
        let log = list(
            "SELECT at, email, what, about FROM log
                WHERE what IN ('firstSignIn', 'invited', 'invitationTakenBack', 'joined', 'roleGiven', 'memberRemoved', 'secondStepForgotten',
                    'testerAdded', 'testerChanged', 'testerRemoved', 'testerAtStore')
                ORDER BY id DESC LIMIT 20",
            &|row| Ok(json!({ "at": row.get::<_, i64>(0)?, "email": row.get::<_, String>(1)?, "what": row.get::<_, String>(2)?, "about": row.get::<_, String>(3)? })),
        )?;
        // Whether an address that Google doesn't vouch for has a way in.
        let has_apple = app.checker("apple").is_some();
        Ok(Json(json!({ "people": people, "invitations": invitations, "log": log, "hasApple": has_apple })))
    })
}
