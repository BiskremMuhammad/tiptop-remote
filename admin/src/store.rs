//! Everything the admin page keeps, in one SQLite file. It knows nothing of the app's accounts.
use crate::{
    fail::{Fail, Result},
    secret::{Hash, random},
};
use rusqlite::{Connection, OptionalExtension, Transaction, TransactionBehavior, params};
use serde::Serialize;
use std::{
    fs::OpenOptions,
    path::Path,
    sync::{Mutex, PoisonError},
    time::{SystemTime, UNIX_EPOCH},
};

pub type Id = [u8; 16];

/// Without use, and at the latest.
pub const IDLE: i64 = 15 * 60 * 1000;
pub const LONGEST: i64 = 8 * 60 * 60 * 1000;
const LOG_KEPT: i64 = 90 * 24 * 60 * 60 * 1000;

/// One step for each version of the file. A change only adds a step. An older program refuses the file after that, so going back loses data.
/// What an older program can simply overlook belongs into [`BESIDES`].
const STEPS: [&str; 1] = ["
CREATE TABLE users (
    id BLOB PRIMARY KEY,
    -- For showing who is who. It never decides who somebody is: `ways` does.
    email TEXT NOT NULL,
    role TEXT NOT NULL CHECK (role IN ('super', 'admin', 'support', 'viewer')),
    made INTEGER NOT NULL
) STRICT;
-- How somebody signs in: the provider's own number for them.
CREATE TABLE ways (
    provider TEXT NOT NULL,
    subject TEXT NOT NULL,
    user BLOB NOT NULL REFERENCES users ON DELETE CASCADE,
    PRIMARY KEY (provider, subject),
    UNIQUE (user, provider)
) STRICT;
-- The addresses of the first super admins that have been used. Each counts once, also when its user is gone.
CREATE TABLE claimed (mailbox TEXT PRIMARY KEY) STRICT;
CREATE TABLE sessions (
    hash BLOB PRIMARY KEY,
    user BLOB NOT NULL REFERENCES users ON DELETE CASCADE,
    made INTEGER NOT NULL,
    used INTEGER NOT NULL,
    browser TEXT NOT NULL
) STRICT;
CREATE TABLE passkeys (
    id BLOB PRIMARY KEY,
    user BLOB NOT NULL REFERENCES users ON DELETE CASCADE,
    name TEXT NOT NULL,
    body TEXT NOT NULL,
    made INTEGER NOT NULL
) STRICT;
CREATE INDEX passkeys_by_user ON passkeys (user);
CREATE TABLE authenticators (
    user BLOB PRIMARY KEY REFERENCES users ON DELETE CASCADE,
    secret BLOB NOT NULL,
    -- The last time step whose code was used, so that no code counts twice.
    step INTEGER NOT NULL
) STRICT;
CREATE TABLE recovery (
    user BLOB NOT NULL REFERENCES users ON DELETE CASCADE,
    hash BLOB NOT NULL,
    PRIMARY KEY (user, hash)
) STRICT;
-- What happened. It outlives the user, so it has the address itself.
CREATE TABLE log (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    at INTEGER NOT NULL,
    user BLOB NOT NULL,
    email TEXT NOT NULL,
    what TEXT NOT NULL,
    about TEXT NOT NULL
) STRICT;
CREATE TRIGGER log_stays BEFORE UPDATE ON log BEGIN SELECT RAISE(ABORT, 'the log stays as it is'); END;
-- For 90 days. This counts in whole seconds and we don't, so it gives one second more: else it would refuse what we rightly delete.
CREATE TRIGGER log_is_kept BEFORE DELETE ON log WHEN OLD.at > unixepoch() * 1000 + 1000 - 7776000000
    BEGIN SELECT RAISE(ABORT, 'the log is kept'); END;
"];

/// Tables of their own that nothing in [`STEPS`] knows of. They don't raise the version, so the program from before still opens the file, and a bad update goes back without losing anything.
/// Once one is out it stays as it is: a change to it is a step.
const BESIDES: &str = "
-- Whoever may join, until the invitation ends or they have set up their second step.
CREATE TABLE IF NOT EXISTS invitations (
    -- As `config::mailbox` writes it, so there is one for each person.
    mailbox TEXT PRIMARY KEY,
    email TEXT NOT NULL,
    role TEXT NOT NULL CHECK (role IN ('super', 'admin', 'support', 'viewer')),
    -- Of what stands in the link.
    hash BLOB NOT NULL UNIQUE,
    maker BLOB NOT NULL REFERENCES users ON DELETE CASCADE,
    ends INTEGER NOT NULL,
    -- Who came with it. They have no second step yet, and go when it ends.
    user BLOB UNIQUE REFERENCES users ON DELETE CASCADE
) STRICT;
CREATE INDEX IF NOT EXISTS invitations_by_maker ON invitations (maker);
-- Whoever gets new versions first. An address is here only until everything in `tests` is undone.
CREATE TABLE IF NOT EXISTS testers (
    mailbox TEXT PRIMARY KEY,
    email TEXT NOT NULL,
    made INTEGER NOT NULL
) STRICT;
CREATE TABLE IF NOT EXISTS tests (
    tester TEXT NOT NULL REFERENCES testers ON DELETE CASCADE,
    platform TEXT NOT NULL CHECK (platform IN ('mac', 'iphone', 'android')),
    -- 'done' and the end of 'leaving' are what a person noted after doing it at the store. For the Mac the website's list says it.
    state TEXT NOT NULL CHECK (state IN ('wanted', 'done', 'leaving')),
    -- What stands in the link for the Mac. It opens nothing: it only chooses which of our signed versions a Mac takes.
    number TEXT UNIQUE,
    PRIMARY KEY (tester, platform),
    CHECK ((platform = 'mac') = (number IS NOT NULL))
) STRICT;
-- Our own look at the server every five minutes, for 90 days. No milliseconds: it gave no answer.
CREATE TABLE IF NOT EXISTS looks (at INTEGER PRIMARY KEY, ms INTEGER) STRICT;
-- A super admin's second passkey, only for releasing. It is apart from `passkeys`, so it can never sign anybody in.
CREATE TABLE IF NOT EXISTS release_keys (
    user BLOB PRIMARY KEY REFERENCES users ON DELETE CASCADE,
    id BLOB NOT NULL UNIQUE,
    name TEXT NOT NULL,
    -- The public half, as SPKI. Nothing in this file says whose key counts for a release: that stands in the update repository.
    key BLOB NOT NULL,
    made INTEGER NOT NULL
) STRICT;
-- How many people use Tiptop, each night, as totals only. For 400 days, and by kind of device never an exact number below five.
CREATE TABLE IF NOT EXISTS totals (day TEXT PRIMARY KEY, body TEXT NOT NULL) STRICT;
-- Once a week, of those who joined a week and a month before: how many have two devices, and how many were online. Also for 400 days.
CREATE TABLE IF NOT EXISTS weeks (day TEXT PRIMARY KEY, body TEXT NOT NULL) STRICT;
-- With which passkey somebody signed in, only to show its name. A session with a code isn't in it.
CREATE TABLE IF NOT EXISTS session_passkeys (
    session BLOB PRIMARY KEY REFERENCES sessions ON DELETE CASCADE,
    passkey BLOB NOT NULL REFERENCES passkeys ON DELETE CASCADE
) STRICT;
-- The second and the third passkey for releasing. `release_keys` keeps the first one, where the program from before looks for it.
CREATE TABLE IF NOT EXISTS more_release_keys (
    id BLOB PRIMARY KEY,
    user BLOB NOT NULL REFERENCES users ON DELETE CASCADE,
    name TEXT NOT NULL,
    key BLOB NOT NULL,
    made INTEGER NOT NULL
) STRICT;
CREATE INDEX IF NOT EXISTS more_release_keys_by_user ON more_release_keys (user);
-- Which release passkeys counted once: one that did and doesn't any more was taken away, and is never new again. And which were used for a release. Only for the words on the page.
CREATE TABLE IF NOT EXISTS release_keys_seen (
    id BLOB PRIMARY KEY,
    user BLOB NOT NULL REFERENCES users ON DELETE CASCADE,
    counted INTEGER NOT NULL DEFAULT 0,
    released INTEGER NOT NULL DEFAULT 0
) STRICT;
";

pub struct Store(Mutex<Connection>);

#[derive(Clone, Debug, Serialize)]
pub struct User {
    #[serde(skip)]
    pub id: Id,
    pub email: String,
    pub role: String,
}

impl User {
    pub fn is_super(&self) -> bool {
        self.role == "super"
    }
}

/// Only for our user, before there is anything in it.
fn make_private(path: &Path, must_be_new: bool) -> rusqlite::Result<()> {
    let mut open = OpenOptions::new();
    open.write(true)
        .create(!must_be_new)
        .create_new(must_be_new);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut open, 0o600);
    open.open(path)
        .map(drop)
        .map_err(|_| rusqlite::Error::InvalidPath(path.into()))
}

impl Store {
    pub fn open(path: &Path) -> rusqlite::Result<Store> {
        make_private(path, false)?;
        let mut db = Connection::open(path)?;
        db.pragma_update(None, "journal_mode", "WAL")?;
        db.pragma_update(None, "synchronous", "FULL")?;
        db.pragma_update(None, "foreign_keys", true)?;
        db.pragma_update(None, "secure_delete", true)?;
        let tx = db.transaction()?;
        let version: u32 = tx.pragma_query_value(None, "user_version", |row| row.get(0))?;
        // A newer file than this program: it must not touch it.
        let missing = STEPS
            .get(version as usize..)
            .ok_or(rusqlite::Error::IntegralValueOutOfRange(0, version.into()))?;
        for step in missing {
            tx.execute_batch(step)?;
        }
        tx.execute_batch(BESIDES)?;
        tx.pragma_update(None, "user_version", STEPS.len() as u32)?;
        tx.commit()?;
        Ok(Store(Mutex::new(db)))
    }

    pub fn backup(from: &Path, to: &Path) -> rusqlite::Result<()> {
        let db = Connection::open_with_flags(from, rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE)?;
        db.busy_timeout(std::time::Duration::from_secs(30))?;
        make_private(to, true)?;
        db.execute("VACUUM INTO ?1", [to.to_string_lossy()])?;
        Ok(())
    }

    /// One at a time, and all of it or nothing. The few people here and one small file need no more.
    pub fn with<T>(&self, work: impl FnOnce(&Transaction) -> Result<T>) -> Result<T> {
        let mut db = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let result = work(&tx)?;
        tx.commit()?;
        Ok(result)
    }
}

pub fn now() -> i64 {
    let since = SystemTime::now().duration_since(UNIX_EPOCH);
    since.map_or(0, |since| since.as_millis() as i64)
}

pub fn user(db: &Transaction, id: &Id) -> Result<Option<User>> {
    let read = |row: &rusqlite::Row| {
        Ok(User {
            id: *id,
            email: row.get(0)?,
            role: row.get(1)?,
        })
    };
    Ok(db
        .query_row("SELECT email, role FROM users WHERE id = ?1", [id], read)
        .optional()?)
}

pub fn by_way(db: &Transaction, provider: &str, subject: &str) -> Result<Option<User>> {
    let find = "SELECT user FROM ways WHERE provider = ?1 AND subject = ?2";
    let id: Option<Id> = db
        .query_row(find, [provider, subject], |row| row.get(0))
        .optional()?;
    id.map_or(Ok(None), |id| user(db, &id))
}

/// Makes the first super admin for this address, if nobody has used it yet.
pub fn claim(
    db: &Transaction,
    provider: &str,
    subject: &str,
    email: &str,
    mailbox: &str,
) -> Result<Option<User>> {
    if db.execute(
        "INSERT OR IGNORE INTO claimed (mailbox) VALUES (?1)",
        [mailbox],
    )? == 0
    {
        return Ok(None);
    }
    let user = add_user(db, provider, subject, email, "super")?;
    note(db, &user, "firstSignIn", provider)?;
    Ok(Some(user))
}

pub fn add_user(
    db: &Transaction,
    provider: &str,
    subject: &str,
    email: &str,
    role: &str,
) -> Result<User> {
    let user = User {
        id: random(),
        email: email.into(),
        role: role.into(),
    };
    db.execute(
        "INSERT INTO users (id, email, role, made) VALUES (?1, ?2, ?3, ?4)",
        params![user.id, user.email, user.role, now()],
    )?;
    add_way(db, &user, provider, subject)?;
    Ok(user)
}

pub fn add_way(db: &Transaction, user: &User, provider: &str, subject: &str) -> Result<()> {
    let add = "INSERT INTO ways (provider, subject, user) VALUES (?1, ?2, ?3)";
    db.execute(add, params![provider, subject, user.id])?;
    Ok(())
}

/// $what is one of our own words, never something a person wrote. $about may be, and is only shown as text.
pub fn note(db: &Transaction, user: &User, what: &str, about: &str) -> Result<()> {
    db.execute("DELETE FROM log WHERE at < ?1", [now() - LOG_KEPT])?;
    let add = "INSERT INTO log (at, user, email, what, about) VALUES (?1, ?2, ?3, ?4, ?5)";
    db.execute(add, params![now(), user.id, user.email, what, about])?;
    Ok(())
}

/// Who this session belongs to. It goes on from now, but never for longer than [`LONGEST`].
pub fn session(db: &Transaction, hash: &Hash) -> Result<Option<User>> {
    let now = now();
    db.execute(
        "DELETE FROM sessions WHERE used <= ?1 OR made <= ?2",
        [now - IDLE, now - LONGEST],
    )?;
    let find = "UPDATE sessions SET used = ?2 WHERE hash = ?1 RETURNING user";
    let id: Option<Id> = db
        .query_row(find, params![hash, now], |row| row.get(0))
        .optional()?;
    id.map_or(Ok(None), |id| user(db, &id))
}

/// Whether this session is still good, without using it.
pub fn is_session(db: &Transaction, hash: &Hash) -> Result<bool> {
    let now = now();
    let find = "SELECT count(*) FROM sessions WHERE hash = ?1 AND used > ?2 AND made > ?3";
    let count: i64 = db.query_row(find, params![hash, now - IDLE, now - LONGEST], |row| {
        row.get(0)
    })?;
    Ok(count > 0)
}

/// Whose session this is, without using it.
pub fn watcher(db: &Transaction, hash: &Hash) -> Result<Option<User>> {
    if !is_session(db, hash)? {
        return Ok(None);
    }
    let find = "SELECT user FROM sessions WHERE hash = ?1";
    user(db, &db.query_row(find, [hash], |row| row.get(0))?)
}

pub fn end_session(db: &Transaction, hash: &Hash) -> Result<()> {
    db.execute("DELETE FROM sessions WHERE hash = ?1", [hash])?;
    Ok(())
}

pub fn count(db: &Transaction, table: &'static str, user: &Id) -> Result<i64> {
    let count = format!("SELECT count(*) FROM {table} WHERE user = ?1");
    Ok(db.query_row(&count, [user], |row| row.get(0))?)
}

/// The command for somebody who has lost everything. They sign in with Google or Apple again, and set up a new second step.
pub fn forget_second_step(path: &Path, email: &str) -> Result<()> {
    Store::open(path)?.with(|db| {
        let find = "SELECT id FROM users WHERE email = ?1";
        let ids: Vec<Id> = db
            .prepare(find)?
            .query_map([email], |row| row.get(0))?
            .collect::<rusqlite::Result<_>>()?;
        // Two people could have the same address, once by each provider. Then nobody is guessed.
        let [id] = ids[..] else {
            return Err(Fail::NOT_HERE);
        };
        for table in ["passkeys", "authenticators", "recovery", "sessions"] {
            db.execute(&format!("DELETE FROM {table} WHERE user = ?1"), [id])?;
        }
        let user = user(db, &id)?.ok_or(Fail::NOT_HERE)?;
        note(
            db,
            &user,
            "secondStepForgotten",
            "by command on the machine",
        )
    })
}
