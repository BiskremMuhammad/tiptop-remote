//! The requests in the "Server" section of `ACCOUNT.md`, except the two WebSockets.
use crate::{
    App, Token,
    challenge::random,
    error::{Fail, Result},
    hub::Hint,
    limits::{Rule, Who},
    push::Ring,
    store::{self, Caller, Service, Standing, now},
};
use axum::{
    Extension,
    body::Bytes,
    extract::{FromRequest, Path, Query, Request, State, rejection::QueryRejection},
    http::{StatusCode, header::CONTENT_TYPE},
    response::{IntoResponse, Response},
};
use rusqlite::{OptionalExtension, Row, Transaction, params};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use serde_json::{Value, json};
use std::sync::Arc;
use tiptop_account::*;

/// Changes in one account. Nobody gets here by using the app, but every device has to read them all.
const MOST_ENTRIES: usize = 1000;
/// How much of the list goes in one answer, in bytes of bodies.
const PAGE: usize = 64 * 1024;
/// A profile, in bytes: a small picture and at most 32 names.
const LARGEST_PROFILE: usize = 128 * 1024;
/// Apple and Google say never to count on their length. Today Apple's have 32 bytes, and Google's 22.
const LARGEST_ADDRESS: usize = 200;
const JOIN_LIFETIME: i64 = 10 * 60 * 1000;

type Server = State<Arc<App>>;

/// JSON both ways.
pub struct Json<T>(pub T);

impl<S: Send + Sync, T: DeserializeOwned> FromRequest<S> for Json<T> {
    type Rejection = Fail;
    async fn from_request(request: Request, state: &S) -> Result<Self> {
        let body = Bytes::from_request(request, state).await.map_err(|error| {
            match error.into_response().status() {
                StatusCode::PAYLOAD_TOO_LARGE => Fail(StatusCode::PAYLOAD_TOO_LARGE, "tooLong"),
                _ => Fail::MALFORMED,
            }
        })?;
        serde_json::from_slice(&body)
            .map(Json)
            .map_err(|_| Fail::MALFORMED)
    }
}

impl<T: Serialize> IntoResponse for Json<T> {
    fn into_response(self) -> Response {
        match serde_json::to_vec(&self.0) {
            Ok(json) => ([(CONTENT_TYPE, "application/json")], json).into_response(),
            Err(_) => Fail::BROKEN.into_response(),
        }
    }
}

#[derive(Serialize)]
pub struct Nothing {}
const OK: Json<Nothing> = Json(Nothing {});

// MARK: Signing in

#[derive(Serialize)]
pub struct Challenge {
    #[serde(with = "base64_bytes")]
    nonce: Nonce,
}

/// For whoever keeps the server running: it answers, its database does too, and which build this is.
pub async fn health(State(app): State<Arc<App>>) -> Result<Json<Value>> {
    app.store.run(|_| Ok(())).await?;
    Ok(Json(json!({ "build": app.config.build })))
}

pub async fn challenge(
    State(app): Server,
    Extension(who): Extension<Who>,
) -> Result<Json<Challenge>> {
    app.limits.check(Rule::SignIn, who)?;
    Ok(Json(Challenge {
        nonce: app.challenges.make(),
    }))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SignIn {
    provider: String,
    id_token: String,
    #[serde(with = "base64_bytes")]
    nonce: Nonce,
    #[serde(with = "base64_bytes")]
    device: Vec<u8>,
    #[serde(with = "base64_bytes")]
    signature: Signature,
    /// "Not your account? Start your own": the account that isn't theirs.
    instead_of: Option<Id>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SignedIn {
    account: Id,
    device_id: Id,
    state: &'static str,
    token: String,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    can_start_own: bool,
}

pub async fn sign_in(
    State(app): Server,
    Extension(who): Extension<Who>,
    Json(request): Json<SignIn>,
) -> Result<Json<SignedIn>> {
    app.limits.check(Rule::SignIn, who)?;
    let record = Record::read(&request.device).map_err(|_| Fail::bad("record"))?;
    app.challenges.check(&request.nonce)?;
    let signed = |host: &String| {
        verify(
            &record.device_key,
            &signin_message(host, &request.nonce, &request.device),
            &request.signature,
        )
    };
    if !app.config.hosts.iter().any(signed) {
        return Err(Fail::SIGN_IN);
    }
    let person = app
        .person(&request.provider, &request.id_token, &request.nonce)
        .await?;
    app.challenges.spend(&request.nonce)?;

    let (token, hash) = Token::make();
    let platform = serde_json::to_value(record.platform)
        .ok()
        .and_then(|name| Some(name.as_str()?.to_owned()));
    let platform = platform.ok_or(Fail::BROKEN)?;
    let limits = app.clone();
    let new_account = app.config.new_accounts.then(|| Id(random()));
    let signed_in = app.store.run(move |db| {
        let (id, key) = (record.id(), &record.device_key);
        let signed_in = store::sign_in(
            db,
            &person,
            id,
            key,
            &platform,
            new_account,
            request.instead_of,
        )?;
        // An error here undoes the sign-in, so a stranger can't push out the owner's own new device with made-up ones.
        if signed_in.is_new {
            limits
                .limits
                .check(Rule::Newcomer, who.on(signed_in.caller.account))?;
        }
        store::add_token(db, id, &hash)?;
        Ok(signed_in)
    });
    let store::SignedIn {
        caller,
        left,
        forgotten,
        can_start_own,
        ..
    } = signed_in.await?;
    if let Some(left) = left {
        app.hub.close(left, Some(caller.device));
    }
    for (account, device) in forgotten {
        app.hub.close(account, Some(device));
    }
    Ok(Json(SignedIn {
        account: caller.account,
        device_id: caller.device,
        state: caller.standing.name(),
        token,
        can_start_own,
    }))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TokenRequest {
    device_id: Id,
    #[serde(with = "base64_bytes")]
    nonce: Nonce,
    #[serde(with = "base64_bytes")]
    signature: Signature,
}

#[derive(Serialize)]
pub struct NewToken {
    state: &'static str,
    token: String,
}

pub async fn token(
    State(app): Server,
    Extension(who): Extension<Who>,
    Json(request): Json<TokenRequest>,
) -> Result<Json<NewToken>> {
    app.limits.check(Rule::SignIn, who)?;
    app.challenges.check(&request.nonce)?;
    let (token, hash) = Token::make();
    let inside = app.clone();
    let standing = app.store.run(move |db| {
        let (account, key) = store::device(db, request.device_id)?.ok_or(Fail::SIGN_IN)?;
        let signed = |host: &String| {
            verify(
                &key,
                &token_message(host, &request.nonce),
                &request.signature,
            )
        };
        if !inside.config.hosts.iter().any(signed) {
            return Err(Fail::SIGN_IN);
        }
        inside.challenges.spend(&request.nonce)?;
        store::add_token(db, request.device_id, &hash)?;
        store::standing(db, account, request.device_id)
    });
    Ok(Json(NewToken {
        state: standing.await?.name(),
        token,
    }))
}

// MARK: The list

#[derive(Serialize)]
pub struct Head {
    sequence: i64,
    #[serde(with = "base64_bytes")]
    previous: Hash,
}

pub async fn head(State(app): Server, token: Token) -> Result<Json<Head>> {
    let (sequence, previous) = app
        .signed_in(token, |db, caller| store::head(db, caller.account))
        .await?;
    Ok(Json(Head { sequence, previous }))
}

#[derive(Deserialize)]
pub struct After {
    after: Option<i64>,
}

#[derive(Serialize)]
pub struct Entries {
    entries: Vec<Entry>,
}

pub async fn entries(
    State(app): Server,
    token: Token,
    after: Result<Query<After>, QueryRejection>,
) -> Result<Json<Entries>> {
    let Query(After { after }) = after.map_err(|_| Fail::MALFORMED)?;
    let entries = app.signed_in(token, move |db, caller| {
        caller.active()?;
        store::entries(db, caller.account, after.unwrap_or(-1), PAGE)
    });
    Ok(Json(Entries {
        entries: entries.await?,
    }))
}

pub async fn add_entry(
    State(app): Server,
    Extension(who): Extension<Who>,
    token: Token,
    Json(entry): Json<Entry>,
) -> Result<Json<Nothing>> {
    let inside = app.clone();
    let hash = token.0;
    let (caller, entries) = app
        .signed_in(token, move |db, caller| {
            // Whoever isn't on the list must not use up what the owner needs to remove a device.
            match caller.standing {
                Standing::Active => inside
                    .limits
                    .check(Rule::Entry, Who::Device(caller.device))?,
                _ => inside.limits.check(Rule::Outsider, who)?,
            }
            Ok((caller, store::entries(db, caller.account, -1, usize::MAX)?))
        })
        .await?;

    // Checks every signature again, so it runs where it doesn't hold up the database.
    let check = move || -> Result<AccountLog> {
        let mut log = AccountLog::read(caller.account, entries).map_err(|refusal| {
            tracing::error!(%refusal, "a saved log doesn't add up");
            Fail::BROKEN
        })?;
        let before = log.devices().len();
        log.append(entry).map_err(|refusal| match refusal {
            Refusal::Sequence | Refusal::Previous => Fail::STALE,
            refusal => Fail::bad(refusal.code()),
        })?;
        // A device can always be removed, however long the log is.
        if log.entries().len() > MOST_ENTRIES && log.devices().len() >= before {
            return Err(Fail::bad("logFull"));
        }
        // Only `start` and `recover` leave the sender as the only device when it wasn't on the list.
        let starts_over = matches!(log.devices(), [only] if only.id == caller.device);
        if caller.standing != Standing::Active && !starts_over {
            return Err(Fail::NOT_ON_LIST);
        }
        Ok(log)
    };
    let log = tokio::task::spawn_blocking(check)
        .await
        .unwrap_or(Err(Fail::BROKEN))?;
    let list: Vec<Id> = log.devices().iter().map(|device| device.id).collect();
    app.store
        .run(move |db| {
            store::caller(db, &hash)?;
            store::save_entry(db, &log)
        })
        .await?;
    app.hub.set_list(caller.account, &list);
    app.hub.hint(caller.account, Hint::Entries, None);
    Ok(OK)
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Presence {
    id: Id,
    online: bool,
    hosting: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    last_seen: Option<i64>,
}

#[derive(Serialize)]
pub struct Devices {
    devices: Vec<Presence>,
}

pub async fn devices(State(app): Server, token: Token) -> Result<Json<Devices>> {
    let read = app.signed_in(token, |db, caller| {
        caller.active()?;
        Ok((caller.account, store::last_seen(db, caller.account)?))
    });
    let (account, seen) = read.await?;
    let presence = |(id, last_seen)| {
        let (online, hosting) = app.hub.presence(account, id);
        Presence {
            id,
            online,
            hosting,
            last_seen,
        }
    };
    Ok(Json(Devices {
        devices: seen.into_iter().map(presence).collect(),
    }))
}

pub async fn delete_account(
    State(app): Server,
    token: Token,
    Json(request): Json<SignedByOwner>,
) -> Result<Json<Nothing>> {
    let inside = app.clone();
    let deleted = app.signed_in(token, move |db, caller| {
        caller.active()?;
        inside.by_owner(db, caller, &request, |host| {
            delete_message(host, &request.nonce, caller.account)
        })?;
        store::delete_account(db, caller.account)?;
        Ok(caller.account)
    });
    app.hub.close(deleted.await?, None);
    Ok(OK)
}

/// A challenge, and the signature of the device's viewer key, which asks its owner.
#[derive(Deserialize)]
pub struct SignedByOwner {
    #[serde(with = "base64_bytes")]
    nonce: Nonce,
    #[serde(with = "base64_bytes")]
    signature: Signature,
}

impl App {
    fn by_owner(
        &self,
        db: &Transaction,
        caller: Caller,
        request: &SignedByOwner,
        message: impl Fn(&str) -> Vec<u8>,
    ) -> Result<()> {
        self.challenges.check(&request.nonce)?;
        let key = store::viewer_key(db, caller)?;
        let signed = |host: &String| verify(&key, &message(host), &request.signature);
        if !self.config.hosts.iter().any(signed) {
            return Err(Fail::bad("signature"));
        }
        self.challenges.spend(&request.nonce)
    }
}

// MARK: The ways to sign in

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SignIns {
    sign_ins: Vec<Way>,
}

#[derive(Serialize)]
pub struct Way {
    provider: String,
    /// This one made the account and can't be taken off.
    made: bool,
}

pub async fn sign_ins(State(app): Server, token: Token) -> Result<Json<SignIns>> {
    let ways = app.signed_in(token, |db, caller| {
        caller.active()?;
        store::sign_ins(db, caller.account)
    });
    let ways = ways.await?.into_iter();
    Ok(Json(SignIns {
        sign_ins: ways
            .map(|(provider, made)| Way { provider, made })
            .collect(),
    }))
}

/// Needs the owner, like deleting the account: whoever can't sign in can't use the recovery code either.
pub async fn take_off(
    State(app): Server,
    token: Token,
    Path(provider): Path<String>,
    Json(request): Json<SignedByOwner>,
) -> Result<Json<Nothing>> {
    let inside = app.clone();
    let gone = app.signed_in(token, move |db, caller| {
        caller.active()?;
        inside.by_owner(db, caller, &request, |host| {
            take_off_message(host, &request.nonce, caller.account, &provider)
        })?;
        let gone = store::take_off_provider(db, caller.account, &provider)?;
        Ok((caller.account, gone))
    });
    let (account, gone) = gone.await?;
    for device in gone {
        app.hub.close(account, Some(device));
    }
    app.hub.hint(account, Hint::Joins, None);
    Ok(OK)
}

// MARK: The profile

/// The person's name and picture and what they call their devices. The server only passes it on.
#[derive(Serialize, Deserialize)]
pub struct Profile {
    version: i64,
    #[serde(
        with = "base64_bytes::option",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    body: Option<Vec<u8>>,
}

#[derive(Deserialize)]
pub struct Have {
    have: Option<i64>,
}

pub async fn profile(
    State(app): Server,
    token: Token,
    have: Result<Query<Have>, QueryRejection>,
) -> Result<Json<Profile>> {
    let Query(Have { have }) = have.map_err(|_| Fail::MALFORMED)?;
    let read = app.signed_in(token, move |db, caller| {
        caller.active()?;
        store::profile(db, caller.account, have.unwrap_or(-1))
    });
    let (version, body) = read.await?;
    Ok(Json(Profile { version, body }))
}

pub async fn set_profile(
    State(app): Server,
    token: Token,
    Json(profile): Json<Profile>,
) -> Result<Json<Nothing>> {
    let body = profile.body.ok_or(Fail::MALFORMED)?;
    if body.len() > LARGEST_PROFILE {
        return Err(Fail(StatusCode::PAYLOAD_TOO_LARGE, "tooLong"));
    }
    let inside = app.clone();
    let saved = app.signed_in(token, move |db, caller| {
        caller.active()?;
        inside
            .limits
            .check(Rule::Profile, Who::Device(caller.device))?;
        store::save_profile(db, caller.account, profile.version, &body)?;
        Ok(caller.account)
    });
    app.hub.hint(saved.await?, Hint::Profile, None);
    Ok(OK)
}

// MARK: Where Apple or Google reaches a device

#[derive(Deserialize)]
pub struct Push {
    #[serde(with = "base64_bytes")]
    address: Vec<u8>,
    /// Whether it is for Apple's service for development. Only with an address from Apple.
    sandbox: Option<bool>,
    /// Only `google`. An address from Apple has none, as the first apps sent it.
    service: Option<String>,
}

impl Push {
    fn service(&self) -> Result<Service> {
        match (self.service.as_deref(), self.sandbox) {
            (None, Some(false)) => Ok(Service::Apple),
            (None, Some(true)) => Ok(Service::AppleSandbox),
            (Some("google"), None) => Ok(Service::Google),
            (Some("google"), Some(_)) | (None, None) => Err(Fail::MALFORMED),
            (Some(_), _) => Err(Fail::bad("service")),
        }
    }
}

/// The id of an installation from Google's library. Its older tokens have a colon in them, and we don't send to those.
fn is_google_id(address: &[u8]) -> bool {
    (address.iter()).all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_'))
}

pub async fn set_push(
    State(app): Server,
    token: Token,
    Json(push): Json<Push>,
) -> Result<Json<Nothing>> {
    let (service, address) = (push.service()?, push.address);
    if !(1..=LARGEST_ADDRESS).contains(&address.len())
        || service == Service::Google && !is_google_id(&address)
    {
        return Err(Fail::bad("address"));
    }
    let inside = app.clone();
    app.signed_in(token, move |db, caller| {
        caller.active()?;
        inside
            .limits
            .check(Rule::Push, Who::Device(caller.device))?;
        // So that the app knows that it has to tell its owner itself.
        if !(inside.bell.as_ref()).is_some_and(|bell| bell.reaches.has(service)) {
            return Err(Fail::missing("noPush"));
        }
        store::set_reach(db, caller.device, &address, service)
    })
    .await?;
    Ok(OK)
}

pub async fn unset_push(State(app): Server, token: Token) -> Result<Json<Nothing>> {
    app.signed_in(token, |db, caller| {
        caller.active()?;
        store::unset_reach(db, caller.device)
    })
    .await?;
    Ok(OK)
}

// MARK: Joining

#[derive(Deserialize)]
pub struct Ask {
    #[serde(with = "base64_bytes")]
    commit: Hash,
}

#[derive(Serialize)]
pub struct Asked {
    id: Id,
}

pub async fn ask(
    State(app): Server,
    token: Token,
    Json(Ask { commit }): Json<Ask>,
) -> Result<Json<Asked>> {
    let inside = app.clone();
    let id = Id(random());
    let asked = app.signed_in(token, move |db, caller| {
        if caller.standing != Standing::Pending {
            return Err(Fail(StatusCode::FORBIDDEN, "notPending"));
        }
        inside.limits.check(Rule::Join, Who::Device(caller.device))?;
        // A device has one request at a time, and only so many devices can wait.
        db.execute("DELETE FROM joins WHERE device = ?1", [caller.device.0])?;
        db.execute(
            "INSERT INTO joins (id, account, device, commitment, expires) VALUES (?1, ?2, ?3, ?4, ?5)",
            params![id.0, caller.account.0, caller.device.0, commit, now() + JOIN_LIFETIME],
        )?;
        let rings = match &inside.bell {
            Some(bell) => store::may_ring(db, caller.account, caller.device, bell.reaches)?,
            None => false,
        };
        Ok((caller, rings))
    });
    let (
        Caller {
            account, device, ..
        },
        rings,
    ) = asked.await?;
    app.hub.hint(account, Hint::Joins, None);
    // The answer is the same whether it rings or not.
    if let (Some(bell), true) = (&app.bell, rings) {
        bell.ring(Ring { account, device });
    }
    Ok(Json(Asked { id }))
}

#[derive(Serialize)]
pub struct Joins {
    joins: Vec<Join>,
}

#[derive(Serialize)]
pub struct Join {
    id: Id,
    #[serde(with = "base64_bytes")]
    commit: Hash,
    platform: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    answer: Option<Answer>,
    #[serde(skip_serializing_if = "Option::is_none")]
    reveal: Option<Reveal>,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    declined: bool,
}

#[derive(Serialize, Deserialize)]
pub struct Answer {
    #[serde(with = "base64_bytes")]
    nonce: Nonce,
    #[serde(with = "base64_bytes")]
    head: Hash,
    /// Set by the server.
    #[serde(skip_deserializing, skip_serializing_if = "Option::is_none")]
    by: Option<Id>,
}

#[derive(Serialize, Deserialize)]
pub struct Reveal {
    #[serde(with = "base64_bytes")]
    nonce: Nonce,
    #[serde(with = "base64_bytes")]
    device: Vec<u8>,
}

pub async fn joins(State(app): Server, token: Token) -> Result<Json<Joins>> {
    let joins = app.signed_in(token, |db, caller| {
        let mut query = db.prepare_cached(
            "SELECT joins.id, commitment, platform, answer_nonce, answer_head, answer_by, reveal_nonce, reveal_device, declined
             FROM joins JOIN devices ON devices.id = joins.device
             WHERE joins.account = ?1 AND expires > ?2 AND (?3 OR joins.device = ?4) ORDER BY expires",
        )?;
        let everyone = caller.standing == Standing::Active;
        let rows = query.query_map(params![caller.account.0, now(), everyone, caller.device.0], read_join)?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    });
    Ok(Json(Joins {
        joins: joins.await?,
    }))
}

fn read_join(row: &Row) -> rusqlite::Result<Join> {
    let answer = row.get::<_, Option<Nonce>>(3)?;
    let reveal = row.get::<_, Option<Nonce>>(6)?;
    let answer = answer.map(|nonce| {
        Ok::<_, rusqlite::Error>(Answer {
            nonce,
            head: row.get(4)?,
            by: row.get::<_, Option<_>>(5)?.map(Id),
        })
    });
    let reveal = reveal.map(|nonce| {
        Ok::<_, rusqlite::Error>(Reveal {
            nonce,
            device: row.get(7)?,
        })
    });
    Ok(Join {
        id: Id(row.get(0)?),
        commit: row.get(1)?,
        platform: row.get(2)?,
        answer: answer.transpose()?,
        reveal: reveal.transpose()?,
        declined: row.get(8)?,
    })
}

/// A request to join, as the caller may see it: devices on the list see all of their account, others only their own.
struct OpenJoin {
    device: Id,
    commit: Hash,
    answered: bool,
    revealed: bool,
}

fn open_join(db: &Transaction, caller: Caller, id: &str) -> Result<(Id, OpenJoin)> {
    const NO_JOIN: Fail = Fail::missing("noJoin");
    let id: Id = id.parse().map_err(|_| NO_JOIN)?;
    let found = db.query_row(
        "SELECT device, commitment, answer_nonce IS NOT NULL, reveal_nonce IS NOT NULL, declined FROM joins
         WHERE id = ?1 AND account = ?2 AND expires > ?3 AND (?4 OR device = ?5)",
        params![id.0, caller.account.0, now(), caller.standing == Standing::Active, caller.device.0],
        |row| {
            let join =
                OpenJoin { device: Id(row.get(0)?), commit: row.get(1)?, answered: row.get(2)?, revealed: row.get(3)? };
            Ok((join, row.get::<_, bool>(4)?))
        },
    );
    match found.optional()?.ok_or(NO_JOIN)? {
        (_, true) => Err(Fail::conflict("declined")),
        (join, false) => Ok((id, join)),
    }
}

pub async fn answer(
    State(app): Server,
    token: Token,
    Path(id): Path<String>,
    Json(answer): Json<Answer>,
) -> Result<Json<Nothing>> {
    let saved = app.signed_in(token, move |db, caller| {
        caller.active()?;
        let (id, join) = open_join(db, caller, &id)?;
        if join.answered {
            return Err(Fail::conflict("answered"));
        }
        db.execute(
            "UPDATE joins SET answer_nonce = ?2, answer_head = ?3, answer_by = ?4 WHERE id = ?1",
            params![id.0, answer.nonce, answer.head, caller.device.0],
        )?;
        Ok((caller.account, join.device))
    });
    let (account, device) = saved.await?;
    app.hub.hint(account, Hint::Joins, Some(device));
    Ok(OK)
}

pub async fn reveal(
    State(app): Server,
    token: Token,
    Path(id): Path<String>,
    Json(reveal): Json<Reveal>,
) -> Result<Json<Nothing>> {
    let saved = app.signed_in(token, move |db, caller| {
        let (id, join) = open_join(db, caller, &id)?;
        if join.device != caller.device {
            return Err(Fail(StatusCode::FORBIDDEN, "notYours"));
        }
        // Revealing before there is an answer would let the server choose that answer to fit a code.
        if !join.answered {
            return Err(Fail::conflict("notAnswered"));
        }
        if join.revealed {
            return Err(Fail::conflict("revealed"));
        }
        let record = Record::read(&reveal.device).map_err(|_| Fail::bad("record"))?;
        if record.id() != caller.device || join_commit(&reveal.nonce, &reveal.device) != join.commit
        {
            return Err(Fail::bad("commit"));
        }
        db.execute(
            "UPDATE joins SET reveal_nonce = ?2, reveal_device = ?3 WHERE id = ?1",
            params![id.0, reveal.nonce, reveal.device],
        )?;
        Ok(caller.account)
    });
    app.hub.hint(saved.await?, Hint::Joins, None);
    Ok(OK)
}

pub async fn decline(
    State(app): Server,
    token: Token,
    Path(id): Path<String>,
) -> Result<Json<Nothing>> {
    let inside = app.clone();
    let declined = app.signed_in(token, move |db, caller| {
        let (id, join) = open_join(db, caller, &id)?;
        db.execute("UPDATE joins SET declined = 1 WHERE id = ?1", [id.0])?;
        // The new device may also stop asking by itself, and somebody may say no to one that is on the list by now. Neither is an
        // answer about a stranger. Without a key nothing rings, so nothing is kept for it either.
        if inside.bell.is_some()
            && caller.standing == Standing::Active
            && store::standing(db, caller.account, join.device)? == Standing::Pending
        {
            store::note_no(db, caller.account, join.device)?;
        }
        Ok((caller.account, join.device))
    });
    let (account, device) = declined.await?;
    app.hub.hint(account, Hint::Joins, Some(device));
    Ok(OK)
}
