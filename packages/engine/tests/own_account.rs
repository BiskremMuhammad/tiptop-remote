//! "Not your account? Start your own", and taking a sign-in off, against the real server. Apple's and Google's keys are our own here, so that
//! two sign-ins can have the same confirmed address. The name is too short to exist at Gmail, so it is nobody's.
mod support;

#[allow(dead_code)]
#[path = "../../../server/tests/common/keys.rs"]
mod keys;

use std::{
    net::SocketAddr,
    path::PathBuf,
    pin::Pin,
    sync::{
        Arc, Mutex,
        atomic::{AtomicU32, Ordering},
    },
    time::{Duration, Instant},
};

use jsonwebtoken::{Algorithm, EncodingKey, encode, get_current_timestamp};
use support::*;
use tiptop_account::{AccountLog, Change, Entry, Id, Platform, Record, entry_message};
use tiptop_engine::*;
use tiptop_server::{AddressKey, Config, GooglePush, ProviderConfig, serve};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    sync::oneshot,
};

const GOOGLE: (&str, &str) = ("google", "g-1");
const APPLE: (&str, &str) = ("apple", "a-1");
const WAITING: AccountPhase = AccountPhase::Waiting { code: None };

/// What happens on the way to the server.
#[derive(Debug, Clone, Copy, PartialEq)]
enum Road {
    Clear,
    /// The server is one from before all this: it doesn't know the field or the addresses.
    Old,
    /// The server acts on `insteadOf` or a removal, and the answer gets lost.
    LosesAnswer,
    /// The request with `insteadOf` doesn't arrive.
    LosesRequest,
    /// The server is out of order for the list alone.
    NoList,
    /// The answer to a new entry on a list gets lost.
    LosesEntries,
    /// The same, and something in front of the server refuses to show the list.
    HidesLists,
    /// The server is out of order for the sign-ins of the account.
    NoSignIns,
    /// No list can be read or changed.
    KeepsLists,
    /// This refusal answers `insteadOf`.
    Says(&'static str),
    /// The server asks whether they use the app already, whoever it is.
    Asks,
    /// The same, and their answer comes too late.
    AsksTooLate,
    /// Their answer doesn't get on until the road is another one.
    HoldsAnswer,
}

struct World {
    url: String,
    key: Arc<EncodingKey>,
    database: PathBuf,
    road: Arc<Mutex<Road>>,
    /// Everything that the apps sent.
    sent: Arc<Mutex<Vec<String>>>,
    /// The real server.
    address: SocketAddr,
    front: Mutex<Option<tokio::task::JoinHandle<()>>>,
    stop: Option<oneshot::Sender<()>>,
}

impl World {
    async fn start() -> Self {
        static COUNT: AtomicU32 = AtomicU32::new(0);
        let count = COUNT.fetch_add(1, Ordering::Relaxed);
        let database =
            std::env::temp_dir().join(format!("tiptop-own-{}-{count}.db", std::process::id()));
        let key = keys::rsa_key();
        let (_, keys_url) = keys::Keys::serve(&[keys::public(&key, Algorithm::RS256, "a")]).await;
        let ours = |provider: fn(Vec<String>) -> ProviderConfig| ProviderConfig {
            keys_url: keys_url.clone(),
            ..provider(vec!["our-app".into()])
        };
        let mut config = Config::new(vec!["127.0.0.1".into()], database.clone());
        config.providers = vec![ours(ProviderConfig::google), ours(ProviderConfig::apple)];
        config.loose_limits = true;
        config.address_key = Some(AddressKey([0xA7; 32]));
        // Nobody listens there, so nothing ever goes to the real one.
        let nowhere = || "127.0.0.1".to_string();
        config.push.google = Some(GooglePush {
            token_host: nowhere(),
            message_host: nowhere(),
            port: 9,
            ..GooglePush::new("p".into(), "a@p".into(), "k".into(), keys::rsa_key())
        });
        let real = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = real.local_addr().unwrap();
        let (stop, stopped) = oneshot::channel::<()>();
        tokio::spawn(serve(real, config, async { drop(stopped.await) }));

        let front = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", front.local_addr().unwrap());
        let road = Arc::new(Mutex::new(Road::Clear));
        let world = World {
            url,
            key: Arc::new(key),
            database,
            road,
            sent: Arc::default(),
            address,
            front: Mutex::default(),
            stop: Some(stop),
        };
        world.open(front);
        world
    }

    fn open(&self, front: TcpListener) {
        let (address, road, sent) = (self.address, self.road.clone(), self.sent.clone());
        let front = tokio::spawn(async move {
            while let Ok((app, _)) = front.accept().await {
                let server = TcpStream::connect(address).await.unwrap();
                tokio::spawn(pass(app, server, road.clone(), sent.clone()));
            }
        });
        *self.front.lock().unwrap() = Some(front);
    }

    /// Nobody can connect any more, until `open`.
    async fn close(&self) {
        let front = self.front.lock().unwrap().take().unwrap();
        front.abort();
        let _ = front.await;
    }

    fn road(&self, road: Road) {
        *self.road.lock().unwrap() = road;
    }

    fn device(&self, name: &str) -> Arc<Device> {
        self.device_with(name, SoftwareKey::new(), SoftwareKey::new())
    }

    fn device_with(
        &self,
        name: &str,
        key: Arc<SoftwareKey>,
        device_key: Arc<SoftwareKey>,
    ) -> Arc<Device> {
        self.device_on(name, key, device_key, Arc::new(Memory::default()))
    }

    fn device_on(
        &self,
        name: &str,
        key: Arc<SoftwareKey>,
        device_key: Arc<SoftwareKey>,
        storage: Arc<Memory>,
    ) -> Arc<Device> {
        let hosts = Arc::new(PeerStore::hosts(storage.clone()).unwrap());
        let trusted = Arc::new(PeerStore::devices(storage.clone()).unwrap());
        let account = AccountService::new(AccountSetup {
            server: self.url.clone(),
            name: name.into(),
            platform: DevicePlatform::Windows,
            look: None,
            key: key.clone(),
            device_key: device_key.clone(),
            storage,
            hosts: hosts.clone(),
            devices: trusted.clone(),
            events: Arc::new(News),
            called: Arc::new(|_| {}),
        })
        .unwrap();
        Arc::new(Device {
            account,
            key,
            device_key,
            hosts,
            trusted,
        })
    }

    fn person(&self, who: (&'static str, &'static str)) -> Arc<Signs> {
        self.person_at("sam@gmail.com", who)
    }

    fn person_at(&self, address: &'static str, who: (&'static str, &'static str)) -> Arc<Signs> {
        Arc::new(Signs {
            key: self.key.clone(),
            who,
            address,
            meanwhile: Mutex::default(),
            asked: AtomicU32::new(0),
            says_no: false,
        })
    }

    /// A computer that made its account with Google, and a phone that was led there by Apple's word for the same address.
    async fn two(&self) -> (Arc<Device>, Arc<Device>) {
        let (mac, phone) = (self.device("Studio"), self.device("Phone"));
        mac.sign_in(self.person(GOOGLE)).await;
        assert_eq!(mac.state().phase, AccountPhase::Active);
        assert!(!mac.state().can_start_own);
        phone.sign_in(self.person(APPLE)).await;
        let state = phone.state();
        assert_eq!((state.phase, state.problem), (WAITING, None));
        assert!(state.can_start_own);
        (mac, phone)
    }

    /// What the app does when `needs_new_keys` says so. `old` is the device until now.
    async fn with_new_keys(&self, old: &Device) -> Arc<Device> {
        let theirs = old.state().needs_new_keys.unwrap();
        assert_eq!(theirs, self.first_account());
        old.account.pause();
        let new = self.device("Phone");
        new.start_own_as_new(&theirs, self.person(APPLE)).await;
        new.is_on_its_own();
        assert_eq!(self.joins_of(&new), 0, "nobody is asked there");
        assert_eq!(self.count("accounts"), 2);
        new
    }

    /// The refused account puts these keys on its list again whenever they are off it, faster than anybody could. Returns how often it did.
    fn keeps_adding(
        &self,
        by: &Device,
        to_add: &Device,
    ) -> (Arc<AtomicU32>, tokio::task::JoinHandle<()>) {
        let account: Id = self.first_account().parse().unwrap();
        let record = Record {
            viewer_key: to_add.key.public().try_into().unwrap(),
            device_key: to_add.device_key.public().try_into().unwrap(),
            name: "Phone".into(),
            platform: Platform::Windows,
            look: None,
        };
        let (id, record) = (record.id(), record.write().unwrap());
        let (key, path) = (by.key.clone(), self.database.clone());
        let count = Arc::new(AtomicU32::new(0));
        let own = count.clone();
        let adding = tokio::spawn(async move {
            let add = || {
                let mut database = rusqlite::Connection::open(&path).unwrap();
                let tx = database
                    .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
                    .unwrap();
                let entries = tx
                    .prepare("SELECT body, signer, signature FROM entries WHERE account = ?1 ORDER BY sequence")
                    .unwrap()
                    .query_map([account.0], |row| {
                        Ok(Entry { body: row.get(0)?, signer: row.get(1)?, signature: row.get(2)? })
                    })
                    .unwrap()
                    .collect::<Result<Vec<_>, _>>()
                    .unwrap();
                let mut log = AccountLog::read(account, entries).unwrap();
                if log.device(id).is_none() {
                    let body = log.write(&Change::Add { record: &record }, 0);
                    let signature = key.signature(&entry_message(&body)).try_into().unwrap();
                    let entry = Entry {
                        body,
                        signer: key.public().try_into().unwrap(),
                        signature,
                    };
                    log.append(entry.clone()).unwrap();
                    tx.execute(
                        "INSERT INTO entries (account, sequence, body, signer, signature) VALUES (?1, ?2, ?3, ?4, ?5)",
                        rusqlite::params![account.0, log.entries().len() as i64 - 1, entry.body, entry.signer, entry.signature],
                    )
                    .unwrap();
                    tx.execute(
                        "INSERT INTO members (account, device, viewer_key) VALUES (?1, ?2, ?3)",
                        rusqlite::params![account.0, id.0, key_of(&log, id)],
                    )
                    .unwrap();
                    own.fetch_add(1, Ordering::SeqCst);
                }
                tx.commit().unwrap();
            };
            loop {
                add();
                tokio::time::sleep(Duration::from_millis(3)).await;
            }
        });
        (count, adding)
    }

    /// The one that isn't theirs.
    fn first_account(&self) -> String {
        let database = rusqlite::Connection::open(&self.database).unwrap();
        let sql = "SELECT lower(hex(id)) FROM accounts WHERE provider = 'google'";
        database.query_row(sql, [], |row| row.get(0)).unwrap()
    }

    /// How often it asks to be added, as the server has it.
    fn joins_of(&self, device: &Device) -> i64 {
        let id = id_of(&device.device_key.public());
        self.count(&format!("joins WHERE device = X'{id}'"))
    }

    fn join_sign_in(&self) {
        let database = rusqlite::Connection::open(&self.database).unwrap();
        let sql = "INSERT INTO sign_ins (provider, subject, account) SELECT 'apple', 'a-1', id FROM accounts WHERE provider = 'google'";
        database.execute(sql, []).unwrap();
    }

    /// What was sent to sign in, oldest first.
    fn sign_ins(&self) -> Vec<serde_json::Value> {
        let sent = self.sent.lock().unwrap();
        let bodies = sent.iter().filter(|text| text.contains("\"idToken\""));
        bodies
            .map(|text| serde_json::from_str(&text[text.find('{').unwrap()..]).unwrap())
            .collect()
    }

    fn count(&self, what: &str) -> i64 {
        let database = rusqlite::Connection::open(&self.database).unwrap();
        let sql = format!("SELECT count(*) FROM {what}");
        database.query_row(&sql, [], |row| row.get(0)).unwrap()
    }
}

impl Drop for World {
    fn drop(&mut self) {
        drop(self.stop.take());
        for end in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{}{end}", self.database.display()));
        }
    }
}

async fn pass(
    mut app: TcpStream,
    mut server: TcpStream,
    road: Arc<Mutex<Road>>,
    sent: Arc<Mutex<Vec<String>>>,
) {
    let (mut from_app, mut from_server) = (vec![0; 64 * 1024], vec![0; 64 * 1024]);
    let mut is_lost = false;
    loop {
        tokio::select! {
            count = app.read(&mut from_app) => {
                let Ok(count @ 1..) = count else { return };
                let mut bytes = from_app[..count].to_vec();
                let text = String::from_utf8_lossy(&bytes).into_owned();
                sent.lock().unwrap().push(text.clone());
                let is_own = text.contains("\"insteadOf\"");
                let is_first = text.contains("\"sameAddress\":\"ask\"");
                let is_answer = text.contains("\"sameAddress\"") && !is_first;
                let now = *road.lock().unwrap();
                match now {
                    Road::Old if is_own => bytes = text.replace("insteadOf", "unknownOf").into(),
                    Road::Old => bytes = replace(&bytes, b"/v1/signins", b"/v1/unknown"),
                    Road::LosesAnswer => is_lost = is_own || is_answer || text.starts_with("DELETE "),
                    Road::HidesLists if text.starts_with("GET /v1/entries") => {
                        let page = "HTTP/1.1 403 Forbidden\r\ncontent-length: 2\r\nconnection: close\r\n\r\n{}";
                        let _ = app.write_all(page.as_bytes()).await;
                        return;
                    }
                    Road::LosesEntries | Road::HidesLists => {
                        is_lost = text.starts_with("POST /v1/entries");
                    }
                    Road::LosesRequest if is_own => return,
                    Road::NoList | Road::NoSignIns
                        if text.starts_with(match now {
                            Road::NoList => "GET /v1/entries",
                            _ => "GET /v1/signins",
                        }) =>
                    {
                        let page = "HTTP/1.1 503 Service Unavailable\r\ncontent-length: 2\r\nconnection: close\r\n\r\n{}";
                        let _ = app.write_all(page.as_bytes()).await;
                        return;
                    }
                    Road::KeepsLists if text.contains(" /v1/entries") => return,
                    Road::Says(code) if is_own => {
                        let body = format!("{{\"error\":\"{code}\"}}");
                        let page = format!("HTTP/1.1 403 Forbidden\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{body}", body.len());
                        let _ = app.write_all(page.as_bytes()).await;
                        return;
                    }
                    Road::Asks | Road::AsksTooLate if is_first => {
                        let page = "HTTP/1.1 409 Conflict\r\ncontent-length: 23\r\nconnection: close\r\n\r\n{\"error\":\"sameAddress\"}";
                        let _ = app.write_all(page.as_bytes()).await;
                        return;
                    }
                    Road::HoldsAnswer if is_answer => {
                        while road.lock().map(|road| *road == Road::HoldsAnswer).unwrap() {
                            tokio::time::sleep(Duration::from_millis(10)).await;
                        }
                    }
                    Road::AsksTooLate if is_answer => {
                        let page = "HTTP/1.1 400 Bad Request\r\ncontent-length: 17\r\nconnection: close\r\n\r\n{\"error\":\"nonce\"}";
                        let _ = app.write_all(page.as_bytes()).await;
                        return;
                    }
                    _ => {}
                }
                if server.write_all(&bytes).await.is_err() { return }
            }
            count = server.read(&mut from_server) => {
                let Ok(count @ 1..) = count else { return };
                if is_lost || app.write_all(&from_server[..count]).await.is_err() { return }
            }
        }
    }
}

fn key_of(log: &AccountLog, id: Id) -> [u8; 65] {
    log.device(id).unwrap().record.viewer_key
}

/// Both have the same length.
fn replace(bytes: &[u8], from: &[u8], to: &[u8]) -> Vec<u8> {
    let mut bytes = bytes.to_vec();
    if let Some(at) = bytes.windows(from.len()).position(|part| part == from) {
        bytes[at..at + to.len()].copy_from_slice(to);
    }
    bytes
}

struct Device {
    account: AccountService,
    key: Arc<SoftwareKey>,
    device_key: Arc<SoftwareKey>,
    hosts: Arc<PeerStore>,
    trusted: Arc<PeerStore>,
}

impl Device {
    fn state(&self) -> AccountState {
        self.account.state()
    }
    fn names(&self) -> Vec<String> {
        let devices = self.state().devices.into_iter();
        devices.map(|device| device.name).collect()
    }
    /// They say yes if they are asked.
    async fn sign_in(&self, person: Arc<Signs>) {
        self.account.sign_in(person.who.0.into(), person).await;
        self.account.answer_same_address(true).await;
    }
    /// Up to the question.
    async fn is_asked(&self, person: Arc<Signs>, other_way: &str) {
        self.account.sign_in(person.who.0.into(), person).await;
        let question = AccountState {
            phase: AccountPhase::Working,
            same_address: Some(other_way.into()),
            ..self.nothing()
        };
        assert_eq!(self.state(), question, "nothing else is shown");
    }
    fn nothing(&self) -> AccountState {
        AccountState {
            stay: self.state().stay,
            ..AccountState::default()
        }
    }
    async fn start_own(&self, person: Arc<Signs>) {
        self.account.start_own(person.who.0.into(), person).await;
    }
    async fn start_own_as_new(&self, not_mine: &str, person: Arc<Signs>) {
        let (not_mine, provider) = (not_mine.into(), person.who.0.into());
        (self.account.start_own_as_new(not_mine, provider, person)).await;
    }
    fn trusts_nobody(&self) -> bool {
        self.hosts.all().is_empty() && self.trusted.all().is_empty()
    }
    /// It has an account with nobody else on it, and its owner sees the recovery code.
    fn is_on_its_own(&self) {
        let state = self.state();
        assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
        assert!(state.recovery_code.is_some() && !state.can_start_own);
        assert!(!state.request_ended && !state.may_be_listed);
        assert_eq!(self.names(), ["Phone"]);
        assert!(self.trusts_nobody());
    }
    /// It still waits where it was, but asks nobody there any more.
    fn has_only_refused(&self, problem: Option<AccountProblem>) {
        let state = self.state();
        assert_eq!((state.phase, state.problem), (WAITING, problem));
        assert!(state.request_ended && !state.may_be_listed && self.trusts_nobody());
    }
}

type Work = Pin<Box<dyn Future<Output = ()> + Send>>;

/// Someone signs in on Apple's or Google's page.
struct Signs {
    key: Arc<EncodingKey>,
    who: (&'static str, &'static str),
    address: &'static str,
    /// Happens once, while they do.
    meanwhile: Mutex<Option<Work>>,
    asked: AtomicU32,
    says_no: bool,
}

#[async_trait::async_trait]
impl IdTokens for Signs {
    async fn ask(&self, nonce: String) -> Result<String, PlatformError> {
        self.asked.fetch_add(1, Ordering::SeqCst);
        let meanwhile = self.meanwhile.lock().unwrap().take();
        if let Some(meanwhile) = meanwhile {
            meanwhile.await;
        }
        if self.says_no {
            return Err(PlatformError::Cancelled);
        }
        let issuer = match self.who.0 {
            "apple" => "https://appleid.apple.com",
            _ => "https://accounts.google.com",
        };
        let claims = serde_json::json!({
            "iss": issuer, "aud": "our-app", "sub": self.who.1, "nonce": nonce,
            "exp": get_current_timestamp() + 3600, "email": self.address, "email_verified": true,
        });
        Ok(encode(&keys::header(Algorithm::RS256, "a"), &claims, &self.key).unwrap())
    }
}

struct News;
impl AccountEvents for News {
    fn changed(&self) -> Result<(), PlatformError> {
        Ok(())
    }
}

async fn until(what: &str, check: impl Fn() -> bool) {
    let end = Instant::now() + Duration::from_secs(60);
    while !check() {
        assert!(Instant::now() < end, "never happened: {what}");
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
}

/// Up to the code on both devices.
async fn compare(new: &Device, old: &Device) {
    until("the request arrives", || old.state().request.is_some()).await;
    let id = old.state().request.unwrap().id;
    old.account.look(id).await;
    until("both show the code", || {
        let code = old.state().request.and_then(|request| request.code);
        code.is_some() && new.state().phase == AccountPhase::Waiting { code }
    })
    .await;
}

// MARK: Starting one's own

#[tokio::test(flavor = "multi_thread")]
async fn it_starts_an_account_of_its_own_and_the_other_stays_as_it_is() {
    let world = World::start().await;
    let (mac, phone) = world.two().await;
    mac.account
        .start_own("google".into(), world.person(GOOGLE))
        .await;
    assert_eq!(mac.state().phase, AccountPhase::Active, "not from the list");
    compare(&phone, &mac).await;
    phone.start_own(world.person(APPLE)).await;
    phone.is_on_its_own();
    until("the question goes away", || mac.state().request.is_none()).await;
    assert_eq!(mac.names(), ["Studio"]);
    assert_eq!((world.count("accounts"), world.count("entries")), (2, 2));

    // From now on this sign-in leads there.
    let laptop = world.device("Laptop");
    laptop.sign_in(world.person(APPLE)).await;
    assert!(!laptop.state().can_start_own);
    compare(&laptop, &phone).await;
}

/// They changed their mind on the page of Apple. The other account is refused all the same, and they can try again.
#[tokio::test(flavor = "multi_thread")]
async fn a_no_in_the_middle_only_ends_the_request() {
    let world = World::start().await;
    let (mac, phone) = world.two().await;
    compare(&phone, &mac).await;
    assert!(phone.account.codes_match().await);
    let mut person = world.person(APPLE);
    let (old, own) = (mac.clone(), phone.clone());
    let person_now = Arc::get_mut(&mut person).unwrap();
    person_now.says_no = true;
    // They had agreed to the code before, and now the yes comes.
    person_now.meanwhile = Mutex::new(Some(Box::pin(async move {
        own.has_only_refused(None);
        old.account.approve().await;
    })));
    phone.start_own(person).await;
    tokio::time::sleep(Duration::from_secs(3)).await;
    phone.has_only_refused(None);
    assert!(phone.state().can_start_own);
    until("it is off the list", || mac.names() == ["Studio"]).await;
    phone.start_own(world.person(APPLE)).await;
    phone.is_on_its_own();
}

/// The yes was there already, only nobody here had said that the codes match.
#[tokio::test(flavor = "multi_thread")]
async fn after_a_yes_there_it_leaves_that_list_first() {
    let world = World::start().await;
    let (mac, phone) = world.two().await;
    compare(&phone, &mac).await;
    mac.account.approve().await;
    assert_eq!(mac.names().len(), 2);
    let person = world.person(APPLE);
    phone.start_own(person.clone()).await;
    // The sign-in was joined by that yes, and still leaves.
    phone.is_on_its_own();
    assert_eq!(person.asked.load(Ordering::SeqCst), 1);
    until("it is off the list", || mac.names() == ["Studio"]).await;
    assert_eq!(world.count("sign_ins"), 0);
}

/// The yes lands while they sign in once more: the device there hasn't heard of the no. The old keys go, so it can't come again.
#[tokio::test(flavor = "multi_thread")]
async fn a_yes_in_the_middle_is_taken_back_and_new_keys_start_the_account() {
    let world = World::start().await;
    let (mac, phone) = world.two().await;
    compare(&phone, &mac).await;
    let person = world.person(APPLE);
    let (old, road) = (mac.clone(), world.road.clone());
    mac.account.pause();
    *person.meanwhile.lock().unwrap() = Some(Box::pin(async move {
        old.account.approve().await;
        assert_eq!(old.names().len(), 2);
        *road.lock().unwrap() = Road::KeepsLists;
    }));
    phone.start_own(person.clone()).await;
    // It never says that it is off before it is, and goes on trying by itself.
    let state = phone.state();
    assert_eq!((state.phase, state.problem), (WAITING, None));
    assert!(state.may_be_listed && state.needs_new_keys.is_none());
    tokio::time::sleep(Duration::from_millis(1500)).await;
    assert!(phone.state().may_be_listed && phone.state().needs_new_keys.is_none());
    world.road(Road::Clear);
    until("it is off", || phone.state().needs_new_keys.is_some()).await;
    phone.has_only_refused(None);
    assert!(!phone.state().can_start_own, "not with these keys");
    phone.start_own(person.clone()).await;
    assert_eq!(person.asked.load(Ordering::SeqCst), 1);
    mac.account.resume();
    until("it is off the list", || mac.names() == ["Studio"]).await;

    let new = world.with_new_keys(&phone).await;
    assert!(new.key.public() != phone.key.public());
    assert_eq!(mac.names(), ["Studio"]);
}

/// All others have left the refused account after their yes. An empty list would lock its owner out, so the device leaves it as it is, and
/// goes without its old keys. It neither waits without end nor takes that account.
#[tokio::test(flavor = "multi_thread")]
async fn alone_on_the_refused_list_it_goes_with_new_keys() {
    for is_in_the_middle in [false, true] {
        let world = World::start().await;
        let (mac, phone) = world.two().await;
        compare(&phone, &mac).await;
        let person = world.person(APPLE);
        let old = mac.clone();
        let leaves = async move {
            old.account.approve().await;
            assert_eq!(old.names().len(), 2);
            old.account.sign_out().await;
            assert_eq!(old.state().phase, AccountPhase::SignedOut);
        };
        if is_in_the_middle {
            mac.account.pause();
            *person.meanwhile.lock().unwrap() = Some(Box::pin(leaves));
        } else {
            leaves.await;
        }
        phone.start_own(person.clone()).await;
        until("new keys are due", || {
            phone.state().needs_new_keys.is_some()
        })
        .await;
        phone.has_only_refused(None);
        let asked = person.asked.load(Ordering::SeqCst);
        assert_eq!(asked, u32::from(is_in_the_middle), "never for nothing");
        let entries = world.count("entries");
        world.with_new_keys(&phone).await;
        assert_eq!(world.count("entries"), entries + 1, "only its own start");
    }
}

/// Whoever has that account adds the old keys again after each removal. They get out all the same, at the first try with new ones.
#[tokio::test(flavor = "multi_thread")]
async fn whoever_adds_it_again_and_again_cannot_hold_it() {
    let world = World::start().await;
    let (mac, phone) = world.two().await;
    let (count, adding) = world.keeps_adding(&mac, &phone);
    until("it is on that list", || count.load(Ordering::SeqCst) == 1).await;
    let (person, added) = (world.person(APPLE), count.clone());
    *person.meanwhile.lock().unwrap() = Some(Box::pin(async move {
        until("it was added again", || added.load(Ordering::SeqCst) == 2).await;
    }));
    phone.start_own(person.clone()).await;
    until("new keys are due", || {
        phone.state().needs_new_keys.is_some()
    })
    .await;
    until("and once more", || count.load(Ordering::SeqCst) == 3).await;
    assert!(phone.state().needs_new_keys.is_some() && phone.trusts_nobody());
    assert_eq!(person.asked.load(Ordering::SeqCst), 1);
    let new = world.with_new_keys(&phone).await;
    tokio::time::sleep(Duration::from_secs(1)).await;
    new.is_on_its_own();
    adding.abort();
}

/// The app was quit in the middle, and the next sign-in finds the old keys on that list again. They can still say that it isn't theirs.
#[tokio::test(flavor = "multi_thread")]
async fn after_a_restart_on_that_list_new_keys_come_at_once() {
    // Without a normal yes the sign-in never joined, and leads there only by its address.
    for has_joined in [true, false] {
        let world = World::start().await;
        let (mac, phone) = world.two().await;
        phone.account.pause();
        let (_, adding) = world.keeps_adding(&mac, &phone);
        if has_joined {
            world.join_sign_in();
        }
        until("it is on that list", || world.count("members") == 2).await;
        let again = world.device_with("Phone", phone.key.clone(), phone.device_key.clone());
        again.sign_in(world.person(APPLE)).await;
        let state = again.state();
        assert_eq!((state.phase, state.problem), (WAITING, None));
        assert!(state.can_start_own && again.trusts_nobody());
        let person = world.person(APPLE);
        again.start_own(person.clone()).await;
        again.has_only_refused(None);
        let asked = person.asked.load(Ordering::SeqCst);
        assert_eq!(asked, 0, "not for nothing");
        world.with_new_keys(&again).await;
        adding.abort();
    }
}

/// Alone on a list that nobody here agreed to: a yes there, and then they all left. Returns their recovery code.
async fn left_alone(world: &World, mac: &Device, phone: &Device) -> String {
    let code = mac.state().recovery_code.unwrap().join("-");
    compare(phone, mac).await;
    mac.account.approve().await;
    assert_eq!(mac.names().len(), 2);
    mac.account.sign_out().await;
    assert_eq!(mac.state().phase, AccountPhase::SignedOut);
    assert_eq!(world.count("members"), 1);
    code
}

impl Device {
    fn needs_code(&self, problem: Option<AccountProblem>, can_start_own: bool) {
        let state = self.state();
        assert_eq!((state.phase, state.problem), (WAITING, problem));
        assert_eq!(state.end_reason, Some(AccountProblem::NeedsRecoveryCode));
        assert!(state.request_ended && !state.may_be_listed && self.trusts_nobody());
        assert_eq!(state.can_start_own, can_start_own);
        assert!(state.recovery_code.is_none());
    }
}

/// The account may be somebody else's, so nothing is signed there, and its owner's code goes on working.
#[tokio::test(flavor = "multi_thread")]
async fn alone_on_a_list_it_takes_only_what_is_known_to_be_theirs() {
    for asks_again in [false, true] {
        let world = World::start().await;
        let (mac, phone) = world.two().await;
        let code = left_alone(&world, &mac, &phone).await;
        let (entries, asked) = (world.count("entries"), phone.key.used());
        let phone = if asks_again {
            phone.account.refuse();
            phone.account.ask_again().await;
            phone.needs_code(None, true);
            // Nor does it try again later: there is nothing to take off.
            tokio::time::sleep(Duration::from_millis(2500)).await;
            phone
        } else {
            phone.account.pause();
            let again = world.device_with("Phone", phone.key.clone(), phone.device_key.clone());
            again.sign_in(world.person(APPLE)).await;
            again
        };
        phone.needs_code(None, true);
        phone.account.ask_again().await;
        phone.needs_code(None, true);

        let person = world.person(APPLE);
        phone.start_own(person.clone()).await;
        assert_eq!(person.asked.load(Ordering::SeqCst), 0);
        world.with_new_keys(&phone).await;
        assert_eq!(phone.key.used(), asked, "nobody was asked");
        assert_eq!(world.count("entries"), entries + 1, "only its own start");

        let back = world.device("Studio");
        back.sign_in(world.person(GOOGLE)).await;
        assert_eq!(back.state().phase, WAITING);
        back.account.recover(code).await;
        assert_eq!(back.state().phase, AccountPhase::Active);
        assert_eq!(back.names(), ["Studio"]);
    }
}

/// A plain "no", and nobody else is on that list. It can't leave it, so it doesn't go on trying for ever.
#[tokio::test(flavor = "multi_thread")]
async fn a_no_alone_on_a_list_ends() {
    let world = World::start().await;
    let (mac, phone) = world.two().await;
    left_alone(&world, &mac, &phone).await;
    let (entries, asked) = (world.count("entries"), phone.key.used());
    // Not as long as nobody has seen the list.
    world.road(Road::NoList);
    phone.account.refuse();
    tokio::time::sleep(Duration::from_millis(1500)).await;
    assert!(phone.state().may_be_listed);
    world.road(Road::Clear);
    until("it stops", || !phone.state().may_be_listed).await;
    // News don't start it again.
    phone.account.pause();
    phone.account.resume();
    until("it is connected", || phone.state().is_connected).await;
    for _ in 0..20 {
        tokio::time::sleep(Duration::from_millis(50)).await;
        phone.has_only_refused(None);
    }
    let state = phone.state();
    assert!(state.end_reason.is_none() && state.needs_new_keys.is_none());
    assert_eq!(world.count("entries"), entries);
    assert_eq!(phone.key.used(), asked);

    phone.account.ask_again().await;
    phone.needs_code(None, true);
    assert_eq!(world.count("entries"), entries);
}

/// The same "no", and then an account of their own. The server says that these keys are on that list, so it starts with new ones.
#[tokio::test(flavor = "multi_thread")]
async fn after_a_no_alone_on_a_list_new_keys_start_the_account() {
    let world = World::start().await;
    let (mac, phone) = world.two().await;
    left_alone(&world, &mac, &phone).await;
    let (entries, asked) = (world.count("entries"), phone.key.used());
    phone.account.refuse();
    until("it stops", || {
        phone.state().request_ended && !phone.state().may_be_listed
    })
    .await;
    phone.start_own(world.person(APPLE)).await;
    until("it knows", || phone.state().needs_new_keys.is_some()).await;
    assert_eq!(world.count("entries"), entries);
    world.with_new_keys(&phone).await;
    assert_eq!(phone.key.used(), asked, "nobody was asked");
    assert_eq!(world.count("entries"), entries + 1, "only its own start");
}

/// The list has a code made here that nobody saw. A "no" changes nothing there: at the next look the account is theirs, with the same keys.
#[tokio::test(flavor = "multi_thread")]
async fn a_no_after_a_lost_recovery_keeps_the_account() {
    let world = World::start().await;
    let (mac, phone) = world.two().await;
    let code = mac.state().recovery_code.unwrap().join("-");
    world.road(Road::HidesLists);
    phone.account.recover(code).await;
    assert_eq!(phone.state().phase, WAITING);
    let (entries, asked) = (world.count("entries"), phone.key.used());
    phone.account.refuse();
    assert!(phone.state().request_ended);
    world.road(Road::Clear);
    until("it is theirs", || {
        phone.state().phase == AccountPhase::Active
    })
    .await;
    // Also not taken back later.
    tokio::time::sleep(Duration::from_millis(1500)).await;
    phone.is_on_its_own();
    assert_eq!((world.count("entries"), phone.key.used()), (entries, asked));
    assert_eq!(world.count("accounts"), 1);
}

/// Without an answer nobody knows whose account it is, also when it is their own. An older server never knows.
#[tokio::test(flavor = "multi_thread")]
async fn alone_on_a_list_and_without_an_answer_it_takes_nothing() {
    for made_it in [false, true] {
        let world = World::start().await;
        let (mac, phone) = world.two().await;
        let (old, who) = if made_it {
            (&mac, GOOGLE)
        } else {
            left_alone(&world, &mac, &phone).await;
            (&phone, APPLE)
        };
        old.account.pause();
        let (entries, asked) = (world.count("entries"), old.key.used());
        let is_untouched = || (world.count("entries"), old.key.used()) == (entries, asked);
        let again = world.device_with("Again", old.key.clone(), old.device_key.clone());

        world.road(Road::NoSignIns);
        again.sign_in(world.person(who)).await;
        let state = again.state();
        assert_eq!(state.phase, AccountPhase::SignedOut);
        assert!(matches!(state.problem, Some(AccountProblem::Server { .. })));
        assert!(is_untouched() && again.trusts_nobody());

        world.road(Road::Old);
        again.sign_in(world.person(who)).await;
        again.needs_code(None, false);
        assert!(is_untouched());

        world.road(Road::NoSignIns);
        again.account.ask_again().await;
        let state = again.state();
        assert_eq!(state.phase, WAITING);
        assert_eq!(state.end_reason, Some(AccountProblem::NeedsRecoveryCode));
        assert!(matches!(state.problem, Some(AccountProblem::Server { .. })));
        assert!(is_untouched());

        world.road(Road::Clear);
        again.account.ask_again().await;
        if made_it {
            assert_eq!(again.state().phase, AccountPhase::Active);
        } else {
            again.needs_code(None, true);
            assert!(is_untouched());
        }
    }
}

/// It never heard that its account was started. The list has the code that it made, and that says enough.
#[tokio::test(flavor = "multi_thread")]
async fn alone_on_a_list_with_a_code_made_here_it_needs_no_answer() {
    let world = World::start().await;
    let mac = world.device("Studio");
    world.road(Road::LosesEntries);
    mac.sign_in(world.person(GOOGLE)).await;
    let state = mac.state();
    assert_eq!(state.phase, AccountPhase::SignedOut);
    assert_eq!(state.problem, Some(AccountProblem::Offline));
    assert_eq!(world.count("members"), 1, "it arrived");
    world.road(Road::NoSignIns);
    mac.sign_in(world.person(GOOGLE)).await;
    let state = mac.state();
    assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
    assert!(state.recovery_code.is_some());
}

/// They recovered an account that they had joined, and the answer got lost. Nobody saw the new code yet, and it says enough.
#[tokio::test(flavor = "multi_thread")]
async fn a_recovered_account_is_theirs_without_having_made_it() {
    let world = World::start().await;
    let (mac, phone) = world.two().await;
    let code = mac.state().recovery_code.unwrap().join("-");
    phone.account.refuse();
    until("it isn't on the list", || !phone.state().may_be_listed).await;
    // Or the next look at the server would finish it.
    phone.account.pause();
    world.road(Road::HidesLists);
    phone.account.recover(code).await;
    assert_eq!(phone.state().phase, WAITING);
    let (entries, asked) = (world.count("entries"), phone.key.used());
    world.road(Road::Clear);
    phone.account.ask_again().await;
    let state = phone.state();
    assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
    assert!(state.recovery_code.is_some() && phone.names() == ["Phone"]);
    // Taken over, with one more code.
    assert_eq!(world.count("entries"), entries + 1);
    assert_eq!(phone.key.used(), asked + 1);
}

/// A 403 that isn't the server's own word says nothing about the recovery, so nothing of it is forgotten.
#[tokio::test(flavor = "multi_thread")]
async fn a_strange_refusal_forgets_no_recovery() {
    let world = World::start().await;
    let (mac, phone) = world.two().await;
    let code = mac.state().recovery_code.unwrap().join("-");
    world.road(Road::HidesLists);
    phone.account.recover(code).await;
    assert_eq!(phone.state().phase, WAITING);
    let person = world.person(APPLE);
    phone.start_own(person.clone()).await;
    let state = phone.state();
    assert_eq!(state.phase, WAITING);
    assert!(state.problem.is_some() && state.needs_new_keys.is_none());
    world.road(Road::Clear);
    phone.start_own(person.clone()).await;
    let state = phone.state();
    assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
    assert!(state.recovery_code.is_some() && phone.names() == ["Phone"]);
    assert_eq!(person.asked.load(Ordering::SeqCst), 0);
    assert_eq!(world.count("accounts"), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn alone_on_a_list_the_right_code_takes_it_and_a_wrong_one_nothing() {
    let world = World::start().await;
    let (mac, phone) = world.two().await;
    let code = left_alone(&world, &mac, &phone).await;
    let other = world.device("Other");
    other.sign_in(world.person(("google", "g-2"))).await;
    let wrong = other.state().recovery_code.unwrap().join("-");
    phone.account.refuse();
    phone.account.ask_again().await;
    let (entries, asked) = (world.count("entries"), phone.key.used());
    // The code says enough.
    world.road(Road::NoSignIns);
    phone.account.recover(wrong).await;
    phone.needs_code(Some(AccountProblem::WrongRecoveryCode), true);
    assert_eq!((world.count("entries"), phone.key.used()), (entries, asked));
    phone.account.recover(code.clone()).await;
    let state = phone.state();
    assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
    assert_ne!(state.recovery_code.unwrap().join("-"), code);
    assert_eq!(world.count("entries"), entries + 1);
    assert_eq!(phone.key.used(), asked + 1);
    assert_eq!(phone.names(), ["Phone"]);
}

/// New keys are due, and the person thinks about it, goes back, and asks to be added there after all. Then they press the link again.
#[tokio::test(flavor = "multi_thread")]
async fn new_keys_wait_for_the_person() {
    let world = World::start().await;
    let (mac, phone) = world.two().await;
    let old = mac.clone();
    compare(&phone, &mac).await;
    // It doesn't hear of the no.
    mac.account.pause();
    let person = world.person(APPLE);
    *person.meanwhile.lock().unwrap() = Some(Box::pin(async move {
        old.account.approve().await;
    }));
    phone.start_own(person).await;
    until("new keys are due", || {
        phone.state().needs_new_keys.is_some()
    })
    .await;
    tokio::time::sleep(Duration::from_secs(2)).await;
    let state = phone.state();
    assert!(state.needs_new_keys.is_some() && !state.can_start_own);
    phone.has_only_refused(None);

    phone.account.ask_again().await;
    let state = phone.state();
    assert_eq!((state.phase, state.problem), (WAITING, None));
    assert!(state.can_start_own && !state.request_ended && state.needs_new_keys.is_none());
    let person = world.person(APPLE);
    phone.start_own(person.clone()).await;
    let asked = person.asked.load(Ordering::SeqCst);
    assert_eq!(asked, 0, "never again with the old keys");
    phone.has_only_refused(None);

    // Closed before the press. The old keys are still there, and an ordinary sign-in goes on as before.
    phone.account.pause();
    let again = world.device_with("Phone", phone.key.clone(), phone.device_key.clone());
    again.sign_in(world.person(APPLE)).await;
    let state = again.state();
    assert_eq!((state.phase, state.problem), (WAITING, None));
    assert!(state.can_start_own && !state.request_ended);
}

/// They agreed, typed a code that was wrong, and then said that it isn't their account while the server stumbles once.
#[tokio::test(flavor = "multi_thread")]
async fn the_no_comes_before_everything_that_can_fail() {
    let world = World::start().await;
    let (mac, phone) = world.two().await;
    let other = world.device("Other");
    other.sign_in(world.person(("google", "g-2"))).await;
    let wrong = other.state().recovery_code.unwrap().join("-");
    compare(&phone, &mac).await;
    assert!(phone.account.codes_match().await);
    phone.account.recover(wrong).await;
    let problem = phone.state().problem;
    assert_eq!(problem, Some(AccountProblem::WrongRecoveryCode));
    world.road(Road::NoList);
    let person = world.person(APPLE);
    phone.start_own(person.clone()).await;
    assert_eq!(person.asked.load(Ordering::SeqCst), 0);
    let state = phone.state();
    assert!(state.request_ended && !state.has_agreed && state.can_start_own);
    world.road(Road::Clear);
    mac.account.approve().await;
    tokio::time::sleep(Duration::from_secs(4)).await;
    assert_eq!(phone.state().phase, WAITING);
    assert!(phone.trusts_nobody());
    phone.start_own(world.person(APPLE)).await;
    phone.is_on_its_own();
}

/// With new keys nothing leads back either, whatever the server says.
#[tokio::test(flavor = "multi_thread")]
async fn new_keys_never_wait_at_the_refused_account() {
    let world = World::start().await;
    let (mac, phone) = world.two().await;
    phone.account.refuse();
    until("the question goes away", || mac.state().request.is_none()).await;
    let theirs = world.first_account();
    let new = world.device("Phone");
    for (road, problem) in [
        (Road::Old, AccountProblem::SameAccount),
        (Road::LosesRequest, AccountProblem::Offline),
        (Road::Says("noNewAccounts"), AccountProblem::NoAccountHere),
        (Road::LosesAnswer, AccountProblem::Offline),
    ] {
        world.road(road);
        new.start_own_as_new(&theirs, world.person(APPLE)).await;
        let state = new.state();
        assert_eq!(
            (state.phase, state.problem),
            (AccountPhase::SignedOut, Some(problem))
        );
        assert!(!state.can_start_own && state.needs_new_keys.is_none());
        assert_eq!(
            world.joins_of(&new),
            0,
            "{road:?}: nobody there sees the new keys"
        );
    }
    world.road(Road::Clear);
    new.start_own_as_new(&theirs, world.person(APPLE)).await;
    new.is_on_its_own();
}

/// The device there hasn't heard of the no, and says yes when this one has its own account already. That changes nothing here.
#[tokio::test(flavor = "multi_thread")]
async fn a_yes_that_comes_after_it_left_counts_for_nothing_here() {
    let world = World::start().await;
    let (mac, phone) = world.two().await;
    compare(&phone, &mac).await;
    mac.account.pause();
    phone.start_own(world.person(APPLE)).await;
    phone.is_on_its_own();
    mac.account.approve().await;
    phone.account.pause();
    phone.account.resume();
    until("it connects", || phone.state().is_connected).await;
    tokio::time::sleep(Duration::from_secs(3)).await;
    phone.is_on_its_own();
}

/// Nobody knows then where the server has this device. It holds on to nothing of the account they refused, and signing in tells.
#[tokio::test(flavor = "multi_thread")]
async fn a_lost_answer_never_leaves_it_at_the_other_account() {
    for road in [Road::LosesAnswer, Road::LosesRequest] {
        let world = World::start().await;
        let (mac, phone) = world.two().await;
        compare(&phone, &mac).await;
        assert!(phone.account.codes_match().await);
        world.road(road);
        phone.start_own(world.person(APPLE)).await;
        let state = phone.state();
        assert_eq!(state.phase, AccountPhase::SignedOut);
        assert_eq!(state.problem, Some(AccountProblem::Offline));
        assert!(!state.can_start_own && phone.trusts_nobody());
        world.road(Road::Clear);
        until("the question goes away", || mac.state().request.is_none()).await;
        mac.account.approve().await;
        assert_eq!(mac.names(), ["Studio"]);
        tokio::time::sleep(Duration::from_secs(3)).await;
        assert_eq!(phone.state().phase, AccountPhase::SignedOut);

        phone.sign_in(world.person(APPLE)).await;
        if road == Road::LosesRequest {
            assert_eq!(phone.state().phase, WAITING);
            phone.start_own(world.person(APPLE)).await;
        }
        phone.is_on_its_own();
        assert_eq!(world.count("accounts"), 2);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn an_older_server_changes_nothing() {
    let world = World::start().await;
    let (mac, phone) = world.two().await;
    compare(&phone, &mac).await;
    world.road(Road::Old);
    phone.start_own(world.person(APPLE)).await;
    phone.has_only_refused(Some(AccountProblem::SameAccount));
    assert!(!phone.state().can_start_own);
    assert_eq!((world.count("accounts"), world.count("entries")), (1, 1));
    // They can still ask to be added after all.
    until("the question goes away", || mac.state().request.is_none()).await;
    phone.account.ask_again().await;
    compare(&phone, &mac).await;

    assert_eq!(mac.account.sign_ins().await, Some(vec![]));
    let asked = mac.key.used();
    assert!(!mac.account.take_off_sign_in("apple".into()).await);
    assert_eq!(mac.key.used(), asked + 1);
    assert_eq!(mac.state().phase, AccountPhase::Active);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_refusal_changes_nothing() {
    let world = World::start().await;
    let (_mac, phone) = world.two().await;
    // By mistake with the sign-in that made the account.
    phone.start_own(world.person(GOOGLE)).await;
    phone.has_only_refused(Some(AccountProblem::MadeAccount));
    assert!(phone.state().can_start_own, "with the other one it works");
    for (code, problem, can_try) in [
        (
            "nonce",
            AccountProblem::Server {
                code: "nonce".into(),
            },
            true,
        ),
        ("noNewAccounts", AccountProblem::NoAccountHere, false),
    ] {
        world.road(Road::Says(code));
        phone.start_own(world.person(APPLE)).await;
        phone.has_only_refused(Some(problem));
        assert_eq!(phone.state().can_start_own, can_try, "{code}");
    }
    assert_eq!((world.count("accounts"), world.count("entries")), (1, 1));
}

/// Leaving wins over everything that is still on its way.
#[tokio::test(flavor = "multi_thread")]
async fn cancel_in_the_middle_ends_both() {
    let world = World::start().await;
    let (_mac, phone) = world.two().await;
    let (person, own) = (world.person(APPLE), phone.clone());
    *person.meanwhile.lock().unwrap() = Some(Box::pin(async move { own.account.cancel_joining() }));
    phone.start_own(person).await;
    assert_eq!(phone.state(), phone.nothing());
    assert_eq!(world.count("accounts"), 1);
}

// MARK: The question before it

/// The same but for the answer.
fn is_answered(sign_ins: &[serde_json::Value], answer: &str) {
    let [asked, answered] = sign_ins else {
        panic!("{} instead of two", sign_ins.len())
    };
    assert_eq!(asked["sameAddress"], "ask");
    let mut wanted = asked.clone();
    wanted["sameAddress"] = answer.into();
    assert_eq!(answered, &wanted);
}

#[tokio::test(flavor = "multi_thread")]
async fn nothing_is_sent_before_the_answer_and_a_yes_waits() {
    let world = World::start().await;
    let (mac, phone) = (world.device("Studio"), world.device("Phone"));
    mac.sign_in(world.person(GOOGLE)).await;
    mac.account.pause();
    tokio::time::sleep(Duration::from_millis(300)).await;
    world.sent.lock().unwrap().clear();
    world.road(Road::Asks);
    let person = world.person(APPLE);
    phone.is_asked(person.clone(), "google").await;
    let sent = world.sent.lock().unwrap().len();
    // Whatever else the app does meanwhile.
    let again = world.person(APPLE);
    phone.account.sign_in("apple".into(), again.clone()).await;
    assert_eq!(again.asked.load(Ordering::SeqCst), 0);
    phone.account.pause();
    phone.account.resume();
    phone.account.look_again();
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert_eq!(world.sent.lock().unwrap().len(), sent);
    assert_eq!(world.count("devices"), 1);

    phone.account.answer_same_address(true).await;
    let state = phone.state();
    assert_eq!((state.phase, state.problem), (WAITING, None));
    assert!(state.same_address.is_none() && state.can_start_own);
    is_answered(&world.sign_ins(), "wait");
    assert_eq!(person.asked.load(Ordering::SeqCst), 1);
    mac.account.resume();
    compare(&phone, &mac).await;
}

/// The server decides what the address means, so here it is another one.
#[tokio::test(flavor = "multi_thread")]
async fn a_no_starts_an_account_and_a_double_press_counts_once() {
    let world = World::start().await;
    let phone = world.device("Phone");
    world.road(Road::Asks);
    let person = world.person_at("kim@gmail.com", GOOGLE);
    phone.is_asked(person.clone(), "apple").await;
    let account = &phone.account;
    tokio::join!(
        account.answer_same_address(false),
        account.answer_same_address(true),
        account.answer_same_address(false),
    );
    phone.is_on_its_own();
    is_answered(&world.sign_ins(), "own");
    assert_eq!(person.asked.load(Ordering::SeqCst), 1);
    assert_eq!(world.count("accounts"), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn closing_the_question_or_the_app_sends_nothing() {
    let world = World::start().await;
    world.road(Road::Asks);
    let phone = world.device("Phone");
    let ways: [fn(&AccountService); 2] = [
        |account| account.cancel_joining(),
        |account| {
            account.pause();
            account.cancel_joining();
            account.resume();
        },
    ];
    for close in ways {
        world.sent.lock().unwrap().clear();
        phone.is_asked(world.person(APPLE), "google").await;
        let sent = world.sent.lock().unwrap().len();
        close(&phone.account);
        assert_eq!(phone.state(), phone.nothing());
        // Too late.
        phone.account.answer_same_address(true).await;
        tokio::time::sleep(Duration::from_millis(300)).await;
        assert_eq!(phone.state(), phone.nothing());
        assert_eq!(world.sent.lock().unwrap().len(), sent);
    }

    let (key, device_key) = (SoftwareKey::new(), SoftwareKey::new());
    let storage = Arc::new(Memory::default());
    let start = || world.device_on("Phone", key.clone(), device_key.clone(), storage.clone());
    let phone = start();
    phone.is_asked(world.person(APPLE), "google").await;
    let sent = world.sent.lock().unwrap().len();
    drop(phone);
    let phone = start();
    phone.account.start();
    phone.account.answer_same_address(true).await;
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(phone.state(), phone.nothing());
    assert_eq!(world.sent.lock().unwrap().len(), sent);
    assert_eq!(world.count("devices"), 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn after_an_answer_that_came_too_late_they_are_asked_again() {
    let world = World::start().await;
    let phone = world.device("Phone");
    for waits in [true, false] {
        world.road(Road::AsksTooLate);
        world.sent.lock().unwrap().clear();
        phone.is_asked(world.person(APPLE), "google").await;
        phone.account.answer_same_address(waits).await;
        let failed = AccountState {
            problem: Some(AccountProblem::SignInFailed),
            ..phone.nothing()
        };
        assert_eq!(phone.state(), failed);
        is_answered(&world.sign_ins(), if waits { "wait" } else { "own" });
    }
    world.sent.lock().unwrap().clear();
    phone.is_asked(world.person(APPLE), "google").await;
    assert_eq!(world.sign_ins().len(), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn an_answer_that_never_left_can_be_given_again() {
    let world = World::start().await;
    let phone = world.device("Phone");
    world.road(Road::Asks);
    let person = world.person_at("kim@gmail.com", GOOGLE);
    phone.is_asked(person.clone(), "apple").await;
    let asked = phone.state();
    world.close().await;
    for _ in 0..2 {
        phone.account.answer_same_address(true).await;
        let offline = AccountState {
            problem: Some(AccountProblem::Offline),
            ..asked.clone()
        };
        assert_eq!(phone.state(), offline);
    }
    let address = world.url.trim_start_matches("http://");
    world.open(TcpListener::bind(address).await.unwrap());
    phone.account.answer_same_address(false).await;
    phone.is_on_its_own();
    is_answered(&world.sign_ins(), "own");
    assert_eq!(person.asked.load(Ordering::SeqCst), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn an_answer_whose_reply_got_lost_signs_out() {
    let world = World::start().await;
    let phone = world.device("Phone");
    world.road(Road::Asks);
    phone.is_asked(world.person(GOOGLE), "apple").await;
    world.road(Road::LosesAnswer);
    phone.account.answer_same_address(false).await;
    let lost = AccountState {
        problem: Some(AccountProblem::Offline),
        ..phone.nothing()
    };
    assert_eq!(phone.state(), lost);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_question_stays_until_the_result_and_can_be_left() {
    let world = World::start().await;
    let phone = world.device("Phone");
    world.road(Road::Asks);
    phone.is_asked(world.person(GOOGLE), "apple").await;
    let asked = phone.state();
    world.road(Road::HoldsAnswer);
    let own = phone.clone();
    let answer = tokio::spawn(async move { own.account.answer_same_address(false).await });
    until("the answer is on its way", || world.sign_ins().len() == 2).await;
    assert_eq!(phone.state(), asked);
    phone.account.answer_same_address(true).await;
    assert_eq!(world.sign_ins().len(), 2);

    phone.account.cancel_joining();
    assert_eq!(phone.state(), phone.nothing());
    world.road(Road::Clear);
    answer.await.unwrap();
    assert_eq!(phone.state(), phone.nothing(), "the result comes too late");
    assert_eq!(world.count("entries"), 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn an_account_of_ones_own_is_never_asked_about() {
    let world = World::start().await;
    let (_mac, phone) = world.two().await;
    world.sent.lock().unwrap().clear();
    world.road(Road::Asks);
    phone.start_own(world.person(APPLE)).await;
    phone.is_on_its_own();
    let new = world.device("Phone");
    let theirs = world.first_account();
    let person = world.person_at("kim@gmail.com", ("apple", "a-2"));
    new.start_own_as_new(&theirs, person).await;
    new.is_on_its_own();
    let sent = world.sign_ins();
    assert_eq!(sent.len(), 2);
    for body in sent {
        assert_eq!(body["insteadOf"], theirs);
        assert!(body.get("sameAddress").is_none());
    }
}

// MARK: Taking a sign-in off

#[tokio::test(flavor = "multi_thread")]
async fn a_joined_sign_in_goes_only_with_the_biometric() {
    let world = World::start().await;
    let (mac, phone) = world.two().await;
    compare(&phone, &mac).await;
    mac.account.approve().await;
    assert!(phone.account.codes_match().await);
    until("it is added", || {
        phone.state().phase == AccountPhase::Active
    })
    .await;
    let way = |provider: &str, made| AccountSignIn {
        provider: provider.into(),
        made,
    };
    let both = Some(vec![way("google", true), way("apple", false)]);
    assert_eq!(mac.account.sign_ins().await, both);
    assert_eq!(phone.account.sign_ins().await, both);

    let asked = mac.key.used();
    mac.key.is_dismissed.store(true, Ordering::SeqCst);
    assert!(!mac.account.take_off_sign_in("apple".into()).await);
    assert_eq!((mac.key.used(), mac.state().problem), (asked + 1, None));
    mac.key.is_dismissed.store(false, Ordering::SeqCst);
    assert_eq!(mac.account.sign_ins().await, both);

    assert!(!mac.account.take_off_sign_in("google".into()).await);
    assert_eq!(mac.state().problem, Some(AccountProblem::MadeAccount));
    let asked = mac.key.used();
    for odd in ["", "../account", "Apple", "apple?x=1"] {
        assert!(!mac.account.take_off_sign_in(odd.into()).await);
    }
    assert_eq!(mac.key.used(), asked, "nobody is asked for that");

    // The server does it, and the answer gets lost.
    world.road(Road::LosesAnswer);
    assert!(mac.account.take_off_sign_in("apple".into()).await);
    world.road(Road::Clear);
    let state = mac.state();
    assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
    assert_eq!(mac.key.used(), asked + 1, "once");
    assert_eq!(
        phone.account.sign_ins().await,
        Some(vec![way("google", true)])
    );
    assert!(
        phone.account.take_off_sign_in("apple".into()).await,
        "it is off"
    );
    assert_eq!((mac.names().len(), phone.names().len()), (2, 2));
}

#[tokio::test(flavor = "multi_thread")]
async fn whoever_waits_can_neither_see_nor_take_off_a_sign_in() {
    let world = World::start().await;
    let (mac, phone) = world.two().await;
    let asked = phone.key.used();
    assert_eq!(phone.account.sign_ins().await, Some(vec![]));
    assert!(!phone.account.take_off_sign_in("google".into()).await);
    assert_eq!(phone.key.used(), asked);
    assert_eq!(mac.account.sign_ins().await.unwrap().len(), 1);
}

/// The server has exactly the text that Google gave the app, as an address of Google's, until it is taken back.
#[tokio::test(flavor = "multi_thread")]
async fn the_address_for_notifications_arrives_as_it_is() {
    let world = World::start().await;
    let mac = world.device("Studio");
    mac.sign_in(world.person(GOOGLE)).await;
    let there = || {
        let database = rusqlite::Connection::open(&world.database).unwrap();
        let mut rows = database
            .prepare("SELECT address, sandbox FROM push_addresses")
            .unwrap();
        let read = |row: &rusqlite::Row| Ok((row.get::<_, Vec<u8>>(0)?, row.get::<_, i64>(1)?));
        let rows = rows.query_map([], read).unwrap();
        rows.map(Result::unwrap).collect::<Vec<_>>()
    };
    let address = "cIdOfThisPhone-_12345A";
    let answer = mac.account.set_push(address.into()).await;
    assert_eq!(answer, PushAnswer::Yes);
    assert_eq!(there(), [(address.as_bytes().to_vec(), 2)]);
    // An older kind of address.
    let answer = mac.account.set_push("old:token".into()).await;
    assert_eq!(answer, PushAnswer::Failed);
    assert_eq!(mac.state().problem, None);
    assert_eq!(there().len(), 1);
    assert_eq!(mac.account.unset_push().await, PushAnswer::Yes);
    assert_eq!(there(), []);
}
