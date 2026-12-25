//! Everything the server keeps, in one SQLite file.
use crate::error::{Fail, Result};
use rusqlite::{Connection, OptionalExtension, Transaction, TransactionBehavior, params};
use std::{
    fs::OpenOptions,
    path::Path,
    sync::{Arc, Mutex, PoisonError},
    time::{SystemTime, UNIX_EPOCH},
};
use subtle::ConstantTimeEq;
use tiptop_account::{AccountLog, Entry, Hash, Id, Key, sha256};

const TOKEN_LIFETIME: i64 = 60 * 60 * 1000;
/// A device may ask for a new token while a request with the last one is still under way.
const TOKENS_PER_DEVICE: i64 = 4;
/// Devices that signed in and wait to be added, or were removed.
const WAITING_PER_ACCOUNT: i64 = 16;
/// How long such a device is remembered after it was last here.
const FORGET_AFTER: i64 = 30 * 24 * 60 * 60 * 1000;

const SCHEMA: &str = "
CREATE TABLE accounts (
    id BLOB PRIMARY KEY,
    provider TEXT NOT NULL,
    subject TEXT NOT NULL,
    UNIQUE (provider, subject)
) STRICT;
CREATE TABLE entries (
    account BLOB NOT NULL REFERENCES accounts ON DELETE CASCADE,
    sequence INTEGER NOT NULL,
    body BLOB NOT NULL,
    signer BLOB NOT NULL,
    signature BLOB NOT NULL,
    PRIMARY KEY (account, sequence)
) STRICT;
-- The devices on the list now. Worked out from `entries`, for quick answers.
CREATE TABLE members (
    account BLOB NOT NULL REFERENCES accounts ON DELETE CASCADE,
    device BLOB NOT NULL,
    viewer_key BLOB NOT NULL,
    PRIMARY KEY (account, device)
) STRICT;
-- Devices that are signed in. Being here gives a device nothing but the right to ask to be added.
CREATE TABLE devices (
    id BLOB PRIMARY KEY,
    account BLOB NOT NULL REFERENCES accounts ON DELETE CASCADE,
    key BLOB NOT NULL,
    platform TEXT NOT NULL,
    seen INTEGER NOT NULL
) STRICT;
CREATE INDEX devices_by_account ON devices (account);
CREATE TABLE tokens (
    hash BLOB PRIMARY KEY,
    device BLOB NOT NULL REFERENCES devices ON DELETE CASCADE,
    expires INTEGER NOT NULL
) STRICT;
CREATE INDEX tokens_by_device ON tokens (device);
CREATE TABLE joins (
    id BLOB PRIMARY KEY,
    account BLOB NOT NULL REFERENCES accounts ON DELETE CASCADE,
    device BLOB NOT NULL REFERENCES devices ON DELETE CASCADE,
    commitment BLOB NOT NULL,
    expires INTEGER NOT NULL,
    answer_nonce BLOB,
    answer_head BLOB,
    answer_by BLOB,
    reveal_nonce BLOB,
    reveal_device BLOB,
    declined INTEGER NOT NULL DEFAULT 0
) STRICT;
CREATE INDEX joins_by_account ON joins (account);
CREATE INDEX joins_by_device ON joins (device);
";
/// What came later, one step for each version of the file.
/// Never make `accounts` anew: dropping it would delete every list and device with it.
const STEPS: [&str; 2] = [
    "
-- The person's name and picture and what they call their devices. For showing only.
CREATE TABLE profiles (
    account BLOB PRIMARY KEY REFERENCES accounts ON DELETE CASCADE,
    version INTEGER NOT NULL,
    body BLOB NOT NULL
) STRICT;
",
    "
-- Other ways to sign in to an account. The one that made it stays in `accounts`.
CREATE TABLE sign_ins (
    provider TEXT NOT NULL,
    subject TEXT NOT NULL,
    account BLOB NOT NULL REFERENCES accounts ON DELETE CASCADE,
    PRIMARY KEY (provider, subject)
) STRICT;
CREATE INDEX sign_ins_by_account ON sign_ins (account);
-- The fingerprint of the person's address, at one account only.
ALTER TABLE accounts ADD COLUMN address BLOB;
CREATE UNIQUE INDEX accounts_by_address ON accounts (address);
-- How a device that waits signed in. It counts for the account once the device is on the list.
ALTER TABLE devices ADD COLUMN provider TEXT;
ALTER TABLE devices ADD COLUMN subject TEXT;
ALTER TABLE devices ADD COLUMN address BLOB;
-- Shows whether the fingerprints were made with the key that the server has now. At most one row.
CREATE TABLE address_key (
    one INTEGER PRIMARY KEY CHECK (one = 1),
    check_value BLOB NOT NULL
) STRICT;
",
];
const VERSION: i64 = 1 + STEPS.len() as i64;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Standing {
    /// The account has no log yet.
    New,
    /// Not on the list, or not any more.
    Pending,
    Active,
}

impl Standing {
    pub fn name(self) -> &'static str {
        match self {
            Standing::New => "new",
            Standing::Pending => "pending",
            Standing::Active => "active",
        }
    }
}

/// The device a request comes from.
#[derive(Clone, Copy, Debug)]
pub struct Caller {
    pub account: Id,
    pub device: Id,
    pub standing: Standing,
}

impl Caller {
    pub fn active(self) -> Result<Caller> {
        if self.standing == Standing::Active {
            Ok(self)
        } else {
            Err(Fail::NOT_ON_LIST)
        }
    }
}

#[derive(Clone)]
pub struct Store(Arc<Mutex<Connection>>);

impl Store {
    pub fn open(path: &Path) -> rusqlite::Result<Store> {
        create_private(path, false);
        let mut db = Connection::open(path)?;
        db.pragma_update(None, "journal_mode", "WAL")?;
        // A device keeps every entry it has seen, so losing one in a power cut would fork its account.
        db.pragma_update(None, "synchronous", "FULL")?;
        db.pragma_update(None, "foreign_keys", true)?;
        // "Forgets everything" means the bytes in the file too.
        db.pragma_update(None, "secure_delete", true)?;
        let tx = db.transaction()?;
        let mut version = tx.pragma_query_value(None, "user_version", |row| row.get(0))?;
        if version == 0 {
            tx.execute_batch(SCHEMA)?;
            version = 1;
        }
        if !(1..=VERSION).contains(&version) {
            return Err(rusqlite::Error::IntegralValueOutOfRange(0, version));
        }
        for step in &STEPS[version as usize - 1..] {
            tx.execute_batch(step)?;
        }
        tx.pragma_update(None, "user_version", VERSION)?;
        tx.commit()?;
        Ok(Store(Arc::new(Mutex::new(db))))
    }

    /// Leaves everything in the one file, for whoever copies it after a stop.
    pub fn finish(&self) {
        let db = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        if let Err(error) = db.execute_batch("PRAGMA wal_checkpoint(TRUNCATE)") {
            tracing::warn!(%error, "keep the -wal file with the database");
        }
    }

    /// A complete copy in one file, while the server runs.
    pub fn backup(from: &Path, to: &Path) -> rusqlite::Result<()> {
        let db = Connection::open_with_flags(from, rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE)?;
        db.busy_timeout(std::time::Duration::from_secs(30))?;
        create_private(to, true);
        db.execute("VACUUM INTO ?1", [to.to_string_lossy()])?;
        Ok(())
    }

    /// Remembers which key the fingerprints of addresses are made with. False when it was another one until now:
    /// then the new key does nothing until [`forget_addresses`](Self::forget_addresses).
    pub fn use_address_key(&self, check_value: &Hash) -> rusqlite::Result<bool> {
        let db = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        db.execute(
            "INSERT INTO address_key (one, check_value) VALUES (1, ?1) ON CONFLICT DO NOTHING",
            [check_value],
        )?;
        is_address_key(&db, check_value)
    }

    /// For when the key is lost. Sign-ins that belong to an account stay, and the server starts to note addresses again.
    /// Also while the server runs: until its next start it then notes nothing.
    pub fn forget_addresses(path: &Path) -> rusqlite::Result<()> {
        let mut db =
            Connection::open_with_flags(path, rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE)?;
        db.busy_timeout(std::time::Duration::from_secs(30))?;
        db.pragma_update(None, "secure_delete", true)?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        tx.execute_batch(
            "UPDATE accounts SET address = NULL; UPDATE devices SET address = NULL; DELETE FROM address_key;",
        )?;
        tx.commit()
    }

    /// Runs `work` in one transaction, away from the threads that serve the network. An error undoes it.
    pub async fn run<T: Send + 'static>(
        &self,
        work: impl FnOnce(&Transaction) -> Result<T> + Send + 'static,
    ) -> Result<T> {
        let db = self.0.clone();
        let run = move || {
            let mut db = db.lock().unwrap_or_else(PoisonError::into_inner);
            // Waits its turn now. Beginning as a reader fails later if another program wrote in between.
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let result = work(&tx)?;
            tx.commit()?;
            Ok(result)
        };
        tokio::task::spawn_blocking(run)
            .await
            .unwrap_or(Err(Fail::BROKEN))
    }
}

fn is_address_key(db: &Connection, check_value: &Hash) -> rusqlite::Result<bool> {
    db.query_row(
        "SELECT EXISTS (SELECT 1 FROM address_key WHERE check_value = ?1)",
        [check_value],
        |row| row.get(0),
    )
}

/// Only the server's own user may read the file.
fn create_private(path: &Path, must_be_new: bool) {
    let mut options = OpenOptions::new();
    options
        .write(true)
        .create(!must_be_new)
        .create_new(must_be_new);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    // If this fails, opening the database says why.
    let _ = options.open(path);
}

pub fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |time| time.as_millis() as i64)
}

pub fn standing(db: &Transaction, account: Id, device: Id) -> Result<Standing> {
    let (started, listed) = db.query_row(
        "SELECT EXISTS (SELECT 1 FROM entries WHERE account = ?1),
                EXISTS (SELECT 1 FROM members WHERE account = ?1 AND device = ?2)",
        params![account.0, device.0],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )?;
    Ok(match (started, listed) {
        (false, _) => Standing::New,
        (true, false) => Standing::Pending,
        (true, true) => Standing::Active,
    })
}

/// Finds a token by its hash, so the time it takes says nothing about the token itself.
pub fn caller(db: &Transaction, token: &Hash) -> Result<Caller> {
    let row = db
        .query_row(
            "SELECT hash, account, device FROM tokens JOIN devices ON devices.id = device WHERE hash = ?1 AND expires > ?2",
            params![token, now()],
            |row| Ok((row.get::<_, Hash>(0)?, Id(row.get(1)?), Id(row.get(2)?))),
        )
        .optional()?;
    let (hash, account, device) = row.ok_or(Fail::TOKEN)?;
    if !bool::from(hash.ct_eq(token)) {
        return Err(Fail::TOKEN);
    }
    Ok(Caller {
        account,
        device,
        standing: standing(db, account, device)?,
    })
}

/// Who an account belongs to, as a hash. It stays the same when they delete the account and start again.
pub fn person(db: &Transaction, account: Id) -> Result<Hash> {
    let found = db.query_row(
        "SELECT provider, subject FROM accounts WHERE id = ?1",
        [account.0],
        |row| Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?)),
    );
    let (provider, subject) = found?;
    Ok(sha256(&[provider.as_bytes(), b"|", subject.as_bytes()]))
}

/// Where a device is signed in now, if anywhere.
pub fn device(db: &Transaction, device: Id) -> Result<Option<(Id, Key)>> {
    let found = db.query_row(
        "SELECT account, key FROM devices WHERE id = ?1",
        [device.0],
        |row| Ok((Id(row.get(0)?), row.get(1)?)),
    );
    Ok(found.optional()?)
}

pub struct SignedIn {
    pub caller: Caller,
    /// The other account this device was signed in to until now.
    pub left: Option<Id>,
    /// Whether this account hadn't seen this device before.
    pub is_new: bool,
    /// Waiting devices that made room for this one.
    pub forgotten: Vec<Id>,
}

/// `new_account`: the id for someone who has no account yet. Without it they are refused.
pub fn sign_in(
    db: &Transaction,
    provider: &str,
    subject: &str,
    id: Id,
    key: &Key,
    platform: &str,
    new_account: Option<Id>,
) -> Result<SignedIn> {
    if let Some(new) = new_account {
        db.execute(
            "INSERT INTO accounts (id, provider, subject) VALUES (?1, ?2, ?3) ON CONFLICT DO NOTHING",
            params![new.0, provider, subject],
        )?;
    }
    let account = db.query_row(
        "SELECT id FROM accounts WHERE provider = ?1 AND subject = ?2",
        params![provider, subject],
        |row| Ok(Id(row.get(0)?)),
    );
    let account = account.optional()?.ok_or(Fail::NO_NEW_ACCOUNTS)?;
    let home = device(db, id)?.map(|(home, _)| home);
    let left = home.filter(|old| *old != account);
    if left.is_some() {
        // Its tokens and joins there go with it.
        db.execute("DELETE FROM devices WHERE id = ?1", [id.0])?;
    }
    db.execute(
        "INSERT INTO devices (id, account, key, platform, seen) VALUES (?1, ?2, ?3, ?4, ?5)
         ON CONFLICT (id) DO UPDATE SET platform = excluded.platform, seen = excluded.seen",
        params![id.0, account.0, key, platform, now()],
    )?;
    // Someone who only has the sign-in can't pile up devices: the one unseen for longest makes room.
    let mut too_many = db.prepare_cached(
        "DELETE FROM devices WHERE id IN (
            SELECT id FROM devices WHERE account = ?1 AND id <> ?2
                AND id NOT IN (SELECT device FROM members WHERE account = ?1)
            ORDER BY seen DESC LIMIT -1 OFFSET ?3) RETURNING id",
    )?;
    let forgotten = too_many
        .query_map(params![account.0, id.0, WAITING_PER_ACCOUNT - 1], |row| {
            Ok(Id(row.get(0)?))
        })?
        .collect::<rusqlite::Result<_>>()?;
    Ok(SignedIn {
        caller: Caller {
            account,
            device: id,
            standing: standing(db, account, id)?,
        },
        left,
        is_new: home != Some(account),
        forgotten,
    })
}

pub fn add_token(db: &Transaction, device: Id, token: &Hash) -> Result<()> {
    db.execute(
        "INSERT INTO tokens (hash, device, expires) VALUES (?1, ?2, ?3)",
        params![token, device.0, now() + TOKEN_LIFETIME],
    )?;
    db.execute(
        "DELETE FROM tokens WHERE hash IN (
            SELECT hash FROM tokens WHERE device = ?1 ORDER BY expires DESC, rowid DESC LIMIT -1 OFFSET ?2)",
        params![device.0, TOKENS_PER_DEVICE],
    )?;
    seen(db, device)
}

pub fn seen(db: &Transaction, device: Id) -> Result<()> {
    db.execute(
        "UPDATE devices SET seen = ?2 WHERE id = ?1",
        params![device.0, now()],
    )?;
    Ok(())
}

/// The entries with a sequence above `after`, in order. Stops once their bodies are `most` bytes long.
pub fn entries(db: &Transaction, account: Id, after: i64, most: usize) -> Result<Vec<Entry>> {
    let mut query = db.prepare_cached(
        "SELECT body, signer, signature FROM entries WHERE account = ?1 AND sequence > ?2 ORDER BY sequence",
    )?;
    let rows = query.query_map(params![account.0, after], |row| {
        Ok(Entry {
            body: row.get(0)?,
            signer: row.get(1)?,
            signature: row.get(2)?,
        })
    })?;
    let (mut entries, mut size) = (vec![], 0);
    for entry in rows {
        let entry = entry?;
        size += entry.body.len();
        entries.push(entry);
        if size >= most {
            break;
        }
    }
    Ok(entries)
}

/// The sequence of the next entry and the hash of the last one.
pub fn head(db: &Transaction, account: Id) -> Result<(i64, Hash)> {
    let last = "SELECT sequence, body, signer, signature FROM entries WHERE account = ?1 ORDER BY sequence DESC LIMIT 1";
    let last = db.query_row(last, [account.0], |row| {
        let entry = Entry {
            body: row.get(1)?,
            signer: row.get(2)?,
            signature: row.get(3)?,
        };
        Ok((row.get::<_, i64>(0)? + 1, entry.hash()))
    });
    Ok(last.optional()?.unwrap_or_default())
}

/// Saves the last entry of `log`, which must be checked. Refuses it if another one came first.
/// Ends the tokens of every device that is no longer on the list.
pub fn save_entry(db: &Transaction, log: &AccountLog) -> Result<()> {
    let (account, entries) = (log.account().0, log.entries());
    let entry = entries.last().ok_or(Fail::BROKEN)?;
    let sequence = entries.len() as i64 - 1;
    if head(db, log.account())?.0 != sequence {
        return Err(Fail::STALE);
    }
    db.execute(
        "INSERT INTO entries (account, sequence, body, signer, signature) VALUES (?1, ?2, ?3, ?4, ?5)",
        params![account, sequence, entry.body, entry.signer, entry.signature],
    )?;
    let before = members(db, log.account())?;
    db.execute("DELETE FROM members WHERE account = ?1", [account])?;
    for device in log.devices() {
        db.execute(
            "INSERT INTO members (account, device, viewer_key) VALUES (?1, ?2, ?3)",
            params![account, device.id.0, device.record.viewer_key],
        )?;
    }
    for gone in before.into_iter().filter(|id| log.device(*id).is_none()) {
        let here = "device = ?1 AND device IN (SELECT id FROM devices WHERE account = ?2)";
        db.execute(
            &format!("DELETE FROM tokens WHERE {here}"),
            params![gone.0, account],
        )?;
        db.execute(
            &format!("DELETE FROM joins WHERE {here}"),
            params![gone.0, account],
        )?;
    }
    Ok(())
}

fn members(db: &Transaction, account: Id) -> Result<Vec<Id>> {
    let mut query = db.prepare_cached("SELECT device FROM members WHERE account = ?1")?;
    let rows = query.query_map([account.0], |row| Ok(Id(row.get(0)?)))?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

pub fn viewer_key(db: &Transaction, caller: Caller) -> Result<Key> {
    Ok(db.query_row(
        "SELECT viewer_key FROM members WHERE account = ?1 AND device = ?2",
        params![caller.account.0, caller.device.0],
        |row| row.get(0),
    )?)
}

/// When each device on the list was last here. None for one that is signed out or signed in elsewhere.
pub fn last_seen(db: &Transaction, account: Id) -> Result<Vec<(Id, Option<i64>)>> {
    let mut query = db.prepare_cached(
        "SELECT device, seen FROM members LEFT JOIN devices ON devices.id = device AND devices.account = members.account
         WHERE members.account = ?1",
    )?;
    let rows = query.query_map([account.0], |row| Ok((Id(row.get(0)?), row.get(1)?)))?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

/// Its version, and the profile itself unless the caller has that version. Version 0 means there is none.
pub fn profile(db: &Transaction, account: Id, have: i64) -> Result<(i64, Option<Vec<u8>>)> {
    let found = db.query_row(
        "SELECT version, CASE WHEN version <> ?2 THEN body END FROM profiles WHERE account = ?1",
        params![account.0, have],
        |row| Ok((row.get(0)?, row.get(1)?)),
    );
    Ok(found.optional()?.unwrap_or_default())
}

/// Refuses it when another device changed the profile first.
pub fn save_profile(db: &Transaction, account: Id, version: i64, body: &[u8]) -> Result<()> {
    if version != profile(db, account, -1)?.0 + 1 {
        return Err(Fail::STALE);
    }
    db.execute(
        "INSERT INTO profiles (account, version, body) VALUES (?1, ?2, ?3)
         ON CONFLICT (account) DO UPDATE SET version = excluded.version, body = excluded.body",
        params![account.0, version, body],
    )?;
    Ok(())
}

pub fn delete_account(db: &Transaction, account: Id) -> Result<()> {
    db.execute("DELETE FROM accounts WHERE id = ?1", [account.0])?;
    Ok(())
}

/// Forgets what has expired. Accounts with a log stay until their owner deletes them.
pub fn clean(db: &Transaction) -> Result<()> {
    let now = now();
    db.execute("DELETE FROM tokens WHERE expires <= ?1", [now])?;
    db.execute("DELETE FROM joins WHERE expires <= ?1", [now])?;
    db.execute(
        "DELETE FROM devices WHERE seen < ?1
            AND NOT EXISTS (SELECT 1 FROM members WHERE device = id AND members.account = devices.account)",
        [now - FORGET_AFTER],
    )?;
    db.execute(
        "DELETE FROM accounts WHERE id NOT IN (SELECT account FROM entries) AND id NOT IN (SELECT account FROM devices)",
        [],
    )?;
    Ok(())
}
