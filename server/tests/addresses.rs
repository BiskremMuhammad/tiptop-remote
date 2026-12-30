//! Apple and Google lead one person to the same account, by their confirmed address. Checked against a key server of our own.
//! The names are too short to exist at Gmail, so these are nobody's addresses.
mod common;
use common::{keys::*, *};
use futures_util::future::join_all;
use jsonwebtoken::{Algorithm, EncodingKey, encode, get_current_timestamp};
use serde_json::{Value, json};
use std::{
    io::Write,
    path::PathBuf,
    sync::{Mutex, Once},
    time::{Duration, Instant},
};
use tiptop_account::*;
use tiptop_server::{AddressKey, Config, ProviderConfig, Store};
use tokio::time::sleep;

const SAM: &str = "sam@gmail.com";
const KEY: [u8; 32] = [0xA7; 32];
const GOOGLE: (&str, &str) = ("google", "g-1");
const APPLE: (&str, &str) = ("apple", "a-1");

/// Everything all servers here have logged.
static LOGGED: Mutex<Vec<u8>> = Mutex::new(vec![]);
struct Logged;
impl Write for Logged {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        LOGGED.lock().unwrap().extend_from_slice(bytes);
        Ok(bytes.len())
    }
    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

/// Our server, with a key of our own as Apple's and Google's.
struct World {
    server: Server,
    key: EncodingKey,
    keys_url: String,
}

impl World {
    async fn start() -> Self {
        static ONCE: Once = Once::new();
        ONCE.call_once(|| tracing_subscriber::fmt().with_writer(|| Logged).init());
        let key = rsa_key();
        let (_, keys_url) = Keys::serve(&[public(&key, Algorithm::RS256, "a")]).await;
        let server = Self::serve(&keys_url, |_| {}).await;
        World {
            server,
            key,
            keys_url,
        }
    }

    async fn serve(keys_url: &str, change: impl FnOnce(&mut Config)) -> Server {
        let ours = |provider: fn(Vec<String>) -> ProviderConfig| ProviderConfig {
            keys_url: keys_url.into(),
            ..provider(vec!["our-app".into()])
        };
        Server::start_with(|config| {
            config.providers = vec![ours(ProviderConfig::google), ours(ProviderConfig::apple)];
            config.loose_limits = true;
            config.address_key = Some(AddressKey(KEY));
            change(config);
        })
        .await
    }

    /// The same database, with other settings.
    async fn again(self, change: impl FnOnce(&mut Config)) -> Self {
        let World {
            server,
            key,
            keys_url,
        } = self;
        let database = server.stop().await;
        Self::with_file(key, keys_url, database, change).await
    }

    async fn with_file(
        key: EncodingKey,
        keys_url: String,
        database: PathBuf,
        change: impl FnOnce(&mut Config),
    ) -> Self {
        let server = Self::serve(&keys_url, |config| {
            config.database = database;
            change(config);
        })
        .await;
        World {
            server,
            key,
            keys_url,
        }
    }

    /// With whatever else the provider says in `more`.
    async fn try_with(&self, app: &mut App, who: (&str, &str), more: Value) -> (u16, Value) {
        self.send(app, who, more, None).await
    }

    /// "Not your account? Start your own", from a device that was led to `not_mine`.
    async fn start_own(&self, app: &mut App, who: (&str, &str), not_mine: Id) -> (u16, Value) {
        let sam = json!({ "email": SAM, "email_verified": true });
        self.send(app, who, sam, Some(not_mine)).await
    }

    async fn send(
        &self,
        app: &mut App,
        who: (&str, &str),
        more: Value,
        instead_of: Option<Id>,
    ) -> (u16, Value) {
        let (provider, subject) = who;
        let nonce = self.server.challenge().await;
        let mut claims = json!({
            "iss": match provider {
                "apple" => "https://appleid.apple.com",
                _ => "https://accounts.google.com",
            },
            "aud": "our-app",
            "sub": subject,
            "exp": get_current_timestamp() + 3600,
            "nonce": base64(nonce),
        });
        for (name, value) in more.as_object().unwrap() {
            claims[name] = value.clone();
        }
        let mut request = app.sign_in_request(HOST, "", &nonce);
        request["provider"] = json!(provider);
        let token = encode(&header(Algorithm::RS256, "a"), &claims, &self.key).unwrap();
        request["idToken"] = json!(token);
        if let Some(account) = instead_of {
            request["insteadOf"] = json!(account);
        }
        let sent = self.server.send("POST", "signin", "", Some(request));
        let (status, answer) = sent.await;
        if status == OK {
            app.token = answer["token"].as_str().unwrap().into();
            app.state = answer["state"].as_str().unwrap().into();
            app.log = AccountLog::new(answer["account"].as_str().unwrap().parse().unwrap());
        }
        (status, answer)
    }

    /// Returns the state.
    async fn sign_in(&self, app: &mut App, who: (&str, &str), address: &str) -> String {
        let more = json!({ "email": address, "email_verified": true });
        let (status, answer) = self.try_with(app, who, more).await;
        assert_eq!(status, OK, "{answer}");
        app.state.clone()
    }

    /// Starts an account. Returns its device and the recovery code.
    async fn account(&self, who: (&str, &str), address: &str) -> (App, RecoveryCode) {
        let mut app = new();
        assert_eq!(self.sign_in(&mut app, who, address).await, "new");
        let code = self.start_list(&mut app).await;
        (app, code)
    }

    async fn start_list(&self, app: &mut App) -> RecoveryCode {
        let code = RecoveryCode::new(&random());
        let record = app.record.clone();
        let start = Change::Start {
            record: &record,
            recovery_key: &code.key().public(),
        };
        app.change(&self.server, start).await;
        app.state = "active".into();
        code
    }

    async fn take_off(&self, by: &App, provider: &str, key: &Pair) -> (u16, Value) {
        let nonce = self.server.challenge().await;
        let message = take_off_message(HOST, &nonce, by.log.account(), provider);
        let request = json!({ "nonce": base64(nonce), "signature": base64(key.sign(&message)) });
        let path = format!("signins/{provider}");
        let sent = self.server.send("DELETE", &path, &by.token, Some(request));
        sent.await
    }

    async fn say_yes(&self, owner: &mut App, new: &App) {
        let record = new.record.clone();
        let yes = Change::Add { record: &record };
        owner.change(&self.server, yes).await;
    }

    async fn recover(&self, app: &App, code: &RecoveryCode) -> (u16, Value) {
        let (_, head) = app.get(&self.server, "head").await;
        let body = write_recover(
            app.log.account(),
            head["sequence"].as_u64().unwrap(),
            &bytes(&head["previous"]),
            &app.record,
            &RecoveryCode::new(&random()).key().public(),
            0,
        );
        let entry = json!(Entry {
            signature: code.key().sign(&entry_message(&body)),
            signer: code.key().public(),
            body
        });
        app.post(&self.server, "entries", entry).await
    }

    fn count(&self, what: &str) -> i64 {
        let db = rusqlite::Connection::open(&self.server.database).unwrap();
        let count = format!("SELECT count(*) FROM {what}");
        db.query_row(&count, [], |row| row.get(0)).unwrap()
    }

    /// Accounts with a noted address, and sign-ins that were joined.
    fn noted_and_joined(&self) -> (i64, i64) {
        let noted = self.count("accounts WHERE address IS NOT NULL");
        (noted, self.count("sign_ins"))
    }
}

fn new() -> App {
    App::new("Mac", Platform::Mac)
}

fn is_same(one: &App, other: &App) -> bool {
    one.log.account() == other.log.account()
}

// MARK: Joining

#[tokio::test]
async fn the_other_sign_in_waits_at_the_account_and_belongs_to_it_after_a_yes() {
    for (first, second) in [(GOOGLE, APPLE), (APPLE, GOOGLE)] {
        let world = World::start().await;
        let (mut mac, _) = world.account(first, "S.am@Gmail.com").await;
        assert_eq!(world.noted_and_joined(), (1, 0));

        let mut phone = new();
        assert_eq!(world.sign_in(&mut phone, second, SAM).await, "pending");
        assert!(is_same(&mac, &phone));
        assert_eq!(world.noted_and_joined(), (1, 0), "nothing before the yes");
        world.say_yes(&mut mac, &phone).await;
        assert_eq!(world.noted_and_joined(), (1, 1));
        let twice = "devices WHERE subject IS NOT NULL OR address IS NOT NULL";
        assert_eq!(world.count(twice), 0, "nothing is kept twice");

        // From now on the address doesn't matter.
        let mut later = new();
        let state = world.sign_in(&mut later, second, "kim@example.com").await;
        assert_eq!(state, "pending");
        assert!(is_same(&mac, &later));
    }
}

#[tokio::test]
async fn whoever_waits_by_address_sees_and_changes_nothing() {
    let world = World::start().await;
    let server = &world.server;
    let (mac, _) = world.account(GOOGLE, SAM).await;
    let (mut own, mut other) = (new(), new());
    world.sign_in(&mut own, APPLE, SAM).await;
    world.sign_in(&mut other, GOOGLE, SAM).await;
    let not_on_list = (403, json!({ "error": "notOnList" }));
    for path in ["entries", "devices", "profile"] {
        assert_eq!(own.get(server, path).await, not_on_list, "{path}");
    }
    let profile = json!({ "version": 1, "body": base64("mine") });
    let saved = server.send("PUT", "profile", &own.token, Some(profile));
    assert_eq!(saved.await, not_on_list);
    let nonce = server.challenge().await;
    let message = delete_message(HOST, &nonce, mac.log.account());
    let request = json!({ "nonce": base64(nonce), "signature": base64(own.viewer.sign(&message)) });
    let deleted = server.send("DELETE", "account", &own.token, Some(request));
    assert_eq!(deleted.await, not_on_list);

    let theirs = other.ask_to_join(server, &random()).await;
    let mine = own.ask_to_join(server, &random()).await;
    let (_, seen) = own.get(server, "joins").await;
    let seen = seen["joins"].as_array().unwrap();
    assert_eq!(seen.len(), 1);
    assert_eq!(seen[0]["id"], json!(mine));
    assert_eq!(own.join(server, &theirs).await, Value::Null);

    // It adds itself to the list, which it somehow got.
    own.log = mac.log.clone();
    let record = own.record.clone();
    let entry = json!(own.entry(Change::Add { record: &record }));
    assert_ne!(own.post(server, "entries", entry).await.0, OK);
    assert_eq!(world.count("members"), 1);
    assert_eq!(world.noted_and_joined(), (1, 0));
}

#[tokio::test]
async fn the_recovery_code_joins_it_too_even_after_a_no() {
    for was_declined in [false, true] {
        let world = World::start().await;
        let (mac, code) = world.account(GOOGLE, SAM).await;
        let mut phone = new();
        world.sign_in(&mut phone, APPLE, SAM).await;
        if was_declined {
            let join = phone.ask_to_join(&world.server, &random()).await;
            let path = format!("joins/{join}/decline");
            assert_eq!(mac.post(&world.server, &path, json!({})).await.0, OK);
            assert_eq!(world.noted_and_joined(), (1, 0));
        }
        assert_eq!(world.recover(&phone, &code).await, (OK, json!({})));
        assert_eq!(world.noted_and_joined(), (1, 1));
        let mut later = new();
        world.sign_in(&mut later, APPLE, "").await;
        assert!(is_same(&phone, &later));
    }
}

#[tokio::test]
async fn without_a_yes_nothing_belongs_to_the_account() {
    let world = World::start().await;
    let (mut mac, _) = world.account(GOOGLE, "").await;
    let server = &world.server;

    // They come with the known sign-in, and their address must not count for the account before the yes.
    let mut declined = new();
    world.sign_in(&mut declined, GOOGLE, SAM).await;
    let join = declined.ask_to_join(server, &random()).await;
    let path = format!("joins/{join}/decline");
    assert_eq!(mac.post(server, &path, json!({})).await.0, OK);
    // A request that ran out.
    let mut late = new();
    world.sign_in(&mut late, GOOGLE, SAM).await;
    late.ask_to_join(server, &random()).await;
    server.sql("UPDATE joins SET expires = 1");
    // A yes that the server refuses.
    let mut refused = new();
    world.sign_in(&mut refused, GOOGLE, SAM).await;
    let record = refused.record.clone();
    let mut entry = mac.entry(Change::Add { record: &record });
    entry.signature = [1; 64];
    assert_ne!(mac.post(server, "entries", json!(entry)).await.0, OK);
    assert_eq!(world.noted_and_joined(), (0, 0));

    // None of them counts as noted: somebody with that address gets an account of their own, and it is noted there.
    world.account(APPLE, SAM).await;
    assert_eq!(world.noted_and_joined(), (1, 0));
    assert_eq!(world.count("accounts"), 2);
    // So a yes here notes it nowhere else, and nobody sees an error.
    world.say_yes(&mut mac, &refused).await;
    assert_eq!(world.noted_and_joined(), (1, 0));

    // Forgotten after 30 days.
    server.sql("UPDATE devices SET seen = 1");
    let world = world.again(|_| {}).await;
    let waiting = "devices WHERE subject IS NOT NULL";
    for _ in 0..200 {
        if world.count(waiting) == 0 {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    assert_eq!(world.count(waiting), 0);
    assert_eq!(world.count("devices"), 3, "those on a list stay");
}

/// Two people with one address at one provider: somebody is up to something, or a promise of theirs didn't hold.
#[tokio::test]
async fn a_second_person_of_the_same_provider_is_never_joined() {
    let world = World::start().await;
    let (mut mac, _) = world.account(GOOGLE, SAM).await;
    let mut other = new();
    let state = world.sign_in(&mut other, ("google", "g-2"), SAM).await;
    assert_eq!(state, "new");
    assert!(!is_same(&mac, &other));

    // Two Apple ids wait at the same time, and both get a yes. The second one's device is in, but not its sign-in.
    let (mut one, mut two) = (new(), new());
    for (app, subject) in [(&mut one, "a-1"), (&mut two, "a-2")] {
        let state = world.sign_in(app, ("apple", subject), SAM).await;
        assert_eq!(state, "pending");
    }
    world.say_yes(&mut mac, &one).await;
    world.say_yes(&mut mac, &two).await;
    assert_eq!(world.noted_and_joined(), (1, 1));
    assert_eq!(two.get(&world.server, "devices").await.0, OK);

    // Next time each gets a proper answer: the second one an account of its own.
    let (mut first, mut second) = (new(), new());
    assert_eq!(world.sign_in(&mut first, APPLE, SAM).await, "pending");
    assert!(is_same(&mac, &first));
    let state = world.sign_in(&mut second, ("apple", "a-2"), SAM).await;
    assert_eq!(state, "new");
    assert!(!is_same(&mac, &second));
}

#[tokio::test]
async fn a_sign_in_that_got_its_own_account_while_it_waited_stays_there() {
    let world = World::start().await;
    let (mut mac, _) = world.account(GOOGLE, SAM).await;
    let mut waiting = new();
    assert_eq!(world.sign_in(&mut waiting, APPLE, SAM).await, "pending");
    // On another device without its address, so it led nowhere.
    let (own, _) = world.account(APPLE, "").await;
    world.say_yes(&mut mac, &waiting).await;
    assert_eq!(world.noted_and_joined(), (1, 0));
    assert_eq!(waiting.get(&world.server, "devices").await.0, OK);
    let mut later = new();
    assert_eq!(world.sign_in(&mut later, APPLE, SAM).await, "pending");
    assert!(is_same(&own, &later) && !is_same(&mac, &later));
}

/// The yes at one account comes when the device already waits at another. What it brought there stays there.
#[tokio::test]
async fn a_yes_joins_nothing_of_a_device_that_waits_elsewhere_by_now() {
    let world = World::start().await;
    let (mut mac, _) = world.account(GOOGLE, SAM).await;
    let mut phone = new();
    assert_eq!(world.sign_in(&mut phone, APPLE, SAM).await, "pending");
    let other = ("google", "g-9");
    assert_eq!(world.sign_in(&mut phone, other, "").await, "new");
    assert!(!is_same(&mac, &phone));
    world.say_yes(&mut mac, &phone).await;
    assert_eq!(world.count("members"), 2, "the yes itself counts");
    assert_eq!(world.noted_and_joined(), (1, 0));
    assert_eq!(world.count("devices WHERE subject = 'g-9'"), 1);
}

// MARK: Starting an own account, and taking a sign-in off

fn refused(code: &str) -> (u16, Value) {
    (403, json!({ "error": code }))
}

/// Somebody made the first account with an Apple id on Sam's address, and said yes to Sam's device there.
/// Whether Sam said no or nothing, Sam's Google starts an account of its own and stays there.
#[tokio::test]
async fn whoever_was_kept_at_another_account_starts_their_own() {
    for says_no in [true, false] {
        let world = World::start().await;
        let server = &world.server;
        let (mut other, _) = world.account(APPLE, SAM).await;
        let theirs = other.log.account();
        let mut phone = new();
        assert_eq!(world.sign_in(&mut phone, GOOGLE, SAM).await, "pending");
        assert!(is_same(&other, &phone));
        let (answer, mine) = (random(), random());
        let join = phone.ask_to_join(server, &mine).await;
        assert_eq!(other.answer(server, &join, &answer).await.0, OK);
        assert_eq!(phone.reveal(server, &join, &mine).await.0, OK);
        if says_no {
            let path = format!("joins/{join}/decline");
            assert_eq!(phone.post(server, &path, json!({})).await.0, OK);
        }
        world.say_yes(&mut other, &phone).await;
        assert_eq!(world.noted_and_joined(), (1, 1));
        let mut tablet = new();
        assert_eq!(world.sign_in(&mut tablet, GOOGLE, SAM).await, "pending");
        assert!(is_same(&other, &tablet));

        // The phone is on that list now, so it can't, and nothing changes. The tablet isn't.
        let answer = world.start_own(&mut phone, GOOGLE, theirs).await;
        assert_eq!(answer, refused("onList"));
        assert_eq!(phone.get(server, "devices").await.0, OK);
        let id = phone.id();
        other.change(server, Change::Remove { device: id }).await;
        assert_eq!(world.sign_in(&mut new(), GOOGLE, "").await, "pending");
        assert_eq!(world.noted_and_joined(), (1, 1));

        let list = other.get(server, "entries").await;
        let (status, answer) = world.start_own(&mut tablet, GOOGLE, theirs).await;
        assert_eq!((status, &answer["state"]), (OK, &json!("new")), "{answer}");
        assert!(!is_same(&other, &tablet));
        assert_eq!(world.noted_and_joined(), (1, 0));
        let at_theirs = format!("devices WHERE account = x'{theirs}' AND subject IS NOT NULL");
        assert_eq!(world.count(&at_theirs), 0, "none of Sam's waits there");
        world.start_list(&mut tablet).await;
        assert_eq!(
            world.noted_and_joined(),
            (1, 0),
            "no address at the new one"
        );

        // From now on it stays there, with the address too, and whatever the other account does.
        world.say_yes(&mut other, &phone).await;
        let phone_id = phone.id();
        other
            .change(server, Change::Remove { device: phone_id })
            .await;
        for address in [SAM, ""] {
            let mut later = new();
            assert_eq!(world.sign_in(&mut later, GOOGLE, address).await, "pending");
            assert!(is_same(&tablet, &later));
        }
        assert_eq!(world.sign_in(&mut phone, GOOGLE, SAM).await, "pending");
        assert!(is_same(&tablet, &phone));
        world.say_yes(&mut tablet, &phone).await;
        assert_eq!(world.noted_and_joined(), (1, 0));
        let (_, all) = other.get(server, "entries").await;
        let before = list.1["entries"].as_array().unwrap();
        assert_eq!(
            all["entries"].as_array().unwrap()[..before.len()],
            before[..]
        );
        assert_eq!(world.sign_in(&mut new(), APPLE, SAM).await, "pending");
    }
}

/// The app does this when it finds itself on a list that its owner didn't agree to: it takes itself off, and goes on with
/// new keys, because that account can add the old ones again.
#[tokio::test]
async fn a_device_on_the_list_starts_its_own_with_new_keys() {
    let world = World::start().await;
    let server = &world.server;
    let (mut other, _) = world.account(APPLE, SAM).await;
    let theirs = other.log.account();
    let mut phone = new();
    world.sign_in(&mut phone, GOOGLE, SAM).await;
    world.say_yes(&mut other, &phone).await;
    phone.read(server).await;
    let mut entry = phone.entry(Change::Remove { device: phone.id() });
    entry.signature = phone.key.sign(&entry_message(&entry.body));
    entry.signer = phone.key.public();
    assert_eq!(phone.post(server, "entries", json!(entry)).await.0, OK);
    world.say_yes(&mut other, &phone).await;
    let answer = world.start_own(&mut phone, GOOGLE, theirs).await;
    assert_eq!(answer, refused("onList"));

    let mut phone = new();
    let (status, answer) = world.start_own(&mut phone, GOOGLE, theirs).await;
    assert_eq!((status, &answer["state"]), (OK, &json!("new")), "{answer}");
    world.start_list(&mut phone).await;
    assert_eq!(world.noted_and_joined(), (1, 0));
}

/// It was led there by its address only, and nobody has said anything yet.
#[tokio::test]
async fn whoever_only_waits_by_address_starts_their_own() {
    let world = World::start().await;
    let server = &world.server;
    let (mut other, _) = world.account(APPLE, SAM).await;
    let theirs = other.log.account();
    let list = other.get(server, "entries").await;
    let mut phone = new();
    let sam = json!({ "email": SAM, "email_verified": true });
    let (_, answer) = world.try_with(&mut phone, GOOGLE, sam).await;
    assert_eq!(answer["canStartOwn"], json!(true));
    phone.ask_to_join(server, &random()).await;
    let mut socket = phone.live(server).await;

    let (_, answer) = world.start_own(&mut phone, GOOGLE, theirs).await;
    assert_eq!(answer["state"], json!("new"), "{answer}");
    assert_eq!(answer["canStartOwn"], Value::Null);
    assert_eq!(socket.closed().await.1, 1008);
    assert_eq!(world.count("joins"), 0);
    let mine = phone.log.account();
    // An answer that got lost: asking again leads to the same new account.
    let (_, answer) = world.start_own(&mut phone, GOOGLE, theirs).await;
    assert_eq!(answer["account"], json!(mine));
    world.start_list(&mut phone).await;
    let (status, answer) = world.start_own(&mut new(), GOOGLE, theirs).await;
    assert_eq!((status, &answer["state"]), (OK, &json!("pending")));
    assert_eq!(answer["account"], json!(mine));
    assert_eq!(world.count("accounts"), 2);

    // A yes that comes too late changes only their list.
    assert_eq!(other.get(server, "entries").await, list);
    world.say_yes(&mut other, &phone).await;
    assert_eq!(world.noted_and_joined(), (1, 0));
    let mut later = new();
    world.sign_in(&mut later, GOOGLE, SAM).await;
    assert_eq!(later.log.account(), mine);
}

/// What the apps can try against `make server`.
#[cfg(debug_assertions)]
#[tokio::test]
async fn the_test_providers_have_addresses_too() {
    let server = Server::start_with(|config| config.address_key = Some(AddressKey(KEY))).await;
    let sign_in = async |app: &mut App, provider: &str, email: &str, not_mine: Option<Id>| {
        let nonce = server.challenge().await;
        let mut request = app.sign_in_request(HOST, "", &nonce);
        let token =
            json!({ "sub": "sam", "nonce": base64(nonce), "email": email, "email_verified": true });
        request["provider"] = json!(provider);
        request["idToken"] = json!(token.to_string());
        request["insteadOf"] = json!(not_mine);
        let (status, answer) = server.send("POST", "signin", "", Some(request)).await;
        assert_eq!(status, OK, "{answer}");
        app.token = answer["token"].as_str().unwrap().into();
        app.state = answer["state"].as_str().unwrap().into();
        app.log = AccountLog::new(answer["account"].as_str().unwrap().parse().unwrap());
        app.state.clone()
    };
    let mut mac = new();
    assert_eq!(sign_in(&mut mac, "test", SAM, None).await, "new");
    let record = mac.record.clone();
    let start = Change::Start {
        record: &record,
        recovery_key: &RecoveryCode::new(&random()).key().public(),
    };
    mac.change(&server, start).await;
    let mut phone = new();
    assert_eq!(sign_in(&mut phone, "test2", SAM, None).await, "pending");
    assert!(is_same(&mac, &phone));
    let theirs = Some(mac.log.account());
    assert_eq!(sign_in(&mut phone, "test2", SAM, theirs).await, "new");
    assert!(!is_same(&mac, &phone));
}

#[tokio::test]
async fn the_sign_in_that_made_an_account_cant_leave_it() {
    let world = World::start().await;
    let (mut mac, _) = world.account(GOOGLE, SAM).await;
    let home = mac.log.account();
    let mut phone = new();
    let sam = json!({ "email": SAM, "email_verified": true });
    let (_, answer) = world.try_with(&mut phone, GOOGLE, sam).await;
    assert_eq!(answer["canStartOwn"], Value::Null);
    for app in [&mut phone, &mut mac, &mut new()] {
        let answer = world.start_own(app, GOOGLE, home).await;
        assert_eq!(answer, refused("madeAccount"));
    }
    assert_eq!(phone.get(&world.server, "head").await.0, OK);
    assert_eq!(mac.get(&world.server, "devices").await.0, OK);
    assert_eq!((world.count("accounts"), world.count("devices")), (1, 2));
    assert_eq!(world.noted_and_joined(), (1, 0));
}

#[tokio::test]
async fn without_new_accounts_nobody_starts_their_own_and_nothing_changes() {
    let world = World::start().await;
    let (mut mac, _) = world.account(APPLE, SAM).await;
    let home = mac.log.account();
    let mut phone = new();
    world.sign_in(&mut phone, GOOGLE, SAM).await;
    world.say_yes(&mut mac, &phone).await;
    let world = world.again(|config| config.new_accounts = false).await;
    let mut waiting = new();
    let sam = json!({ "email": SAM, "email_verified": true });
    let (_, answer) = world.try_with(&mut waiting, GOOGLE, sam).await;
    assert_eq!(answer["canStartOwn"], Value::Null);
    // Also from the device on the list: it must not leave the list for nothing.
    for app in [&mut waiting, &mut phone] {
        let answer = world.start_own(app, GOOGLE, home).await;
        assert_eq!(answer, refused("noNewAccounts"));
        assert_eq!(app.get(&world.server, "head").await.0, OK);
    }
    assert_eq!((world.count("accounts"), world.count("devices")), (1, 3));
    assert_eq!(world.noted_and_joined(), (1, 1));
}

#[tokio::test]
async fn a_device_on_the_list_takes_a_joined_sign_in_off() {
    let world = World::start().await;
    let server = &world.server;
    let (mut mac, _) = world.account(GOOGLE, SAM).await;
    let mut phone = new();
    world.sign_in(&mut phone, APPLE, SAM).await;
    world.say_yes(&mut mac, &phone).await;
    let mut waiting = new();
    assert_eq!(world.sign_in(&mut waiting, APPLE, "").await, "pending");
    let both = json!({ "signIns": [
        { "provider": "google", "made": true },
        { "provider": "apple", "made": false },
    ] });
    assert_eq!(mac.get(server, "signins").await, (OK, both.clone()));

    // Not by a device that waits, not without the owner, and not the one that made the account.
    assert_eq!(waiting.get(server, "signins").await, refused("notOnList"));
    let answer = world.take_off(&waiting, "apple", &waiting.viewer).await;
    assert_eq!(answer, refused("notOnList"));
    let wrong = (400, json!({ "error": "signature" }));
    assert_eq!(world.take_off(&mac, "apple", &mac.key).await, wrong);
    let answer = world.take_off(&mac, "google", &mac.viewer).await;
    assert_eq!(answer, refused("madeAccount"));
    let none = (404, json!({ "error": "noSignIn" }));
    assert_eq!(world.take_off(&mac, "test", &mac.viewer).await, none);
    assert_eq!(mac.get(server, "signins").await, (OK, both));

    let list = mac.get(server, "entries").await;
    let answer = world.take_off(&mac, "apple", &mac.viewer).await;
    assert_eq!(answer, (OK, json!({})));
    assert_eq!(world.noted_and_joined(), (1, 0));
    assert_eq!(mac.get(server, "entries").await, list);
    assert_eq!(phone.get(server, "devices").await.0, OK, "it stays");
    assert_eq!(waiting.get(server, "head").await.0, 401);
    assert_eq!(world.take_off(&mac, "apple", &mac.viewer).await, none);

    // With the address it waits again, as the first time. Without it, it leads nowhere here.
    assert_eq!(world.sign_in(&mut waiting, APPLE, SAM).await, "pending");
    assert!(is_same(&mac, &waiting));
    assert_eq!(world.sign_in(&mut waiting, APPLE, "").await, "new");
}

/// Nobody ever signed `start` there, so nothing keeps it.
#[tokio::test]
async fn an_empty_account_goes_with_its_last_device() {
    let world = World::start().await;
    let (mut mac, _) = world.account(GOOGLE, SAM).await;
    let mut phone = new();
    world.sign_in(&mut phone, APPLE, SAM).await;
    world.say_yes(&mut mac, &phone).await;
    let answer = world.take_off(&mac, "apple", &mac.viewer).await;
    assert_eq!(answer, (OK, json!({})));
    // The phone is still on the list, but this way leads elsewhere now. The other way it is back at once.
    assert_eq!(world.sign_in(&mut phone, APPLE, "").await, "new");
    assert!(!is_same(&mac, &phone));
    assert_eq!(world.count("accounts"), 2);
    assert_eq!(world.sign_in(&mut phone, GOOGLE, "").await, "active");
    assert!(is_same(&mac, &phone));

    let world = world.again(|_| {}).await;
    for _ in 0..200 {
        if world.count("accounts") == 1 {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    assert_eq!(world.count("accounts"), 1);
    // As if it had never been there.
    let mut later = new();
    assert_eq!(world.sign_in(&mut later, APPLE, SAM).await, "pending");
    assert!(is_same(&mac, &later));
}

// MARK: More than one account

#[tokio::test]
async fn two_first_sign_ins_at_once_leave_the_address_at_one() {
    for _ in 0..10 {
        let world = World::start().await;
        let (mut one, mut two) = (new(), new());
        let both = tokio::join!(
            world.sign_in(&mut one, GOOGLE, SAM),
            world.sign_in(&mut two, APPLE, SAM)
        );
        assert_eq!(both, ("new".into(), "new".into()));
        assert!(!is_same(&one, &two), "neither has a list yet");
        let start = async |app: &mut App| {
            let record = app.record.clone();
            let recovery_key = RecoveryCode::new(&random()).key().public();
            let start = Change::Start {
                record: &record,
                recovery_key: &recovery_key,
            };
            app.change(&world.server, start).await;
        };
        tokio::join!(start(&mut one), start(&mut two));
        assert_eq!(world.count("accounts"), 2);
        assert_eq!(world.count("members"), 2);
        assert_eq!(world.noted_and_joined(), (1, 0));
        // They stay two, whoever signs in later.
        for (who, home) in [(GOOGLE, &one), (APPLE, &two)] {
            let mut later = new();
            assert_eq!(world.sign_in(&mut later, who, SAM).await, "pending");
            assert!(is_same(&later, home));
        }
    }
}

#[tokio::test]
async fn a_noted_address_is_never_replaced() {
    let world = World::start().await;
    let (mut mac, _) = world.account(GOOGLE, SAM).await;
    let mut phone = new();
    world.sign_in(&mut phone, GOOGLE, "kim@gmail.com").await;
    world.say_yes(&mut mac, &phone).await;
    let mut kim = new();
    let state = world.sign_in(&mut kim, APPLE, "kim@gmail.com").await;
    assert_eq!(state, "new");
    let state = world.sign_in(&mut new(), ("apple", "a-2"), SAM).await;
    assert_eq!(state, "pending");
}

/// Made before addresses counted. The next yes notes it.
#[tokio::test]
async fn an_account_without_an_address_gets_one_with_the_next_yes() {
    let world = World::start().await;
    let (mut mac, _) = world.account(GOOGLE, "").await;
    let mut phone = new();
    world.sign_in(&mut phone, GOOGLE, SAM).await;
    assert_eq!(world.noted_and_joined(), (0, 0));
    world.say_yes(&mut mac, &phone).await;
    assert_eq!(world.noted_and_joined(), (1, 0));
    // A device on the list notes nothing by signing in.
    world.server.sql("UPDATE accounts SET address = NULL");
    assert_eq!(world.sign_in(&mut phone, GOOGLE, SAM).await, "active");
    assert_eq!(world.noted_and_joined(), (0, 0));
    assert_eq!(world.count("devices WHERE subject IS NOT NULL"), 0);
}

#[tokio::test]
async fn devices_by_address_push_out_only_each_other() {
    let world = World::start().await;
    let server = &world.server;
    world.account(GOOGLE, SAM).await;
    let mut known = vec![];
    for _ in 0..16 {
        let mut app = new();
        world.sign_in(&mut app, GOOGLE, SAM).await;
        known.push(app);
    }
    // Older than all that come by address, so without places of their own these would go first.
    server.sql("UPDATE devices SET seen = seen - 1000000");
    let mut by_address = vec![];
    for number in 0..5 {
        server.sql("UPDATE devices SET seen = seen - 1000 WHERE subject LIKE 'a-%'");
        let (mut app, subject) = (new(), format!("a-{number}"));
        let state = world.sign_in(&mut app, ("apple", &subject), SAM).await;
        assert_eq!(state, "pending");
        by_address.push(app);
    }
    for app in known.iter().chain(&by_address[1..]) {
        assert_eq!(app.get(server, "head").await.0, OK);
    }
    assert_eq!(by_address[0].get(server, "head").await.0, 401);
    // And the other way round.
    server.sql("UPDATE devices SET seen = 2000000000000 WHERE subject LIKE 'g-%'");
    world.sign_in(&mut new(), GOOGLE, SAM).await;
    for app in &by_address[1..] {
        assert_eq!(app.get(server, "head").await.0, OK);
    }
    assert_eq!(world.count("devices"), 1 + 16 + 4);
}

/// Devices that wait at Sam's account: so many with its own sign-in, and so many by address.
async fn waiting(world: &World, own: usize, by_address: usize) -> Vec<App> {
    let mut waiting = vec![];
    for number in 0..own + by_address {
        let subject = format!("a-{number}");
        let who = if number < own {
            GOOGLE
        } else {
            ("apple", &*subject)
        };
        let mut app = new();
        assert_eq!(world.sign_in(&mut app, who, SAM).await, "pending");
        waiting.push(app);
    }
    waiting
}

/// Connects them all at once. Returns those that got in, and those that shall try again later.
async fn connect<'a>(server: &Server, apps: &'a [App]) -> (Vec<(&'a App, Socket)>, Vec<&'a App>) {
    let (mut inside, mut outside) = (vec![], vec![]);
    let all = join_all(apps.iter().map(|app| app.try_live(server))).await;
    for (app, live) in apps.iter().zip(all) {
        match live {
            Ok(live) => inside.push((app, live)),
            Err(code) => {
                assert_eq!(code, 1013);
                outside.push(app);
            }
        }
    }
    (inside, outside)
}

/// Whoever may wait is also connected, whatever the others do.
#[tokio::test(flavor = "multi_thread")]
async fn waiting_devices_of_each_kind_have_their_own_live_places() {
    for (own, by_address) in [(16, 1), (12, 4), (16, 4)] {
        let world = World::start().await;
        world.account(GOOGLE, SAM).await;
        let apps = waiting(&world, own, by_address).await;
        let (inside, outside) = connect(&world.server, &apps).await;
        assert_eq!((inside.len(), outside.len()), (own + by_address, 0));
        // And then the owner's new phone. When all places are taken, the one unseen for longest makes room.
        let mut phone = new();
        world.sign_in(&mut phone, GOOGLE, SAM).await;
        phone.live(&world.server).await;
    }
}

/// More than that can only be there when a sign-in changed its kind meanwhile.
#[tokio::test(flavor = "multi_thread")]
async fn only_so_many_waiting_devices_of_each_kind_are_connected() {
    for (provider, subject, most) in [("google", "g-1", 16), ("apple", "a-9", 4)] {
        let world = World::start().await;
        let server = &world.server;
        let (mac, _) = world.account(GOOGLE, SAM).await;
        let apps = waiting(&world, 16, 4).await;
        server.sql(&format!(
            "UPDATE devices SET provider = '{provider}', subject = '{subject}' WHERE subject IS NOT NULL"
        ));
        let (mut inside, outside) = connect(server, &apps).await;
        assert_eq!((inside.len(), outside.len()), (most, 20 - most));
        let refused = async |app: &App| app.try_live(server).await.err() == Some(1013);
        assert!(refused(outside[0]).await);

        // The owner's own computer always gets in, and whoever is inside may connect anew.
        let _mac_live = mac.live(server).await;
        let (app, mut older) = inside.pop().unwrap();
        let newer = app.live(server).await;
        assert_eq!(older.closed().await.1, 1000);
        assert!(refused(outside[0]).await);

        // One leaves, and there is room for one.
        drop(newer);
        let end = Instant::now() + Duration::from_secs(10);
        let _live = loop {
            match outside[0].try_live(server).await {
                Ok(live) => break live,
                Err(code) => assert_eq!(code, 1013),
            }
            assert!(Instant::now() < end, "there never was room again");
            sleep(Duration::from_millis(10)).await;
        };
        assert!(refused(outside[1]).await);
    }
}

#[tokio::test]
async fn without_new_accounts_a_match_waits_and_a_refusal_changes_nothing() {
    let world = World::start().await;
    let (mut mac, _) = world.account(GOOGLE, SAM).await;
    let world = world.again(|config| config.new_accounts = false).await;
    let refused = (403, json!({ "error": "noNewAccounts" }));
    let kim = json!({ "email": "kim@gmail.com", "email_verified": true });
    let mut stranger = new();
    let answer = world.try_with(&mut stranger, ("apple", "a-9"), kim.clone());
    assert_eq!(answer.await, refused);
    let mut waiting = new();
    assert_eq!(world.sign_in(&mut waiting, APPLE, SAM).await, "pending");
    // The same from the device on the list, and from the one that waits. Both stay where they are.
    for app in [&mut mac, &mut waiting] {
        let answer = world.try_with(app, ("apple", "a-9"), kim.clone()).await;
        assert_eq!(answer, refused);
        assert_eq!(app.get(&world.server, "head").await.0, OK);
    }
    assert_eq!(world.count("devices"), 2);
    assert_eq!(world.count("accounts"), 1);
    world.say_yes(&mut mac, &waiting).await;
    assert_eq!(world.noted_and_joined(), (1, 1));

    // Whoever deletes the account can't start again here, but can where new ones are taken, with the same address.
    mac.delete_account(&world.server).await;
    for what in ["accounts", "sign_ins", "devices"] {
        assert_eq!(world.count(what), 0, "{what}");
    }
    let sam = json!({ "email": SAM, "email_verified": true });
    let answer = world.try_with(&mut new(), APPLE, sam).await;
    assert_eq!(answer, refused);
    let world = world.again(|_| {}).await;
    world.account(APPLE, SAM).await;
    assert_eq!(world.noted_and_joined(), (1, 0));
}

#[tokio::test]
async fn opening_and_closing_changes_nothing_for_a_match() {
    for (first, second) in [(GOOGLE, APPLE), (APPLE, GOOGLE)] {
        let mut world = World::start().await;
        let (mut mac, _) = world.account(first, SAM).await;
        let sam = json!({ "email": SAM, "email_verified": true });
        let refused = (403, json!({ "error": "noNewAccounts" }));
        let mut phone = new();
        for (is_open, stranger) in [(true, "1"), (false, "2"), (true, "3")] {
            world = world.again(|config| config.new_accounts = is_open).await;
            phone = new();
            let (status, answer) = world.try_with(&mut phone, second, sam.clone()).await;
            assert_eq!((status, &answer["state"]), (OK, &json!("pending")));
            assert!(is_same(&mac, &phone));
            assert_eq!(answer["canStartOwn"] == json!(true), is_open, "{answer}");
            assert_eq!(world.noted_and_joined(), (1, 0), "nothing before the yes");

            let mut other = new();
            let answer = world
                .try_with(&mut other, (second.0, stranger), json!({}))
                .await;
            if is_open {
                assert_eq!((answer.0, &answer.1["state"]), (OK, &json!("new")));
            } else {
                assert_eq!(answer, refused);
            }
        }
        world.say_yes(&mut mac, &phone).await;
        // What was joined stays joined, also without the address. Only the one that made the account can't leave.
        for is_open in [false, true] {
            world = world.again(|config| config.new_accounts = is_open).await;
            assert_eq!(world.noted_and_joined(), (1, 1));
            assert_eq!(phone.get(&world.server, "devices").await.0, OK);
            for (who, may_leave) in [(first, false), (second, is_open)] {
                let mut later = new();
                let (_, answer) = world.try_with(&mut later, who, json!({})).await;
                assert_eq!(answer["state"], json!("pending"));
                assert!(is_same(&mac, &later));
                assert_eq!(answer["canStartOwn"] == json!(true), may_leave, "{answer}");
            }
        }
    }
}

// MARK: Addresses that don't count, and the key

#[tokio::test]
async fn an_odd_address_never_keeps_anybody_from_signing_in() {
    let world = World::start().await;
    let (mac, _) = world.account(("google", "owner"), SAM).await;
    let odd = [
        ("email_verified", json!(false)),
        ("email_verified", json!("false")),
        ("email_verified", json!(1)),
        ("email_verified", json!([true])),
        ("email_verified", Value::Null),
        ("is_private_email", json!(true)),
        ("is_private_email", json!("true")),
        ("is_private_email", json!({ "odd": 1 })),
        ("email", json!("sam@privaterelay.appleid.com")),
        ("email", json!("sam@private.icloud.com")),
        ("email", json!("sam@example.com")),
        ("email", json!("sam@gmail.com.example.com")),
        ("email", json!("sam@gmail.com@gmail.com")),
        ("email", json!("s\u{430}m@gmail.com")),
        ("email", json!(7)),
        ("email", json!([SAM])),
        ("email", Value::Null),
    ];
    for (number, (name, value)) in odd.into_iter().enumerate() {
        let mut claims = json!({ "email": SAM, "email_verified": true, "hd": "example.com" });
        claims[name] = value;
        for provider in ["apple", "google"] {
            let (mut app, subject) = (new(), format!("{provider}-{number}"));
            let who = (provider, subject.as_str());
            let (status, answer) = world.try_with(&mut app, who, claims.clone()).await;
            let state = answer["state"].as_str();
            assert_eq!((status, state), (OK, Some("new")), "{provider}: {claims}");
        }
    }
    // Apple may send them as text.
    let mut app = new();
    let text = json!({ "email": SAM, "email_verified": "true", "is_private_email": "false" });
    world.try_with(&mut app, APPLE, text).await;
    assert!(is_same(&mac, &app));
}

#[tokio::test]
async fn without_the_right_key_everybody_signs_in_and_nothing_is_matched() {
    let mut world = World::start().await;
    let (mut mac, _) = world.account(GOOGLE, SAM).await;
    let mut phone = new();
    world.sign_in(&mut phone, APPLE, SAM).await;
    world.say_yes(&mut mac, &phone).await;
    world.account(("google", "g-2"), "kim@gmail.com").await;

    for (key, subject) in [(None, "a-2"), (Some(AddressKey([1; 32])), "a-3")] {
        world = world.again(|config| config.address_key = key).await;
        for who in [GOOGLE, APPLE] {
            let mut later = new();
            assert_eq!(world.sign_in(&mut later, who, SAM).await, "pending");
            assert!(is_same(&mac, &later), "it belongs there without an address");
        }
        world.account(("apple", subject), "kim@gmail.com").await;
        assert_eq!(world.noted_and_joined(), (2, 1));
    }
    // With the old key again, all is as before.
    world = world.again(|_| {}).await;
    let mut kim = new();
    let state = world.sign_in(&mut kim, ("apple", "a-4"), "kim@gmail.com");
    assert_eq!(state.await, "pending");
}

#[tokio::test]
async fn after_the_key_was_lost_addresses_are_noted_anew() {
    let world = World::start().await;
    let (mut mac, _) = world.account(GOOGLE, SAM).await;
    let mut phone = new();
    world.sign_in(&mut phone, APPLE, SAM).await;
    world.say_yes(&mut mac, &phone).await;
    let mut waiting = new();
    world.sign_in(&mut waiting, GOOGLE, SAM).await;
    let kept = "devices WHERE address IS NOT NULL";
    assert_eq!(world.count(kept), 1);

    Store::forget_addresses(&world.server.database).unwrap();
    assert_eq!(world.noted_and_joined(), (0, 1), "sign-ins stay");
    assert_eq!(world.count(kept), 0);
    // The server still runs with the old key, and must not go on with it.
    let mut later = new();
    world.sign_in(&mut later, GOOGLE, SAM).await;
    assert_eq!(world.count(kept), 0);

    let new_key = Some(AddressKey([1; 32]));
    let world = world.again(|config| config.address_key = new_key).await;
    // It waited all the time, and brings nothing that was made with the old key.
    world.say_yes(&mut mac, &waiting).await;
    assert_eq!(world.noted_and_joined(), (0, 1));
    world.sign_in(&mut later, GOOGLE, SAM).await;
    world.say_yes(&mut mac, &later).await;
    assert_eq!(world.noted_and_joined(), (1, 1));
}

#[tokio::test]
async fn after_an_old_backup_the_sign_in_waits_for_a_yes_again() {
    let world = World::start().await;
    let (mut mac, _) = world.account(GOOGLE, SAM).await;
    let old = new_database();
    Store::backup(&world.server.database, &old).unwrap();
    let list = mac.log.clone();
    let mut phone = new();
    world.sign_in(&mut phone, APPLE, SAM).await;
    world.say_yes(&mut mac, &phone).await;
    assert_eq!(world.noted_and_joined(), (1, 1));

    let World { key, keys_url, .. } = world;
    let world = World::with_file(key, keys_url, old, |_| {}).await;
    assert_eq!(world.noted_and_joined(), (1, 0));
    mac.log = list;
    assert_eq!(world.sign_in(&mut phone, APPLE, SAM).await, "pending");
    assert!(is_same(&mac, &phone));
    world.say_yes(&mut mac, &phone).await;
    assert_eq!(world.noted_and_joined(), (1, 1));
}

#[tokio::test]
async fn neither_the_address_nor_the_key_is_kept_or_logged() {
    const OTHER_KEY: [u8; 32] = [0x5B; 32];
    let world = World::start().await;
    let address = "zoe@gmail.com";
    // Not "a-zoe": the random account id comes right after it in the file, and would now and then begin with an @.
    let (mut mac, _) = world.account(("google", "g-zoe-1"), address).await;
    let mut phone = new();
    world
        .sign_in(&mut phone, ("apple", "a-zoe-1"), address)
        .await;
    let mut waiting = new();
    let who = ("apple", "a-zoe-2");
    world.sign_in(&mut waiting, who, address).await;
    world.say_yes(&mut mac, &phone).await;
    let world = world
        .again(|config| config.address_key = Some(AddressKey(OTHER_KEY)))
        .await;
    world.server.challenge().await; // it answers, so it has started
    let file = std::fs::read(&world.server.database).unwrap();
    let has = |bytes: &[u8], part: &[u8]| bytes.windows(part.len()).any(|here| here == part);
    assert!(has(&file, b"a-zoe"), "or the next lines prove nothing");
    for secret in [address.as_bytes(), b"zoe@", &KEY, &OTHER_KEY] {
        assert!(!has(&file, secret));
    }
    let logged = LOGGED.lock().unwrap().to_ascii_lowercase();
    assert!(has(&logged, b"tiptop_address_key isn't the key"));
    for secret in [
        address.to_owned(),
        "@gmail.com".into(),
        "a-zoe".into(),
        base64(KEY).to_ascii_lowercase(),
        base64(OTHER_KEY).to_ascii_lowercase(),
        "a7a7a7".into(),
        "167, 167".into(),
    ] {
        assert!(!has(&logged, secret.as_bytes()), "{secret}");
    }
}
