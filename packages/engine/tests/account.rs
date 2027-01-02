//! The account client against the real server. The same scenarios as `AccountServerTests.swift`, and the ways a network fails.

mod support;

use std::{
    net::SocketAddr,
    path::PathBuf,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU32, AtomicUsize, Ordering},
    },
    time::{Duration, Instant},
};

use support::*;
use tiptop_account::{AccountLog, Change, Entry, Id, Platform, Record, entry_message};
use tiptop_engine::{message::MessageType, *};
use tiptop_server::{Config, serve};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    sync::{oneshot, watch},
};

// MARK: A server, and what can go wrong on the way to it

struct Server {
    /// What the apps use. It leads to the real server through [`pass`].
    url: String,
    /// The real one.
    address: SocketAddr,
    database: PathBuf,
    network: Arc<Network>,
    stop: Option<oneshot::Sender<()>>,
}

#[derive(Default)]
struct Network {
    /// Every connection breaks, and new ones fail.
    is_down: watch::Sender<bool>,
    /// Something else answers in the server's place.
    is_misdirected: AtomicBool,
    /// The same with this status, such as `403 Forbidden`.
    says: Mutex<Option<&'static str>>,
    /// Something in between refuses new entries, and lets everything else through.
    refuses_entries: AtomicBool,
    /// The same for every look at the list, in the server's own form.
    refuses_looks: AtomicBool,
    /// The first line of every request, and what it says about the app.
    heard: Mutex<Vec<(String, Option<String>)>>,
    /// The same for a "no" to a request.
    refuses_declines: AtomicBool,
    /// This many replies to new entries get lost after the server acted on them.
    lose_replies: AtomicU32,
    /// For the next new entry.
    hold_reply: Mutex<Option<HeldReply>>,
}

/// The server has acted, but whoever asked doesn't hear it yet.
struct HeldReply {
    is_there: oneshot::Sender<()>,
    go: oneshot::Receiver<()>,
}

impl Server {
    async fn start() -> Self {
        static COUNT: AtomicU32 = AtomicU32::new(0);
        let count = COUNT.fetch_add(1, Ordering::Relaxed);
        let name = format!("tiptop-engine-{}-{count}.db", std::process::id());
        let database = std::env::temp_dir().join(name);
        let mut config = Config::new(vec!["127.0.0.1".into()], database.clone());
        config.test_provider = true;
        config.loose_limits = true;
        let real = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = real.local_addr().unwrap();
        let (stop, stopped) = oneshot::channel::<()>();
        tokio::spawn(serve(real, config, async { drop(stopped.await) }));

        let (url, network) = Self::way_to(address).await;
        Server {
            url,
            address,
            database,
            network,
            stop: Some(stop),
        }
    }

    /// A network of its own, for a device that has trouble while the others don't.
    async fn way_to(address: SocketAddr) -> (String, Arc<Network>) {
        let front = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", front.local_addr().unwrap());
        let network = Arc::new(Network::default());
        let own = network.clone();
        tokio::spawn(async move {
            while let Ok((app, _)) = front.accept().await {
                tokio::spawn(pass(app, address, own.clone()));
            }
        });
        (url, network)
    }

    /// Changes the database behind the server's back, as a dishonest server would.
    fn sql(&self, sql: &str) {
        let database = rusqlite::Connection::open(&self.database).unwrap();
        database.execute_batch(sql).unwrap();
    }

    /// From now on something in between answers everything with this, also on the connections there are. `None`: the server again.
    fn says(&self, status: Option<&'static str>) {
        *self.network.says.lock().unwrap() = status;
        self.network.is_down.send_replace(true);
        self.network.is_down.send_replace(false);
    }

    /// The request of this device, as the server has it: its id, its commitment, and the nonce and record it revealed.
    fn join_of(&self, device: &Machine) -> [Option<Vec<u8>>; 4] {
        let database = rusqlite::Connection::open(&self.database).unwrap();
        let sql = format!(
            "SELECT id, commitment, reveal_nonce, reveal_device FROM joins WHERE device = X'{}'",
            device.id()
        );
        let read = |row: &rusqlite::Row| Ok([row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?]);
        database.query_row(&sql, [], read).unwrap()
    }

    /// How many changes the lists have in all.
    fn count_entries(&self) -> i64 {
        let database = rusqlite::Connection::open(&self.database).unwrap();
        let count = database.query_row("SELECT count(*) FROM entries", [], |row| row.get(0));
        count.unwrap()
    }

    /// From now on this is the account's list.
    fn shows(&self, log: &AccountLog) {
        let hex = |bytes: &[u8]| -> String { bytes.iter().map(|b| format!("{b:02x}")).collect() };
        let account = log.account();
        let mut sql = format!("BEGIN; DELETE FROM entries WHERE account = X'{account}';");
        for (number, entry) in log.entries().iter().enumerate() {
            sql += &format!(
                "INSERT INTO entries VALUES (X'{account}', {number}, X'{}', X'{}', X'{}');",
                hex(&entry.body),
                hex(&entry.signer),
                hex(&entry.signature),
            );
        }
        self.sql(&(sql + "COMMIT;"));
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        drop(self.stop.take());
        for end in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{}{end}", self.database.display()));
        }
    }
}

async fn pass(mut app: TcpStream, server: SocketAddr, network: Arc<Network>) {
    let mut down = network.is_down.subscribe();
    if *down.borrow_and_update() {
        return;
    }
    if network.is_misdirected.load(Ordering::SeqCst) {
        let _ = app.read(&mut [0; 4096]).await;
        let page = "HTTP/1.1 404 Not Found\r\ncontent-length: 3\r\nconnection: close\r\n\r\nno!";
        let _ = app.write_all(page.as_bytes()).await;
        return;
    }
    let says = *network.says.lock().unwrap();
    if let Some(status) = says {
        let _ = app.read(&mut [0; 4096]).await;
        let body = r#"{"error":"blocked"}"#;
        let length = body.len();
        let page = format!(
            "HTTP/1.1 {status}\r\ncontent-length: {length}\r\nconnection: close\r\n\r\n{body}"
        );
        let _ = app.write_all(page.as_bytes()).await;
        return;
    }
    let mut server = TcpStream::connect(server).await.unwrap();
    let (mut from_app, mut from_server) = (vec![0; 64 * 1024], vec![0; 64 * 1024]);
    let (mut is_lost, mut held) = (false, None);
    loop {
        tokio::select! {
            count = app.read(&mut from_app) => {
                let Ok(count @ 1..) = count else { return };
                if let Ok(head) = std::str::from_utf8(&from_app[..count])
                    && let Some((line, rest)) = head.split_once(" HTTP/1.1\r\n")
                {
                    let mut says = rest.lines().filter_map(|line| line.split_once(": "));
                    let named = says.find(|(name, _)| name.eq_ignore_ascii_case("tiptop-app"));
                    let version = named.map(|(_, value)| value.to_owned());
                    network.heard.lock().unwrap().push((line.into(), version));
                    let is_look = ["GET /v1/entries", "GET /v1/joins"].iter().any(|look| line.starts_with(look));
                    if is_look && network.refuses_looks.load(Ordering::SeqCst) {
                        let page = "HTTP/1.1 403 Forbidden\r\ncontent-length: 19\r\nconnection: close\r\n\r\n{\"error\":\"blocked\"}";
                        let _ = app.write_all(page.as_bytes()).await;
                        return;
                    }
                }
                let is_no = from_app[..count].starts_with(b"POST /v1/joins/")
                    && from_app[..count].windows(9).any(|part| part == b"/decline ");
                if is_no && network.refuses_declines.load(Ordering::SeqCst) {
                    let page = "HTTP/1.1 403 Forbidden\r\ncontent-length: 3\r\nconnection: close\r\n\r\nno!";
                    let _ = app.write_all(page.as_bytes()).await;
                    return;
                }
                if from_app[..count].starts_with(b"POST /v1/entries") {
                    if network.refuses_entries.load(Ordering::SeqCst) {
                        let page = "HTTP/1.1 403 Forbidden\r\ncontent-length: 3\r\nconnection: close\r\n\r\nno!";
                        let _ = app.write_all(page.as_bytes()).await;
                        return;
                    }
                    let lose = network.lose_replies.try_update(Ordering::SeqCst, Ordering::SeqCst, |left| left.checked_sub(1));
                    is_lost = lose.is_ok();
                    held = network.hold_reply.lock().unwrap().take();
                }
                if server.write_all(&from_app[..count]).await.is_err() { return }
            }
            count = server.read(&mut from_server) => {
                let Ok(count @ 1..) = count else { return };
                if let Some(HeldReply { is_there, go }) = held.take() {
                    let _ = is_there.send(());
                    let _ = go.await;
                }
                if is_lost || app.write_all(&from_server[..count]).await.is_err() { return }
            }
            _ = down.changed() => return,
        }
    }
}

// MARK: Devices

/// One pretend device with everything an app has.
struct Machine {
    name: String,
    platform: DevicePlatform,
    viewer_key: Arc<SoftwareKey>,
    device_key: Arc<SoftwareKey>,
    storage: Arc<Memory>,
    hosts: Arc<PeerStore>,
    trusted: Arc<PeerStore>,
    calls: Arc<Mutex<Vec<RelayStream>>>,
    news: Arc<News>,
    account: AccountService,
}

#[derive(Default)]
struct News(AtomicUsize);

impl AccountEvents for News {
    fn changed(&self) -> Result<(), PlatformError> {
        self.0.fetch_add(1, Ordering::SeqCst);
        Ok(())
    }
}

impl Machine {
    /// No to the request on the screen.
    fn decline(&self) {
        if let Some(request) = self.state().request {
            self.account.decline(request.id);
        }
    }
    fn new(server: &Server, name: &str, platform: DevicePlatform) -> Self {
        let keys = (SoftwareKey::new(), SoftwareKey::new());
        Self::with(server, name, platform, keys, Arc::default())
    }

    fn with(
        server: &Server,
        name: &str,
        platform: DevicePlatform,
        keys: (Arc<SoftwareKey>, Arc<SoftwareKey>),
        storage: Arc<Memory>,
    ) -> Self {
        Self::at(&server.url, name, platform, keys, storage)
    }

    fn at(
        url: &str,
        name: &str,
        platform: DevicePlatform,
        (viewer_key, device_key): (Arc<SoftwareKey>, Arc<SoftwareKey>),
        storage: Arc<Memory>,
    ) -> Self {
        let hosts = Arc::new(PeerStore::hosts(storage.clone()).unwrap());
        let trusted = Arc::new(PeerStore::devices(storage.clone()).unwrap());
        let (calls, news) = (Arc::new(Mutex::new(vec![])), Arc::new(News::default()));
        let account = AccountService::new(AccountSetup {
            server: url.into(),
            name: name.into(),
            platform,
            look: Some("laptop-pro".into()),
            version: "0.26.1229".into(),
            build: 1061,
            key: viewer_key.clone(),
            device_key: device_key.clone(),
            storage: storage.clone(),
            hosts: hosts.clone(),
            devices: trusted.clone(),
            events: news.clone(),
            called: {
                let calls = calls.clone();
                Arc::new(move |stream| calls.lock().unwrap().push(stream))
            },
        })
        .unwrap();
        Self {
            name: name.into(),
            platform,
            viewer_key,
            device_key,
            storage,
            hosts,
            trusted,
            calls,
            news,
            account,
        }
    }

    /// The list it has verified and kept.
    fn list(&self) -> AccountLog {
        let saved = self.storage.0.lock().unwrap()["account"].clone();
        let saved: serde_json::Value = serde_json::from_slice(&saved).unwrap();
        let account = saved["account"].as_str().unwrap().parse().unwrap();
        let entries: Vec<Entry> = serde_json::from_value(saved["entries"].clone()).unwrap();
        AccountLog::read(account, entries).unwrap()
    }

    fn record(&self) -> Vec<u8> {
        let id = Id::of(&public(&self.device_key));
        self.list().device(id).unwrap().bytes.clone()
    }

    /// Everything but its keys is gone.
    fn wiped(self, server: &Server) -> Self {
        let keys = (self.viewer_key.clone(), self.device_key.clone());
        Self::with(server, &self.name, self.platform, keys, Arc::default())
    }

    /// As if the app was quit and opened again.
    fn restarted(self, server: &Server) -> Self {
        let keys = (self.viewer_key.clone(), self.device_key.clone());
        let (name, platform, storage) = (self.name.clone(), self.platform, self.storage.clone());
        drop(self);
        Self::with(server, &name, platform, keys, storage)
    }

    /// The same, but with another viewer key, as after Windows Hello was set up again.
    fn restarted_with(self, server: &Server, viewer_key: Arc<SoftwareKey>) -> Self {
        let keys = (viewer_key, self.device_key.clone());
        let (name, platform, storage) = (self.name.clone(), self.platform, self.storage.clone());
        drop(self);
        Self::with(server, &name, platform, keys, storage)
    }

    fn id(&self) -> String {
        self.peer().id()
    }
    /// How this machine looks in another one's `hosts`.
    fn peer(&self) -> Peer {
        Peer {
            key: self.device_key.public(),
            name: self.name.clone(),
            added: 0,
            device_key: None,
            look: None,
            system: match self.platform {
                DevicePlatform::Mac => Some(HostSystem::Mac),
                DevicePlatform::Windows => Some(HostSystem::Windows),
                DevicePlatform::Linux => Some(HostSystem::Linux),
                DevicePlatform::Ios | DevicePlatform::Android => None,
            },
            from_account: true,
        }
    }
    fn state(&self) -> AccountState {
        self.account.state()
    }
    fn phase(&self) -> AccountPhase {
        self.state().phase
    }
    fn is_out(&self) -> bool {
        self.phase() == AccountPhase::SignedOut
    }
    fn sees(&self, other: &Machine) -> Option<AccountDevice> {
        let mut devices = self.state().devices.into_iter();
        devices.find(|device| device.id == other.id())
    }
    fn names(&self) -> Vec<String> {
        let devices = self.state().devices.into_iter();
        devices.map(|device| device.name).collect()
    }
    async fn sign_in(&self, person: &str) {
        self.account
            .sign_in("test".into(), Arc::new(Test(person.into())))
            .await;
    }
}

/// Signs in as anyone.
struct Test(String);

#[async_trait::async_trait]
impl IdTokens for Test {
    async fn ask(&self, nonce: String) -> Result<String, PlatformError> {
        Ok(test_id_token(self.0.clone(), nonce))
    }
}

struct Refuses(PlatformError);

#[async_trait::async_trait]
impl IdTokens for Refuses {
    async fn ask(&self, _: String) -> Result<String, PlatformError> {
        Err(self.0.clone())
    }
}

/// Generous, because other builds may keep this computer busy.
async fn until(what: &str, check: impl Fn() -> bool) {
    let end = Instant::now() + Duration::from_secs(60);
    while !check() {
        assert!(Instant::now() < end, "never happened: {what}");
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
}

const WAITING: AccountPhase = AccountPhase::Waiting { code: None };
/// A recovery code like any other, but nobody's.
const WRONG: &str = "00000-00000-00000-00000-00000";

async fn first(server: &Server, name: &str) -> (Machine, String) {
    let machine = Machine::new(server, name, DevicePlatform::Mac);
    machine.sign_in("me").await;
    let state = machine.state();
    assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
    let code = state.recovery_code.unwrap().join("-");
    machine.account.recovery_code_saved();
    until("the first device connects", || machine.state().is_connected).await;
    (machine, code)
}

fn public(key: &SoftwareKey) -> [u8; 65] {
    key.public().try_into().unwrap()
}

fn append(log: &mut AccountLog, change: &Change, by: &SoftwareKey) {
    let body = log.write(change, 0);
    let entry = Entry {
        signer: public(by),
        signature: by.signature(&entry_message(&body)).try_into().unwrap(),
        body,
    };
    log.append(entry).unwrap();
}

/// Everything the person does on both sides, up to the two codes.
async fn compare(new: &Machine, old: &Machine) {
    new.sign_in("me").await;
    both_see_the_code(new, old).await;
}

async fn both_see_the_code(new: &Machine, old: &Machine) {
    assert_eq!((new.phase(), new.state().problem), (WAITING, None));
    until("the request arrives", || old.state().request.is_some()).await;
    let request = old.state().request.unwrap();
    assert!(
        request.name.is_none() && request.code.is_none(),
        "nothing is shown before the person chose to look"
    );
    assert_eq!(old.state().problem, None);
    old.account.look(request.id).await;
    until("the old device shows a code", || {
        old.state().request.is_some_and(|new| new.code.is_some())
    })
    .await;
    until("the new device shows a code", || new.phase() != WAITING).await;
}

async fn add(new: &Machine, old: &Machine) {
    compare(new, old).await;
    let request = old.state().request.unwrap();
    assert_eq!(new.phase(), AccountPhase::Waiting { code: request.code });
    assert_eq!(request.name.as_ref(), Some(&new.name));
    old.account.approve().await;
    assert_eq!((old.state().request, old.state().problem), (None, None));
    // Approved there, but the person here hasn't said the codes match, so this device believes nothing yet.
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(new.phase() != AccountPhase::Active && new.hosts.all().is_empty());
    // Whoever says so has to be the owner of this device: everyone on that account will be able to open it.
    let asked = new.viewer_key.used();
    new.viewer_key.is_dismissed.store(true, Ordering::SeqCst);
    assert!(!new.account.codes_match().await);
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(new.phase() != AccountPhase::Active && new.trusted.all().is_empty());
    assert_eq!(new.state().problem, None);
    new.viewer_key.is_dismissed.store(false, Ordering::SeqCst);
    assert!(new.account.codes_match().await);
    assert_eq!(new.viewer_key.used(), asked + 2);
    until("the new device is on the account", || {
        new.phase() == AccountPhase::Active
    })
    .await;
}

fn host(machine: &Machine) -> HostAuthenticator {
    HostAuthenticator {
        viewer_key: machine.viewer_key.clone(),
        key: machine.device_key.clone(),
        name: machine.name.clone(),
        look: None,
        system: None,
        devices: machine.trusted.clone(),
        pin: no_pin(),
        prompts: Owner::new(PairingAnswer::Closed, Duration::ZERO),
        visits: None,
        timeout: Duration::from_secs(60),
    }
}

fn viewer(machine: &Machine, key: Arc<SoftwareKey>) -> ViewerAuthenticator {
    ViewerAuthenticator {
        key,
        device_key: machine.device_key.clone(),
        name: machine.name.clone(),
        hosts: machine.hosts.clone(),
        devices: machine.trusted.clone(),
        pin: no_pin(),
        prompts: Person::new(Some(false), []),
        timeout: Duration::from_secs(60),
    }
}

// MARK: What must work

#[tokio::test(flavor = "multi_thread")]
async fn devices_find_each_other_and_open_through_the_relay() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let phone = Machine::new(&server, "Phone", DevicePlatform::Android);
    let asked = mac.viewer_key.used();
    add(&phone, &mac).await;
    assert_eq!(
        mac.viewer_key.used(),
        asked + 1,
        "approving takes one biometric"
    );
    let known = mac.trusted.peer(&phone.viewer_key.public()).unwrap();
    assert_eq!(known.device_key, Some(phone.device_key.public()));
    let found = phone.hosts.peer(&mac.device_key.public()).unwrap();
    assert_eq!(
        (found.name.as_str(), found.from_account),
        ("Studio", true),
        "it shows up by itself"
    );
    assert_eq!(found.look.as_deref(), Some("laptop-pro"));
    assert!(mac.hosts.all().is_empty(), "a phone can't be opened");

    until("the phone connects", || phone.state().is_connected).await;
    assert!(!phone.sees(&mac).unwrap().is_hosting && !phone.account.is_ready(&mac.id()));
    assert_eq!(
        phone.account.relay(&mac.id()).await.err(),
        Some(Error::Away),
        "remote access is off"
    );
    mac.account.set_hosting(true);
    until("the phone sees that remote access is on", || {
        phone.account.is_ready(&mac.id())
    })
    .await;

    for attempt in 1..=2 {
        let before = phone.viewer_key.used();
        let near = phone.account.relay(&mac.id()).await.unwrap();
        let (viewer, key) = (
            viewer(&phone, phone.viewer_key.clone()),
            mac.device_key.public(),
        );
        let opening =
            tokio::spawn(async move { viewer.authenticate(near, &Picked::Known(key)).await });
        until("the Mac is called", || {
            !mac.calls.lock().unwrap().is_empty()
        })
        .await;
        let call = mac.calls.lock().unwrap().remove(0);
        let opened = host(&mac).authenticate(call).await.unwrap();
        assert_eq!(opened.peer.name, "Phone");
        assert_eq!(
            phone.viewer_key.used(),
            before + 1,
            "open {attempt} asks again"
        );
        let mut far = opened.into_channel();
        let mut near = opening.await.unwrap().unwrap().into_channel();
        // Bigger than one relay message, both ways, in order.
        let mut picture = vec![0; 300_000];
        getrandom::fill(&mut picture).unwrap();
        for _ in 0..5 {
            far.sender.send(MessageType::VideoFrame, &picture).unwrap();
        }
        for _ in 0..5 {
            assert_eq!(near.receiver.receive().await.unwrap().1, picture);
        }
        near.sender.send(MessageType::Ping, b"tap").unwrap();
        assert_eq!(far.receiver.receive().await.unwrap().1, b"tap"[..]);
        near.sender.close();
        assert!(far.receiver.receive().await.is_err());
    }
    assert!(phone.news.0.load(Ordering::SeqCst) > 0);
}

/// The lists of all three come from the real account.
#[tokio::test(flavor = "multi_thread")]
async fn a_pin_set_on_one_device_reaches_all_that_have_its_signer_on_the_list() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let phone = Machine::new(&server, "Phone", DevicePlatform::Android);
    let pc = Machine::new(&server, "Office", DevicePlatform::Windows);
    for new in [&phone, &pc] {
        add(new, &mac).await;
    }
    until("the phone knows both computers", || {
        phone.hosts.all().len() == 2 && phone.trusted.all().len() == 2
    })
    .await;
    let open = async |by: &Machine, brings: &Arc<PinStore>, to: &Machine, has: &Arc<PinStore>| {
        let host = HostAuthenticator {
            pin: has.clone(),
            ..host(to)
        };
        let viewer = ViewerAuthenticator {
            pin: brings.clone(),
            ..viewer(by, by.viewer_key.clone())
        };
        let (near, far) = tokio::io::duplex(1 << 16);
        let picked = Picked::Known(to.device_key.public());
        let (host, viewer) =
            tokio::join!(host.authenticate(far), viewer.authenticate(near, &picked));
        assert_eq!((host.err(), viewer.err()), (None, None));
    };
    let (on_mac, on_phone, on_pc) = (no_pin(), no_pin(), no_pin());
    let change = on_mac.change(&*mac.viewer_key).await.unwrap();
    change.finish("246810").unwrap();
    open(&phone, &on_phone, &mac, &on_mac).await;
    assert_eq!(on_phone.record(), on_mac.record());
    open(&phone, &on_phone, &pc, &on_pc).await;
    assert_eq!(on_pc.record(), on_mac.record());

    // The device where it was set is taken off the list.
    phone.account.remove(mac.id()).await;
    until("the PC hears of it", || pc.trusted.all().len() == 1).await;
    let new = no_pin();
    open(&phone, &on_phone, &pc, &new).await;
    assert!(on_phone.is_set() && !new.is_set());
    let change = on_phone.change(&*phone.viewer_key).await.unwrap();
    change.finish("135790").unwrap();
    for old in [&on_pc, &new] {
        open(&phone, &on_phone, &pc, old).await;
        assert_eq!(old.record(), on_phone.record());
    }
}

/// The person may take a while to say that the codes match, and by then the server has nothing new to tell.
#[tokio::test(flavor = "multi_thread")]
async fn a_new_device_sees_at_once_who_is_online() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    mac.account.set_hosting(true);
    let phone = Machine::new(&server, "Phone", DevicePlatform::Android);
    compare(&phone, &mac).await;
    mac.account.approve().await;
    tokio::time::sleep(Duration::from_secs(5)).await;
    assert!(phone.account.codes_match().await);
    until("it is added", || phone.phase() == AccountPhase::Active).await;
    let added = Instant::now();
    until("it sees that the Mac is on", || {
        phone.sees(&mac).is_some_and(|mac| mac.is_hosting)
    })
    .await;
    // Without asking, the next look would be a minute after the last one.
    assert!(added.elapsed() < Duration::from_secs(20));
}

/// It says so when it connects, which is before anyone approved it, and again on every new connection.
#[tokio::test(flavor = "multi_thread")]
async fn a_computer_that_is_on_is_seen_as_soon_as_it_is_added_and_after_every_break() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let pc = Machine::new(&server, "Office", DevicePlatform::Windows);
    pc.account.set_hosting(true);
    compare(&pc, &mac).await;
    until("the PC is connected", || pc.state().is_connected).await;
    assert_eq!(mac.sees(&pc), None);
    let sees_it_on = || {
        mac.sees(&pc)
            .is_some_and(|pc| pc.is_online && pc.is_hosting)
    };
    mac.account.approve().await;
    let added = Instant::now();
    until("the Mac sees that it is on", sees_it_on).await;
    assert!(added.elapsed() < Duration::from_secs(20));
    assert!(pc.account.codes_match().await);
    until("it is added", || pc.phase() == AccountPhase::Active).await;

    for _ in 0..2 {
        server.network.is_down.send_replace(true);
        until("both notice", || {
            !mac.state().is_connected && !pc.state().is_connected && !sees_it_on()
        })
        .await;
        server.network.is_down.send_replace(false);
        // What the Mac shows may still be from before. The server only relays to a computer that said so on this connection.
        let back = Instant::now();
        while mac.account.relay(&pc.id()).await.is_err() {
            assert!(back.elapsed() < Duration::from_secs(20), "it never said so");
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        until("the Mac sees it again", sees_it_on).await;
    }
}

/// What answers at an address. Returns its port.
async fn answering<F: Future<Output = ()> + Send + 'static>(
    answer: impl Fn(TcpStream) -> F + Send + 'static,
) -> u16 {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    tokio::spawn(async move {
        while let Ok((stream, _)) = listener.accept().await {
            tokio::spawn(answer(stream));
        }
    });
    port
}

/// What an app does: this network first, else the relay. Only the computer with the stored key counts, on either way.
#[tokio::test(flavor = "multi_thread")]
async fn the_nearest_way_with_the_stored_key_is_taken() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let phone = Machine::new(&server, "Phone", DevicePlatform::Android);
    add(&phone, &mac).await;
    let (id, key) = (mac.id(), mac.device_key.public());
    let relay = || Some((&phone.account, id.as_str()));
    let to = |port| Some(("127.0.0.1", port));

    let closed = {
        let other = TcpListener::bind("127.0.0.1:0").await.unwrap();
        other.local_addr().unwrap().port()
    };
    let as_host = |host: HostAuthenticator| {
        let host = Arc::new(host);
        answering(move |stream| {
            let host = host.clone();
            async move { drop(host.authenticate(stream).await) }
        })
    };
    let near = as_host(host(&mac)).await;
    let another = as_host(HostAuthenticator {
        viewer_key: SoftwareKey::new(),
        key: SoftwareKey::new(),
        ..host(&mac)
    })
    .await;
    let silent = answering(|stream| async move {
        tokio::time::sleep(Duration::from_secs(60)).await;
        drop(stream);
    })
    .await;
    let nonsense = answering(|mut stream| async move {
        let _ = stream.write_all(&[7; 200]).await;
    })
    .await;

    // Without a relay.
    assert_eq!(reach(&key, None, relay()).await.err(), Some(Error::Away));
    let refused = reach(&key, to(closed), relay()).await.err();
    assert_eq!(refused, Some(Error::NotRunning));
    for port in [another, nonsense] {
        let error = reach(&key, to(port), relay()).await.err();
        assert_eq!(error, Some(Error::HostNotGenuine));
    }
    assert!(reach(&key, to(near), relay()).await.is_ok());
    assert!(phone.hosts.peer(&key).is_some(), "it stays on the list");

    mac.account.set_hosting(true);
    until("the phone sees that remote access is on", || {
        phone.account.is_ready(&id)
    })
    .await;
    let (calls, called) = (mac.calls.clone(), Arc::new(AtomicUsize::new(0)));
    let (count, far) = (called.clone(), Arc::new(host(&mac)));
    tokio::spawn(async move {
        loop {
            let call = calls.lock().unwrap().pop();
            if let Some(call) = call {
                count.fetch_add(1, Ordering::SeqCst);
                let far = far.clone();
                tokio::spawn(async move { drop(far.authenticate(call).await) });
            }
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
    });
    let calls = || called.load(Ordering::SeqCst);
    let picked = Picked::Known(key.clone());
    let me = viewer(&phone, phone.viewer_key.clone());
    let ways = [
        None,
        to(closed),
        to(another),
        to(nonsense),
        to(silent),
        to(near),
    ];
    for address in ways {
        let (before, asked) = (calls(), phone.viewer_key.used());
        let begun = Instant::now();
        let met = reach(&key, address, relay()).await.unwrap();
        assert!(begun.elapsed() < Duration::from_secs(6), "{address:?}");
        assert_eq!(phone.viewer_key.used(), asked, "nobody is asked before");
        let opened = me.open(met, &picked).await.unwrap();
        assert_eq!(phone.viewer_key.used(), asked + 1, "and then once");
        let through_relay = address != to(near);
        assert_eq!(calls(), before + usize::from(through_relay), "{address:?}");
        let knows = opened.into_channel().sender.is_relayed();
        assert_eq!(knows, through_relay, "{address:?}");
    }

    // A no is a no.
    let before = calls();
    phone.viewer_key.is_dismissed.store(true, Ordering::SeqCst);
    let met = reach(&key, to(near), relay()).await.unwrap();
    let no = me.open(met, &picked).await.err();
    assert_eq!((no, calls()), (Some(Error::Cancelled), before));

    // Through the relay the key counts just the same.
    let other = SoftwareKey::new().public();
    let error = reach(&other, None, relay()).await.err();
    assert_eq!(error, Some(Error::HostNotGenuine));
    // A device this one doesn't know isn't looked for.
    let stranger = "0".repeat(32);
    let nobody = reach(&key, None, Some((&phone.account, &stranger))).await;
    assert_eq!(nobody.err(), Some(Error::Away));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_stranger_on_the_relay_gets_nowhere() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let phone = Machine::new(&server, "Phone", DevicePlatform::Android);
    add(&phone, &mac).await;
    mac.account.set_hosting(true);
    until("the phone sees that remote access is on", || {
        phone.account.is_ready(&mac.id())
    })
    .await;
    let near = phone.account.relay(&mac.id()).await.unwrap();
    let (thief, key) = (viewer(&phone, SoftwareKey::new()), mac.device_key.public());
    let opening = tokio::spawn(async move { thief.authenticate(near, &Picked::Known(key)).await });
    until("the Mac is called", || {
        !mac.calls.lock().unwrap().is_empty()
    })
    .await;
    let call = mac.calls.lock().unwrap().remove(0);
    assert!(host(&mac).authenticate(call).await.is_err());
    let refused = Error::Denied {
        reason: tiptop_engine::message::DenialReason::UnknownDevice,
    };
    assert_eq!(
        opening.await.unwrap().err(),
        Some(refused),
        "and hears why, through the relay"
    );

    // Someone else's account can't even call.
    let other = Machine::new(&server, "Other", DevicePlatform::Mac);
    other.sign_in("someone else").await;
    assert_eq!(
        other.account.relay(&mac.id()).await.err(),
        Some(Error::Away)
    );
    assert!(mac.calls.lock().unwrap().is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_removed_device_is_out_at_once_and_can_come_back() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    // Paired by hand, and none of the account's business.
    mac.trusted
        .trust(&[9; 65], "Old phone".into(), None, None)
        .unwrap();
    let by_hand = |peers: &PeerStore| {
        let peers = peers.all().into_iter();
        peers
            .filter(|peer| !peer.from_account)
            .map(|peer| peer.name)
            .collect::<Vec<_>>()
    };
    add(&laptop, &mac).await;
    assert_eq!(mac.trusted.all().len(), 2);
    mac.account.remove(laptop.id()).await;
    assert_eq!(mac.state().problem, None);
    assert!(mac.hosts.all().is_empty() && mac.trusted.all().len() == 1);
    assert_eq!(by_hand(&mac.trusted), ["Old phone"]);
    until("the laptop notices", || laptop.is_out()).await;
    assert_eq!(laptop.state().problem, Some(AccountProblem::NotOnAccount));
    assert!(laptop.hosts.all().is_empty() && laptop.trusted.all().is_empty());
    assert_eq!(laptop.storage.0.lock().unwrap()["account"], b"null");

    add(&laptop, &mac).await;
    assert_eq!(laptop.names(), ["Studio", "Laptop"]);
    laptop.account.sign_out().await;
    assert_eq!(
        (laptop.phase(), laptop.state().problem),
        (AccountPhase::SignedOut, None)
    );
    until("the Mac notices", || mac.trusted.all().len() == 1).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn the_recovery_code_works_once_and_removes_everything_else() {
    let server = Server::start().await;
    let (lost, code) = first(&server, "Lost Mac").await;
    let new = Machine::new(&server, "New Mac", DevicePlatform::Mac);
    new.sign_in("me").await;
    for wrong in ["00000-00000-00000-00000-00000", "not a code"] {
        new.account.recover(wrong.into()).await;
        assert_eq!(
            (new.phase(), new.state().problem),
            (WAITING, Some(AccountProblem::WrongRecoveryCode))
        );
    }
    new.account.recover(code.to_lowercase()).await;
    let state = new.state();
    assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
    assert_ne!(state.recovery_code.unwrap().join("-"), code);
    assert_eq!(new.names(), ["New Mac"]);
    until("the lost Mac is out", || lost.is_out()).await;

    let thief = Machine::new(&server, "Thief", DevicePlatform::Mac);
    thief.sign_in("me").await;
    thief.account.recover(code).await;
    assert_eq!(
        thief.state().problem,
        Some(AccountProblem::WrongRecoveryCode)
    );
}

/// Whoever has the lost device can say no to the request, but not to the recovery code. Neither before it is typed, nor while its
/// owner is asked.
#[tokio::test(flavor = "multi_thread")]
async fn a_no_does_not_stop_a_recovery() {
    for is_before in [true, false] {
        let server = Server::start().await;
        let (lost, code) = first(&server, "Lost Mac").await;
        let lost = Arc::new(lost);
        let new = Arc::new(Machine::new(&server, "New Mac", DevicePlatform::Mac));
        new.sign_in("me").await;
        until("the request arrives", || lost.state().request.is_some()).await;
        let seen = Arc::new(Mutex::new(None));
        if is_before {
            lost.decline();
            until("the new Mac hears it", || new.state().request_ended).await;
            assert_eq!(new.state().problem, None);
            new.account.recover(WRONG.into()).await;
            let state = new.state();
            assert_eq!(
                (state.phase, state.problem, state.end_reason),
                (
                    WAITING,
                    Some(AccountProblem::WrongRecoveryCode),
                    Some(AccountProblem::Declined)
                )
            );
        } else {
            let (lost, own, seen) = (lost.clone(), new.clone(), seen.clone());
            *new.viewer_key.meanwhile.lock().unwrap() = Some(Box::pin(async move {
                lost.decline();
                tokio::time::sleep(Duration::from_secs(1)).await;
                *seen.lock().unwrap() = Some(own.state());
            }));
        }
        new.account.recover(code.clone()).await;
        if !is_before {
            let seen = seen.lock().unwrap().take().expect("nobody was asked");
            assert_eq!((seen.request_ended, seen.problem), (false, None));
            assert!(seen.is_owner_asked, "so the app doesn't offer to leave");
        }
        let state = new.state();
        assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
        assert!(!state.request_ended && state.end_reason.is_none() && state.request.is_none());
        assert!(!state.is_owner_asked);
        assert_ne!(state.recovery_code.unwrap().join("-"), code);
        until("the lost Mac is out", || lost.is_out()).await;
    }
}

/// The "no" is heard right after the wrong code. Both are true, and neither takes the other's place.
#[tokio::test(flavor = "multi_thread")]
async fn a_no_does_not_hide_that_the_code_was_wrong() {
    let server = Server::start().await;
    let (lost, _) = first(&server, "Lost Mac").await;
    let lost = Arc::new(lost);
    let new = Machine::new(&server, "New Mac", DevicePlatform::Mac);
    new.sign_in("me").await;
    until("the request arrives", || lost.state().request.is_some()).await;
    let other = lost.clone();
    *new.viewer_key.meanwhile.lock().unwrap() = Some(Box::pin(async move { other.decline() }));
    new.account.recover(WRONG.into()).await;
    until("the new Mac hears it", || new.state().request_ended).await;
    until("it knows that it is off", || !new.state().may_be_listed).await;
    let state = new.state();
    assert_eq!(state.problem, Some(AccountProblem::WrongRecoveryCode));
    assert_eq!(state.end_reason, Some(AccountProblem::Declined));
}

/// Whoever has the lost device says yes, and the codes are on the screen, or the person here already said that they match, or the
/// server has this device on the list. The recovery code works all the same, and removes that device.
#[tokio::test(flavor = "multi_thread")]
async fn a_yes_does_not_stop_a_recovery_either() {
    for (has_agreed, is_approved) in [(false, false), (true, false), (false, true)] {
        let server = Server::start().await;
        let (lost, code) = first(&server, "Lost Mac").await;
        let new = Machine::new(&server, "New Mac", DevicePlatform::Mac);
        compare(&new, &lost).await;
        if has_agreed {
            assert!(new.account.codes_match().await);
        }
        if is_approved {
            lost.account.approve().await;
            assert_eq!(lost.names(), ["Lost Mac", "New Mac"]);
        }
        let count = lost.names().len();
        new.account.recover(WRONG.into()).await;
        let state = new.state();
        assert_eq!(state.problem, Some(AccountProblem::WrongRecoveryCode));
        assert!(matches!(state.phase, AccountPhase::Waiting { .. }));
        // It leaves the list only for the right code.
        assert!(!state.request_ended && state.end_reason.is_none());
        assert_eq!(
            (lost.phase(), lost.names().len()),
            (AccountPhase::Active, count)
        );
        new.account.recover(code.clone()).await;
        let state = new.state();
        assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
        assert_ne!(state.recovery_code.unwrap().join("-"), code);
        assert_eq!(new.names(), ["New Mac"]);
        assert!(!state.request_ended && state.request.is_none());
        until("the lost Mac is out", || lost.is_out()).await;
    }
}

/// The device that said yes goes while the new one's owner is asked. If the new one left then as well, nobody would be on the list, and
/// the account would be lost.
#[tokio::test(flavor = "multi_thread")]
async fn the_last_device_never_leaves_an_empty_list() {
    let server = Server::start().await;
    let (lost, code) = first(&server, "Lost Mac").await;
    let lost = Arc::new(lost);
    let new = Machine::new(&server, "New Mac", DevicePlatform::Mac);
    compare(&new, &lost).await;
    lost.account.approve().await;
    let other = lost.clone();
    *new.viewer_key.meanwhile.lock().unwrap() =
        Some(Box::pin(async move { other.account.sign_out().await }));
    new.account.recover(code.clone()).await;
    assert!(lost.is_out());
    let state = new.state();
    assert!(matches!(state.phase, AccountPhase::Waiting { .. }) && !state.request_ended);
    assert!(
        matches!(state.problem, Some(AccountProblem::Server { .. })),
        "{:?}",
        state.problem
    );
    // Now it is the only one, so the list is its own.
    new.account.recover(code.clone()).await;
    let state = new.state();
    assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
    assert_eq!(new.names(), ["New Mac"]);
    assert_ne!(state.recovery_code.unwrap().join("-"), code);
}

/// The yes comes while the owner is asked for the recovery. They aren't asked twice, and don't hear that the code is wrong.
#[tokio::test(flavor = "multi_thread")]
async fn a_yes_during_the_question_does_not_make_the_code_wrong() {
    let server = Server::start().await;
    let (lost, code) = first(&server, "Lost Mac").await;
    let lost = Arc::new(lost);
    let new = Machine::new(&server, "New Mac", DevicePlatform::Mac);
    compare(&new, &lost).await;
    let (other, asked) = (lost.clone(), new.viewer_key.used());
    *new.viewer_key.meanwhile.lock().unwrap() =
        Some(Box::pin(async move { other.account.approve().await }));
    new.account.recover(code).await;
    let state = new.state();
    assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
    assert_eq!(new.names(), ["New Mac"]);
    assert_eq!(new.viewer_key.used(), asked + 1);
    until("the lost Mac is out", || lost.is_out()).await;
}

/// "Not now" while the owner is being asked: nothing is recovered, and the code still works.
#[tokio::test(flavor = "multi_thread")]
async fn leaving_ends_a_recovery() {
    let server = Server::start().await;
    let (lost, code) = first(&server, "Lost Mac").await;
    let new = Arc::new(Machine::new(&server, "New Mac", DevicePlatform::Mac));
    new.sign_in("me").await;
    let own = new.clone();
    *new.viewer_key.meanwhile.lock().unwrap() =
        Some(Box::pin(async move { own.account.cancel_joining() }));
    new.account.recover(code.clone()).await;
    assert_eq!((new.is_out(), new.state().problem), (true, None));
    assert_eq!(lost.phase(), AccountPhase::Active);
    new.sign_in("me").await;
    new.account.recover(code).await;
    assert_eq!(new.phase(), AccountPhase::Active);
}

/// The server took it, but this device never heard so, and its owner gave up. Nobody has seen the code that counts, so signing in
/// again makes another one.
#[tokio::test(flavor = "multi_thread")]
async fn leaving_after_the_server_agreed_loses_nothing() {
    let server = Server::start().await;
    let lose = |count| server.network.lose_replies.store(count, Ordering::SeqCst);
    let (lost, code) = first(&server, "Lost Mac").await;
    let new = Machine::new(&server, "New Mac", DevicePlatform::Mac);
    new.sign_in("me").await;
    // Or it finds out by itself.
    new.account.pause();
    lose(u32::MAX);
    new.account.recover(code.clone()).await;
    assert_eq!(new.phase(), WAITING);
    until("the server took it", || lost.is_out()).await;
    new.account.cancel_joining();
    lose(0);
    new.account.resume();
    new.sign_in("me").await;
    let state = new.state();
    assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
    assert_ne!(state.recovery_code.unwrap().join("-"), code);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_new_recovery_code_replaces_the_old_one() {
    let server = Server::start().await;
    let (mac, old) = first(&server, "Studio").await;
    mac.account.new_recovery_code().await;
    let new = mac.state().recovery_code.unwrap().join("");
    assert!(new != old.replace('-', "") && is_recovery_code(new.clone()));
    let next = Machine::new(&server, "Next", DevicePlatform::Linux);
    next.sign_in("me").await;
    next.account.recover(old).await;
    assert_eq!(
        next.state().problem,
        Some(AccountProblem::WrongRecoveryCode)
    );
    next.account.recover(new).await;
    assert_eq!(next.phase(), AccountPhase::Active);
}

#[tokio::test(flavor = "multi_thread")]
async fn saying_no_stops_the_new_device() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let stranger = Machine::new(&server, "Stranger", DevicePlatform::Mac);
    stranger.sign_in("me").await;
    until("the request arrives", || mac.state().request.is_some()).await;
    mac.decline();
    assert_eq!(mac.state().request, None);
    until("the stranger is told", || stranger.state().request_ended).await;
    assert_eq!(
        (stranger.phase(), stranger.state().problem),
        (WAITING, None)
    );
    assert_eq!(stranger.state().end_reason, Some(AccountProblem::Declined));
    assert!(!stranger.account.codes_match().await && mac.trusted.all().is_empty());

    // The other way round: the new device gives up, and the request goes away.
    stranger.account.cancel_joining();
    assert!(stranger.is_out() && !stranger.state().request_ended);
    stranger.sign_in("me").await;
    until("the request arrives", || mac.state().request.is_some()).await;
    stranger.account.cancel_joining();
    assert_eq!(
        (stranger.phase(), stranger.state().problem),
        (AccountPhase::SignedOut, None)
    );
    until("the request goes away", || mac.state().request.is_none()).await;
}

// MARK: A request that ends

/// An account with two devices, and a third that shows its code there. Who was there first, comes first.
async fn a_third(server: &Server) -> (Arc<Machine>, Machine, Arc<Machine>) {
    let (mac, _) = first(server, "Studio").await;
    let other = Machine::new(server, "Air", DevicePlatform::Mac);
    add(&other, &mac).await;
    let new = Machine::new(server, "Phone", DevicePlatform::Android);
    compare(&new, &mac).await;
    (Arc::new(mac), other, Arc::new(new))
}

/// The server has only the first two on the list, and they are untouched. The new one knows that, trusts nobody and still waits.
async fn only_the_new_one_is_off(mac: &Machine, other: &Machine, new: &Machine) {
    until("it knows that it is off", || !new.state().may_be_listed).await;
    until("it is off the list there", || {
        [mac, other]
            .iter()
            .all(|one| one.names() == ["Studio", "Air"])
    })
    .await;
    for one in [mac, other] {
        assert_eq!(
            (one.phase(), one.state().problem),
            (AccountPhase::Active, None)
        );
    }
    let state = new.state();
    assert_eq!((state.phase, state.problem), (WAITING, None));
    assert!(state.request_ended && !state.has_agreed && state.devices.is_empty());
    assert!(new.hosts.all().is_empty() && new.trusted.all().is_empty());
}

/// It is still signed in, and asking again needs no second sign-in. Nothing of the first request is used again.
#[tokio::test(flavor = "multi_thread")]
async fn a_no_on_the_new_device_ends_only_the_request() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let new = Machine::new(&server, "Phone", DevicePlatform::Android);
    new.account.refuse();
    new.account.ask_again().await;
    assert_eq!(new.state(), AccountState::default(), "nothing to say no to");
    new.sign_in("me").await;
    new.account.ask_again().await;
    both_see_the_code(&new, &mac).await;
    let (before, code) = (server.join_of(&new), new.phase());
    let id = mac.state().request.unwrap().id;
    assert!(!new.state().has_agreed);
    assert!(new.account.codes_match().await && new.state().has_agreed);

    new.account.refuse();
    let state = new.state();
    assert_eq!((state.phase, state.end_reason), (WAITING, None));
    assert!(state.request_ended && !state.has_agreed);
    until("the question goes away there", || {
        mac.state().request.is_none()
    })
    .await;
    until("it knows that it is off", || !new.state().may_be_listed).await;
    assert!(!new.account.codes_match().await && new.hosts.all().is_empty());
    assert_eq!(server.count_entries(), 1);

    // Twice at once is one request.
    let asked = new.viewer_key.used();
    tokio::join!(new.account.ask_again(), new.account.ask_again());
    assert!(!new.state().request_ended);
    both_see_the_code(&new, &mac).await;
    assert_ne!(mac.state().request.unwrap().id, id);
    assert_ne!(new.phase(), code);
    let after = server.join_of(&new);
    for part in 0..3 {
        assert!(
            before[part].is_some() && before[part] != after[part],
            "{part}"
        );
    }
    mac.account.approve().await;
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(
        new.phase() != AccountPhase::Active,
        "the yes to the first code counts for nothing"
    );
    assert_eq!(new.viewer_key.used(), asked);
    assert!(new.account.codes_match().await);
    until("it is added", || new.phase() == AccountPhase::Active).await;
    let state = new.state();
    assert!(!state.has_agreed && !state.request_ended && !state.may_be_listed);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_no_after_the_yes_there_leaves_the_list() {
    let server = Server::start().await;
    let (mac, other, new) = a_third(&server).await;
    let asked = new.viewer_key.used();
    mac.account.approve().await;
    assert_eq!(mac.names().len(), 3);
    new.account.refuse();
    assert!(new.state().may_be_listed, "not known yet");
    only_the_new_one_is_off(&mac, &other, &new).await;
    assert_eq!(new.viewer_key.used(), asked, "only its own key signs that");
    new.account.ask_again().await;
    both_see_the_code(&new, &mac).await;
    mac.account.approve().await;
    assert!(new.account.codes_match().await);
    until("it is added", || new.phase() == AccountPhase::Active).await;
}

/// They said yes there, nobody said anything here, and then it ended: by a no from there, or after its 10 minutes.
#[tokio::test(flavor = "multi_thread")]
async fn a_request_that_ends_after_the_yes_leaves_the_list() {
    for reason in [AccountProblem::Declined, AccountProblem::Expired] {
        let server = Server::start().await;
        let (mac, other, new) = a_third(&server).await;
        mac.account.approve().await;
        assert_eq!(mac.names().len(), 3);
        assert!(!new.state().request_ended);
        if reason == AccountProblem::Declined {
            let id = new.id();
            server.sql(&format!(
                "UPDATE joins SET declined = 1 WHERE device = X'{id}'"
            ));
        } else {
            new.account.set_join_life(Duration::ZERO);
        }
        until("the request ends", || new.state().request_ended).await;
        only_the_new_one_is_off(&mac, &other, &new).await;
        assert_eq!(new.state().end_reason, Some(reason));
        assert_eq!(server.count_entries(), 4, "it left once");
        new.account.set_join_life(Duration::from_secs(600));
        new.account.ask_again().await;
        both_see_the_code(&new, &mac).await;
        assert!(!new.state().request_ended && new.state().end_reason.is_none());
    }
}

/// It never says that it is off before it is, whoever answers in the server's place, and goes on by itself.
#[tokio::test(flavor = "multi_thread")]
async fn a_no_without_a_network_goes_on_trying() {
    let server = Server::start().await;
    let (mac, other, new) = a_third(&server).await;
    mac.account.approve().await;
    assert_eq!(mac.names().len(), 3);
    let unsure = |what: &str| {
        let state = new.state();
        assert!(state.may_be_listed && state.request_ended, "{what}");
        assert_eq!(state.phase, WAITING, "{what}");
        assert_eq!(server.count_entries(), 3, "{what}");
    };
    server.network.is_down.send_replace(true);
    new.account.refuse();
    tokio::time::sleep(Duration::from_millis(1500)).await;
    unsure("no network");
    for status in ["403 Forbidden", "401 Unauthorized", "404 Not Found"] {
        server.says(Some(status));
        // Asking again doesn't get through, starts the tries anew, and changes nothing about that.
        new.account.ask_again().await;
        assert!(new.state().problem.is_some(), "{status}");
        tokio::time::sleep(Duration::from_millis(1500)).await;
        unsure(status);
    }
    server.says(None);
    only_the_new_one_is_off(&mac, &other, &new).await;
}

/// Such as from a server that is newer than this app.
#[tokio::test(flavor = "multi_thread")]
async fn a_refusal_that_nobody_knows_changes_nothing() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Mac").await;
    let pc = Machine::new(&server, "PC", DevicePlatform::Windows);
    add(&pc, &mac).await;
    until("the PC connects", || pc.state().is_connected).await;
    let (list, trusted) = (pc.list(), pc.hosts.all());
    assert!(!trusted.is_empty());
    let is_as_before = |what: &str| {
        let state = pc.state();
        assert_eq!(
            (state.phase, state.problem),
            (AccountPhase::Active, None),
            "{what}"
        );
        assert_eq!(pc.list(), list, "{what}");
        assert_eq!(pc.hosts.all(), trusted, "{what}");
    };
    // The live connection stays, and only the looks are refused.
    let looks = || {
        let heard = server.network.heard.lock().unwrap();
        (heard.iter())
            .filter(|(line, _)| line.starts_with("GET /v1/entries"))
            .count()
    };
    let sees_mac = |is_online| {
        let devices = pc.state().devices;
        (devices.iter()).any(|one| one.name == "Mac" && one.is_online == is_online)
    };
    mac.account.pause();
    until("the PC sees it go", || sees_mac(false)).await;
    server.network.refuses_looks.store(true, Ordering::SeqCst);
    let before = looks();
    pc.account.look_again();
    tokio::time::sleep(Duration::from_secs(11)).await;
    let refused = looks() - before;
    assert!((2..=3).contains(&refused), "it looked {refused} times");
    assert!(pc.state().is_connected);
    is_as_before("a refused look");
    server.network.refuses_looks.store(false, Ordering::SeqCst);
    // In the middle of the long wait, a hint is enough.
    let hinted = Instant::now();
    mac.account.resume();
    until("the hint counts at once", || sees_mac(true)).await;
    assert!(hinted.elapsed() < Duration::from_secs(2));
    mac.account.pause();
    until("the PC sees it go again", || sees_mac(false)).await;
    // That look was a good one, so the waiting begins from the start.
    server.network.refuses_looks.store(true, Ordering::SeqCst);
    let before = looks();
    pc.account.look_again();
    // The second one comes after 4 to 6 seconds. Without the good look it would be 16. One more may be a hint of before.
    tokio::time::sleep(Duration::from_secs(10)).await;
    let refused = looks() - before;
    assert!((2..=3).contains(&refused), "it looked {refused} times");
    server.network.refuses_looks.store(false, Ordering::SeqCst);
    // Everything is refused: the new token, the live connection and the relay.
    server.says(Some("403 Forbidden"));
    until("it is offline", || !pc.state().is_connected).await;
    assert!(pc.account.relay(&mac.id()).await.is_err());
    tokio::time::sleep(Duration::from_secs(2)).await;
    is_as_before("everything refused");
    server.says(None);
    until("it is back", || pc.state().is_connected).await;
    is_as_before("back");
}

/// The next look by itself is the one that finds out that the server works again. A hint or a tap mustn't push it away.
#[tokio::test(flavor = "multi_thread")]
async fn asking_in_between_does_not_make_the_wait_longer() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Mac").await;
    until("it connects", || mac.state().is_connected).await;
    let looks = || {
        let heard = server.network.heard.lock().unwrap();
        (heard.iter())
            .filter(|(line, _)| line.starts_with("GET /v1/entries"))
            .count()
    };
    server.network.refuses_looks.store(true, Ordering::SeqCst);
    let began = Instant::now();
    for _ in 0..4 {
        let before = looks();
        mac.account.look_again();
        until("it looks at once", || looks() > before).await;
        // Its answer arrives, so the next one isn't the same look.
        tokio::time::sleep(Duration::from_millis(200)).await;
    }
    let before = looks();
    until("it looks by itself", || looks() > before).await;
    // 4 seconds, and up to 2 until it asks itself again. If all of them counted, it would be 32.
    let waited = began.elapsed();
    assert!(
        (4..12).contains(&waited.as_secs()),
        "it waited for {waited:?}"
    );
}

/// The same while a new device waits to be added. The request and its code stay, and it can still be added.
#[tokio::test(flavor = "multi_thread")]
async fn a_refusal_that_nobody_knows_does_not_end_a_request() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Mac").await;
    let (url, network) = Server::way_to(server.address).await;
    let keys = (SoftwareKey::new(), SoftwareKey::new());
    let pc = Machine::at(&url, "PC", DevicePlatform::Windows, keys, Arc::default());
    compare(&pc, &mac).await;
    let before = pc.state();
    assert!(matches!(
        before.phase,
        AccountPhase::Waiting { code: Some(_) }
    ));
    let looks = || {
        let heard = network.heard.lock().unwrap();
        (heard.iter())
            .filter(|(line, _)| line.starts_with("GET /v1/joins"))
            .count()
    };
    network.refuses_looks.store(true, Ordering::SeqCst);
    let looked = looks();
    pc.account.look_again();
    until("a look is refused", || looks() > looked).await;
    tokio::time::sleep(Duration::from_secs(1)).await;
    let state = pc.state();
    assert_eq!(state.phase, before.phase);
    assert_eq!((state.problem, state.end_reason), (None, None));
    assert!(!state.request_ended && pc.hosts.all().is_empty());
    network.refuses_looks.store(false, Ordering::SeqCst);
    mac.account.approve().await;
    assert!(pc.account.codes_match().await);
    until("it is added", || pc.phase() == AccountPhase::Active).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn only_the_sign_in_and_the_token_say_the_version() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Mac").await;
    until("it has looked", || mac.state().last_looked.is_some()).await;
    let heard = server.network.heard.lock().unwrap().clone();
    for path in [
        "POST /v1/signin",
        "POST /v1/token",
        "GET /v1/live",
        "GET /v1/entries",
    ] {
        assert!(
            heard.iter().any(|(line, _)| line.starts_with(path)),
            "{path}"
        );
    }
    for (line, version) in heard {
        let is_told = ["POST /v1/signin", "POST /v1/token"].contains(&line.as_str());
        let expected = is_told.then_some("mac 0.26.1229 1061");
        assert_eq!(version.as_deref(), expected, "{line}");
    }
}

/// The device there hasn't heard of the no, and says yes when this one already knows that it isn't on the list.
#[tokio::test(flavor = "multi_thread")]
async fn a_yes_that_lands_after_the_no_is_taken_back() {
    let server = Server::start().await;
    let (mac, other, new) = a_third(&server).await;
    until("it hears the server", || new.state().is_connected).await;
    mac.account.pause();
    new.account.refuse();
    until("it knows that it is off", || !new.state().may_be_listed).await;
    mac.account.approve().await;
    assert_eq!(mac.names().len(), 3);
    until("it has left", || server.count_entries() == 4).await;
    mac.account.resume();
    only_the_new_one_is_off(&mac, &other, &new).await;
}

/// The owner is being asked on the other device when the no comes, from either side. Their yes then adds nobody.
#[tokio::test(flavor = "multi_thread")]
async fn a_no_during_the_question_there_adds_nobody() {
    for is_from_there in [true, false] {
        let server = Server::start().await;
        let (mac, _) = first(&server, "Studio").await;
        let mac = Arc::new(mac);
        let new = Arc::new(Machine::new(&server, "Phone", DevicePlatform::Android));
        compare(&new, &mac).await;
        let (old, own) = (mac.clone(), new.clone());
        let was_adding = Arc::new(AtomicBool::new(false));
        let seen = was_adding.clone();
        *mac.viewer_key.meanwhile.lock().unwrap() = Some(Box::pin(async move {
            seen.store(old.state().is_adding, Ordering::SeqCst);
            if is_from_there {
                old.decline();
            } else {
                own.account.refuse();
            }
            until("the question goes away", || old.state().request.is_none()).await;
        }));
        mac.account.approve().await;
        assert!(was_adding.load(Ordering::SeqCst), "the app can see it");
        let state = mac.state();
        assert_eq!((state.request, state.problem), (None, None));
        assert!(!state.is_adding);
        assert_eq!((mac.names().len(), server.count_entries()), (1, 1));
        until("the new one hears it", || new.state().request_ended).await;
        assert_eq!(new.phase(), WAITING);
    }
}

/// "Cancel" signs out while it still takes itself off, and its owner signs in again at once. Before the removal got anywhere, and after
/// the server took it without this device hearing so.
#[tokio::test(flavor = "multi_thread")]
async fn cancel_while_it_takes_itself_off_leaves_a_clean_start() {
    for is_taken in [false, true] {
        let server = Server::start().await;
        let (mac, other, new) = a_third(&server).await;
        mac.account.approve().await;
        assert_eq!(mac.names().len(), 3);
        if is_taken {
            let ((is_there, arrives), (go, wait)) = (oneshot::channel(), oneshot::channel());
            *server.network.hold_reply.lock().unwrap() = Some(HeldReply { is_there, go: wait });
            new.account.refuse();
            arrives.await.unwrap();
            assert!(new.state().may_be_listed);
            new.account.cancel_joining();
            drop(go);
        } else {
            server.network.is_down.send_replace(true);
            new.account.refuse();
            tokio::time::sleep(Duration::from_millis(300)).await;
            assert!(new.state().may_be_listed);
            new.account.cancel_joining();
            server.network.is_down.send_replace(false);
        }
        assert_eq!(new.state(), nothing(new.state().stay));
        compare(&new, &mac).await;
        assert_eq!(server.count_entries(), 4, "it left once");
        until("only the new one is off", || {
            other.names() == ["Studio", "Air"]
        })
        .await;
        assert!(!new.state().may_be_listed && !new.state().request_ended);
        mac.account.approve().await;
        assert!(new.account.codes_match().await);
        until("it is added", || new.phase() == AccountPhase::Active).await;
        assert_eq!(new.names(), ["Studio", "Air", "Phone"]);
        assert_eq!(
            (mac.phase(), other.phase()),
            (AccountPhase::Active, AccountPhase::Active)
        );
    }
}

/// Signed out, with nothing to show.
fn nothing(stay: u64) -> AccountState {
    AccountState {
        stay,
        ..AccountState::default()
    }
}

/// Nobody pressed a button for it, so nothing shows, whatever the answer is.
#[tokio::test(flavor = "multi_thread")]
async fn the_address_for_notifications_never_shows_a_problem() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let new = Machine::new(&server, "Phone", DevicePlatform::Android);
    let address = || "cIdOfThisPhone-_12345A".to_string();
    let answer = new.account.set_push(address()).await;
    assert_eq!(answer, PushAnswer::Failed, "signed out");
    compare(&new, &mac).await;
    let answer = new.account.set_push(address()).await;
    assert_eq!(answer, PushAnswer::Failed, "not on the account");
    assert_eq!(new.account.unset_push().await, PushAnswer::Failed);
    assert_eq!(new.state().problem, None);

    // This server has no key from Google.
    let answer = mac.account.set_push(address()).await;
    assert_eq!(answer, PushAnswer::NotHere);
    assert_eq!(mac.account.unset_push().await, PushAnswer::Yes);
    server.network.is_down.send_replace(true);
    let answer = mac.account.set_push(address()).await;
    assert_eq!(answer, PushAnswer::Failed);
    assert_eq!(mac.account.unset_push().await, PushAnswer::Failed);
    server.network.is_down.send_replace(false);
    assert_eq!(mac.state().problem, None);
    assert_eq!(mac.phase(), AccountPhase::Active);
}

/// The server forgets the address when the device leaves, so the app has to notice also when it comes back to the same account.
#[tokio::test(flavor = "multi_thread")]
async fn each_stay_on_the_account_has_its_number() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let new = Machine::new(&server, "Phone", DevicePlatform::Android);
    add(&new, &mac).await;
    let stay = new.state().stay;
    new.account.pause();
    new.account.resume();
    until("it is back", || new.state().is_connected).await;
    assert_eq!(new.state().stay, stay, "the same stay");
    new.account.sign_out().await;
    add(&new, &mac).await;
    assert_ne!(new.state().stay, stay);
}

/// The app may say "Nothing needs you now" only after a look that began later than the tap and also read the requests.
#[tokio::test(flavor = "multi_thread")]
async fn a_look_counts_only_when_it_got_all_the_way_through() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    until("it has looked", || mac.state().last_looked.is_some()).await;
    // The looks after signing in are over.
    tokio::time::sleep(Duration::from_millis(500)).await;

    let (before, news) = (mac.state(), mac.news.0.load(Ordering::SeqCst));
    tokio::time::sleep(Duration::from_millis(5)).await;
    mac.account.look_again();
    until("a new look", || {
        mac.state().last_looked > before.last_looked
    })
    .await;
    until("the app hears it", || {
        mac.news.0.load(Ordering::SeqCst) > news
    })
    .await;
    let after = mac.state();
    assert!(after.last_looked <= after.last_checked, "when it began");
    let times = |state: &AccountState| (state.last_checked, state.last_looked);
    let (last_checked, last_looked) = times(&before);
    let same = AccountState {
        last_checked,
        last_looked,
        ..after.clone()
    };
    assert_eq!(same, before, "nothing else is new");

    // The list can be read, and the requests can't.
    server.sql("ALTER TABLE joins RENAME TO gone");
    tokio::time::sleep(Duration::from_millis(5)).await;
    mac.account.look_again();
    until("the list", || mac.state().last_checked > after.last_checked).await;
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert_eq!(mac.state().last_looked, after.last_looked);
    server.sql("ALTER TABLE gone RENAME TO joins");
    until("it looks by itself", || {
        mac.state().last_looked > after.last_looked
    })
    .await;

    mac.account.pause();
    let paused = mac.state().last_looked;
    mac.account.look_again();
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert_eq!(mac.state().last_looked, paused);
    mac.account.resume();
    until("it is back", || mac.state().last_looked > paused).await;

    // The last one can't leave.
    let other = Machine::new(&server, "Air", DevicePlatform::Mac);
    add(&other, &mac).await;
    mac.account.sign_out().await;
    assert_eq!(mac.state().last_looked, None);
    mac.account.look_again();
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(mac.state(), nothing(mac.state().stay));
}

/// Two devices ask, and from here on neither of them says anything, so the server gives no hint. Returns the id of the one that shows.
async fn two_ask(server: &Server, mac: &Machine) -> (String, [Machine; 2]) {
    let one = Machine::new(server, "Phone", DevicePlatform::Android);
    one.sign_in("me").await;
    until("the first one", || mac.state().request.is_some()).await;
    let first = mac.state().request.unwrap().id;
    let two = Machine::new(server, "PC", DevicePlatform::Windows);
    two.sign_in("me").await;
    one.account.pause();
    two.account.pause();
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert_eq!(mac.state().request.unwrap().id, first);
    (first, [one, two])
}

/// The first request ends just as the person says no to it. That no isn't for the one that shows now, which they haven't seen yet.
#[tokio::test(flavor = "multi_thread")]
async fn a_no_counts_only_for_the_request_on_the_screen() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let (first, _both) = two_ask(&server, &mac).await;
    server.sql(&format!(
        "UPDATE joins SET declined = 1 WHERE id = X'{first}'"
    ));
    let is_next = || (mac.state().request).is_some_and(|request| request.id != first);
    until("the second one", is_next).await;
    let second = mac.state().request;
    mac.account.decline(first.clone());
    mac.account.decline("no id".into());
    assert_eq!(mac.state().request, second);
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert_eq!(mac.state().request, second);
    let database = rusqlite::Connection::open(&server.database).unwrap();
    let count = "SELECT count(*) FROM joins WHERE declined = 1";
    let declined: i64 = database.query_row(count, [], |row| row.get(0)).unwrap();
    assert_eq!(declined, 1, "only the first one");
    mac.account.decline(second.unwrap().id);
    assert_eq!(mac.state().request, None);
}

/// Also when the no doesn't get through, and the server gives no hint.
#[tokio::test(flavor = "multi_thread")]
async fn after_a_no_the_next_request_shows_at_once() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let (first, _both) = two_ask(&server, &mac).await;
    server
        .network
        .refuses_declines
        .store(true, Ordering::SeqCst);
    let start = Instant::now();
    mac.account.decline(first.clone());
    assert_eq!(mac.state().request, None);
    until("the second one", || mac.state().request.is_some()).await;
    assert_ne!(mac.state().request.unwrap().id, first);
    assert!(start.elapsed() < Duration::from_secs(10));
}

/// Two devices ask at once, and the first one ends without a hint. The other one comes right after it, and no look in between counts.
#[tokio::test(flavor = "multi_thread")]
async fn after_a_request_the_next_one_shows_at_once() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let (first, _both) = two_ask(&server, &mac).await;

    let start = Instant::now();
    let looked = mac.state().last_looked;
    server.sql(&format!(
        "UPDATE joins SET declined = 1 WHERE id = X'{first}'"
    ));
    let mut last = looked;
    loop {
        let state = mac.state();
        match &state.request {
            Some(request) if request.id != first => break,
            Some(_) => last = state.last_looked,
            None => assert_eq!(state.last_looked, last, "this look doesn't count"),
        }
        assert!(start.elapsed() < Duration::from_secs(10), "it never shows");
        tokio::time::sleep(Duration::from_millis(1)).await;
    }
}

/// Without a network nobody can say how it ended, so it goes on waiting until the server answers.
#[tokio::test(flavor = "multi_thread")]
async fn the_time_that_runs_out_without_a_network_counts_when_it_is_back() {
    let server = Server::start().await;
    let (mac, other, new) = a_third(&server).await;
    mac.account.approve().await;
    server.network.is_down.send_replace(true);
    until("it notices", || !new.state().is_connected).await;
    // An answer from before may still be on its way through, and that one would count.
    tokio::time::sleep(Duration::from_millis(500)).await;
    new.account.set_join_life(Duration::ZERO);
    tokio::time::sleep(Duration::from_millis(2500)).await;
    let state = new.state();
    assert!(!state.request_ended && !state.may_be_listed);
    assert!(matches!(
        state.phase,
        AccountPhase::Waiting { code: Some(_) }
    ));
    server.network.is_down.send_replace(false);
    until("the request ends", || new.state().request_ended).await;
    only_the_new_one_is_off(&mac, &other, &new).await;
    assert_eq!(new.state().end_reason, Some(AccountProblem::Expired));
}

/// They said yes there. The no here comes while the owner of this device is asked, or right after both said yes.
#[tokio::test(flavor = "multi_thread")]
async fn a_no_during_the_question_here_counts() {
    for is_asked in [true, false] {
        let server = Server::start().await;
        let (mac, other, new) = a_third(&server).await;
        mac.account.approve().await;
        assert_eq!(mac.names().len(), 3);
        if is_asked {
            let own = new.clone();
            *new.viewer_key.meanwhile.lock().unwrap() =
                Some(Box::pin(async move { own.account.refuse() }));
            assert!(!new.account.codes_match().await);
        } else {
            // It hasn't looked at the list yet.
            new.account.pause();
            assert!(new.account.codes_match().await && new.state().has_agreed);
            new.account.refuse();
            new.account.resume();
        }
        only_the_new_one_is_off(&mac, &other, &new).await;
        assert_eq!(server.count_entries(), 4);
    }

    // Once it is on the account there is nothing to say no to.
    let server = Server::start().await;
    let (mac, _, new) = a_third(&server).await;
    mac.account.approve().await;
    assert!(new.account.codes_match().await);
    until("it is added", || new.phase() == AccountPhase::Active).await;
    new.account.refuse();
    assert_eq!(new.phase(), AccountPhase::Active);
    assert_eq!((new.names().len(), server.count_entries()), (3, 3));
}

/// Another device changes the list while the owner is asked, so the server refuses their yes and they are asked once more. Then they
/// dismiss that question, or press "No".
#[tokio::test(flavor = "multi_thread")]
async fn a_no_to_the_second_question_adds_nobody() {
    for is_pressed in [true, false] {
        let server = Server::start().await;
        let (mac, other, new) = a_third(&server).await;
        let (own, other) = (mac.clone(), Arc::new(other));
        let (quicker, asked) = (other.clone(), mac.viewer_key.used());
        *mac.viewer_key.meanwhile.lock().unwrap() = Some(Box::pin(async move {
            quicker.account.new_recovery_code().await;
            let again = own.clone();
            *own.viewer_key.meanwhile.lock().unwrap() = Some(Box::pin(async move {
                assert!(again.state().is_adding);
                if is_pressed {
                    again.decline();
                } else {
                    again.viewer_key.is_dismissed.store(true, Ordering::SeqCst);
                }
            }));
        }));
        mac.account.approve().await;
        assert_eq!(mac.viewer_key.used(), asked + 2);
        let state = mac.state();
        assert_eq!((state.problem, state.is_adding), (None, false));
        assert_eq!(state.request.is_none(), is_pressed);
        // Whoever only dismissed the question can still say no.
        mac.decline();
        assert_eq!(mac.state().request, None);
        assert_eq!((mac.names().len(), server.count_entries()), (2, 3));
        until("the new one hears it", || new.state().request_ended).await;
        only_the_new_one_is_off(&mac, &other, &new).await;
        assert_eq!(new.state().end_reason, Some(AccountProblem::Declined));
    }
}

/// Then it is the only one on the list, and stays there, because nobody could open an empty one again. Asking again takes the account.
#[tokio::test(flavor = "multi_thread")]
async fn the_last_one_on_the_list_does_not_take_itself_off() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let other = Machine::new(&server, "Air", DevicePlatform::Mac);
    add(&other, &mac).await;
    let (url, network) = Server::way_to(server.address).await;
    let keys = (SoftwareKey::new(), SoftwareKey::new());
    let new = Machine::at(&url, "Phone", DevicePlatform::Android, keys, Arc::default());
    compare(&new, &mac).await;
    mac.account.approve().await;
    network.is_down.send_replace(true);
    new.account.refuse();
    mac.account.sign_out().await;
    other.account.sign_out().await;
    assert!(mac.is_out() && other.is_out());
    network.is_down.send_replace(false);
    until("it hears the server", || new.state().is_connected).await;
    tokio::time::sleep(Duration::from_secs(5)).await;
    let state = new.state();
    // Nor does it go on trying.
    assert!(!state.may_be_listed && state.request_ended && state.problem.is_none());
    assert_eq!((state.phase, server.count_entries()), (WAITING, 5));

    let asked = new.viewer_key.used();
    new.account.ask_again().await;
    let state = new.state();
    assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
    assert!(!state.may_be_listed && !state.request_ended && state.recovery_code.is_some());
    assert_eq!(new.names(), ["Phone"]);
    assert_eq!(
        new.viewer_key.used(),
        asked + 1,
        "for the new recovery code"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn a_no_there_comes_too_late_once_the_yes_is_on_its_way() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let mac = Arc::new(mac);
    let new = Machine::new(&server, "Phone", DevicePlatform::Android);
    compare(&new, &mac).await;
    let ((is_there, arrives), (go, wait)) = (oneshot::channel(), oneshot::channel());
    *server.network.hold_reply.lock().unwrap() = Some(HeldReply { is_there, go: wait });
    let own = mac.clone();
    let adding = tokio::spawn(async move { own.account.approve().await });
    arrives.await.unwrap();
    let before = mac.state();
    assert!(before.is_adding && before.request.is_some());
    mac.decline();
    assert_eq!(mac.state().request, before.request);
    go.send(()).unwrap();
    adding.await.unwrap();
    let state = mac.state();
    assert_eq!((state.request, state.problem), (None, None));
    assert!(!state.is_adding);
    assert_eq!(mac.names(), ["Studio", "Phone"]);
    assert!(new.account.codes_match().await);
    until("it is added", || new.phase() == AccountPhase::Active).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_restart_keeps_the_account_and_deleting_forgets_it() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    add(&laptop, &mac).await;
    let mac = mac.restarted(&server);
    assert_eq!(mac.phase(), AccountPhase::Active);
    assert_eq!(
        (mac.names(), mac.hosts.all().len()),
        (vec!["Studio".into(), "Laptop".into()], 1),
        "known before the server is reached"
    );
    assert_eq!(mac.state().person.as_deref(), Some("me"));
    assert!(!mac.state().is_connected);
    mac.account.start();
    until("it connects again", || mac.state().is_connected).await;
    mac.account.delete_account().await;
    assert!(mac.is_out() && mac.hosts.all().is_empty());
    until("the laptop notices", || laptop.is_out()).await;
    // The same person can start again from nothing.
    mac.sign_in("me").await;
    assert_eq!((mac.phase(), mac.names().len()), (AccountPhase::Active, 1));
    // The last device can't just leave: nothing could open the account again.
    mac.account.sign_out().await;
    let state = mac.state();
    assert_eq!(state.phase, AccountPhase::Active);
    assert_eq!(state.problem, Some(AccountProblem::OnlyDevice));
    mac.account.delete_account().await;
    assert!(mac.is_out());
    laptop.sign_in("me").await;
    assert_eq!(laptop.phase(), AccountPhase::Active, "it was deleted");
}

/// Its own list still shows two devices.
#[tokio::test(flavor = "multi_thread")]
async fn signing_out_never_leaves_an_empty_list() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    add(&laptop, &mac).await;
    until("the laptop connects", || laptop.state().is_connected).await;
    laptop.account.pause();
    mac.account.sign_out().await;
    assert!(mac.is_out());
    laptop.account.sign_out().await;
    stays_alone(&laptop, "Laptop");
    // The owner chose that.
    laptop.account.delete_account().await;
    assert!(laptop.is_out());
    mac.sign_in("me").await;
    assert_eq!(mac.phase(), AccountPhase::Active, "it was deleted");
}

fn stays_alone(machine: &Machine, name: &str) {
    let state = machine.state();
    assert_eq!(state.phase, AccountPhase::Active);
    assert_eq!(state.problem, Some(AccountProblem::OnlyDevice));
    assert_eq!(machine.names(), [name]);
}

/// The phone leaves right after a change that the Mac makes. The Mac's own look at the server brings both, before it hears that its change
/// was taken.
#[tokio::test(flavor = "multi_thread")]
async fn a_late_answer_does_not_bring_a_removed_device_back() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let mac = Arc::new(mac);
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    let phone = Machine::new(&server, "Phone", DevicePlatform::Ios);
    add(&laptop, &mac).await;
    let id = Id::of(&public(&laptop.device_key)).to_string();
    for change in ["remove", "approve", "new code"] {
        add(&phone, &mac).await;
        if change == "approve" {
            compare(&laptop, &mac).await;
        }
        let ((is_there, arrives), (go, wait)) = (oneshot::channel(), oneshot::channel());
        *server.network.hold_reply.lock().unwrap() = Some(HeldReply { is_there, go: wait });
        let (own, id) = (mac.clone(), id.clone());
        let changing = tokio::spawn(async move {
            match change {
                "remove" => own.account.remove(id).await,
                "approve" => own.account.approve().await,
                _ => own.account.new_recovery_code().await,
            }
        });
        arrives.await.unwrap();
        phone.account.sign_out().await;
        assert!(phone.is_out());
        let is_gone = || {
            let viewer = public(&phone.viewer_key);
            let is_trusted = mac.trusted.all().iter().any(|peer| peer.key[..] == viewer);
            !is_trusted && !mac.names().contains(&"Phone".into())
        };
        until("the Mac sees that the phone left", is_gone).await;
        go.send(()).unwrap();
        changing.await.unwrap();
        assert!(is_gone(), "{change}");
        let state = mac.state();
        assert_eq!((state.problem, state.request), (None, None), "{change}");
        assert_eq!(state.recovery_code.is_some(), change == "new code");
        let names = if change == "remove" {
            vec!["Studio"]
        } else {
            vec!["Studio", "Laptop"]
        };
        assert_eq!(mac.names(), names, "{change}");
        if change == "remove" {
            until("the laptop is out", || laptop.is_out()).await;
        }
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn removing_a_device_that_has_just_left_is_done_already() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    add(&laptop, &mac).await;
    mac.account.pause();
    laptop.account.sign_out().await;
    assert!(laptop.is_out());
    let (id, asked) = (
        Id::of(&public(&laptop.device_key)).to_string(),
        mac.viewer_key.used(),
    );
    mac.account.remove(id).await;
    let state = mac.state();
    assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
    assert_eq!(mac.names(), ["Studio"]);
    assert_eq!(mac.viewer_key.used(), asked, "nothing left to sign");
}

#[tokio::test(flavor = "multi_thread")]
async fn of_two_that_sign_out_at_once_one_stays() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let (mac, laptop) = (
        Arc::new(mac),
        Machine::new(&server, "Laptop", DevicePlatform::Windows),
    );
    add(&laptop, &mac).await;
    // Connecting signs with the same key.
    until("the laptop connects", || laptop.state().is_connected).await;
    // The Mac leaves between the laptop's look at the list and its signature, so the server refuses that one.
    let (other, used) = (mac.clone(), laptop.device_key.used());
    *laptop.device_key.meanwhile.lock().unwrap() =
        Some(Box::pin(async move { other.account.sign_out().await }));
    laptop.account.sign_out().await;
    assert!(mac.is_out());
    stays_alone(&laptop, "Laptop");
    assert_eq!(laptop.device_key.used(), used + 1, "it signs no second one");

    // And without any order. The message has nothing to say on the question about the new device, which `add` checks.
    add(&mac, &laptop).await;
    tokio::join!(mac.account.sign_out(), laptop.account.sign_out());
    assert_ne!(mac.is_out(), laptop.is_out());
    if mac.is_out() {
        stays_alone(&laptop, "Laptop");
    } else {
        stays_alone(&mac, "Studio");
    }
}

/// The first news after the app started. A computer that was paired by hand stays on the list, but its wallpaper goes.
#[cfg(feature = "uniffi")]
#[tokio::test(flavor = "multi_thread")]
async fn signing_out_right_after_a_start_deletes_the_wallpapers() {
    use tiptop_engine::bindings::{Tiptop, WallpaperEvents};
    struct Quiet;
    impl WallpaperEvents for Quiet {
        fn changed(&self) -> Result<(), PlatformError> {
            Ok(())
        }
    }
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    add(&laptop, &mac).await;
    let by_hand = SoftwareKey::new().public();
    let by_hand = (laptop.hosts).trust(&by_hand, "Office".into(), None, None);
    let name = format!("wallpaper-{}", by_hand.unwrap().id());
    let (keys, storage) = (
        (laptop.viewer_key.clone(), laptop.device_key.clone()),
        laptop.storage.clone(),
    );
    drop(laptop);
    let id = name.trim_start_matches("wallpaper-");
    let list = serde_json::json!({ "is_off": false, "off": [], "kept": [id] });
    for (name, content) in [
        ("wallpapers", &list),
        (name.as_str(), &serde_json::json!({})),
    ] {
        let bytes = serde_json::to_vec(content).unwrap();
        storage.0.lock().unwrap().insert(name.into(), bytes);
    }

    let tiptop = Tiptop::new("Laptop".into(), keys.0, keys.1, storage.clone()).unwrap();
    let _wallpapers = tiptop.wallpapers(Arc::new(Quiet)).unwrap();
    let news = Arc::new(News::default());
    let account = tiptop.account(
        server.url.clone(),
        DevicePlatform::Windows,
        None,
        "0.1".into(),
        0,
        news,
    );
    let account = account.unwrap();
    let has_it = || storage.0.lock().unwrap().contains_key(&name);
    assert!(has_it() && account.state().phase == AccountPhase::Active);
    account.sign_out().await;
    until("it is deleted", || !has_it()).await;
    assert_eq!(tiptop.hosts().len(), 1);
}

// MARK: What must not go wrong

#[tokio::test(flavor = "multi_thread")]
async fn work_from_before_a_sign_out_has_no_say_after_it() {
    struct Slow(Mutex<Option<oneshot::Receiver<()>>>);
    #[async_trait::async_trait]
    impl IdTokens for Slow {
        async fn ask(&self, nonce: String) -> Result<String, PlatformError> {
            let wait = self.0.lock().unwrap().take().unwrap();
            let _ = wait.await;
            Ok(test_id_token("me".into(), nonce))
        }
    }
    let server = Server::start().await;
    let machine = Arc::new(Machine::new(&server, "Studio", DevicePlatform::Mac));
    let (go, wait) = oneshot::channel();
    let own = machine.clone();
    let signing_in = tokio::spawn(async move {
        let tokens = Arc::new(Slow(Mutex::new(Some(wait))));
        own.account.sign_in("test".into(), tokens).await;
    });
    until("it begins", || machine.phase() == AccountPhase::Working).await;
    machine.account.cancel_joining();
    assert!(machine.is_out());
    go.send(()).unwrap();
    signing_in.await.unwrap();
    let state = machine.state();
    assert_eq!(state, nothing(state.stay));
    assert_eq!(
        machine.viewer_key.used(),
        0,
        "and nobody is asked for a biometric"
    );

    for (error, problem) in [
        (PlatformError::Cancelled, None),
        (
            PlatformError::Failed { why: "no".into() },
            Some(AccountProblem::SignInFailed),
        ),
    ] {
        let tokens = Arc::new(Refuses(error));
        machine.account.sign_in("test".into(), tokens).await;
        assert_eq!(
            (machine.phase(), machine.state().problem),
            (AccountPhase::SignedOut, problem)
        );
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn being_offline_throws_nothing_away() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    laptop.sign_in("me").await;
    until("the request arrives", || mac.state().request.is_some()).await;

    server.network.is_down.send_replace(true);
    until("both notice", || {
        !mac.state().is_connected && !laptop.state().is_connected
    })
    .await;
    mac.account.look(mac.state().request.unwrap().id).await;
    assert_eq!(mac.state().problem, Some(AccountProblem::Offline));
    mac.account.sign_out().await;
    assert_eq!(
        mac.phase(),
        AccountPhase::Active,
        "only the server can do it"
    );
    tokio::time::sleep(Duration::from_secs(2)).await;
    assert_eq!((laptop.phase(), laptop.state().problem), (WAITING, None));

    server.network.is_down.send_replace(false);
    until("both are back", || {
        mac.state().is_connected && laptop.state().is_connected
    })
    .await;
    // The same request is still there, and goes on.
    mac.account.look(mac.state().request.unwrap().id).await;
    until("both show the code", || {
        laptop.phase() != WAITING && mac.state().request.is_some_and(|new| new.code.is_some())
    })
    .await;
    mac.account.approve().await;
    assert!(laptop.account.codes_match().await);
    until("it is added", || laptop.phase() == AccountPhase::Active).await;
}

/// The server acted, but this device never heard. Doing nothing would lock the owner out of a new account.
#[tokio::test(flavor = "multi_thread")]
async fn a_lost_reply_is_found_out() {
    let server = Server::start().await;
    let lose = |count| server.network.lose_replies.store(count, Ordering::SeqCst);
    lose(1);
    let (mac, code) = first(&server, "Studio").await;
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    compare(&laptop, &mac).await;
    lose(1);
    mac.account.approve().await;
    assert_eq!((mac.state().problem, mac.state().request), (None, None));
    assert!(laptop.account.codes_match().await);
    until("it is added", || laptop.phase() == AccountPhase::Active).await;
    lose(1);
    laptop.account.sign_out().await;
    assert_eq!(
        (laptop.phase(), laptop.state().problem),
        (AccountPhase::SignedOut, None)
    );
    let new = Machine::new(&server, "New Mac", DevicePlatform::Mac);
    new.sign_in("me").await;
    lose(1);
    new.account.recover(code).await;
    assert_eq!(
        (new.phase(), new.state().problem),
        (AccountPhase::Active, None)
    );
    assert!(new.state().recovery_code.is_some());
}

/// The server saves everything, but not one answer comes back. No code may be lost over that.
#[tokio::test(flavor = "multi_thread")]
async fn a_recovery_code_outlives_a_bad_connection() {
    let server = Server::start().await;
    let lose = |count| server.network.lose_replies.store(count, Ordering::SeqCst);
    let mac = Machine::new(&server, "Studio", DevicePlatform::Mac);
    lose(u32::MAX);
    mac.sign_in("me").await;
    assert!(mac.is_out() && mac.state().recovery_code.is_none());
    lose(0);
    mac.sign_in("me").await;
    assert_eq!(mac.phase(), AccountPhase::Active);
    let first = mac.state().recovery_code.unwrap();

    until("it connects", || mac.state().is_connected).await;
    lose(u32::MAX);
    mac.account.new_recovery_code().await;
    until("the next one is shown", || {
        let code = mac.state().recovery_code;
        code.is_some_and(|code| code != first)
    })
    .await;
    let second = mac.state().recovery_code.unwrap().join("-");

    let new = Machine::new(&server, "New Mac", DevicePlatform::Mac);
    new.sign_in("me").await;
    new.account.recover(second.clone()).await;
    until("it has recovered the account", || {
        new.phase() == AccountPhase::Active
    })
    .await;
    let third = new.state().recovery_code.unwrap().join("-");
    assert_ne!(second, third);
    lose(0);
    let last = Machine::new(&server, "Last Mac", DevicePlatform::Mac);
    last.sign_in("me").await;
    last.account.recover(third).await;
    assert_eq!(last.phase(), AccountPhase::Active);
}

/// The new code counts on the server, but this device never heard so, and then the app was quit. Nobody has that code.
#[tokio::test(flavor = "multi_thread")]
async fn a_code_that_was_never_shown_is_missed_after_a_restart() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    add(&laptop, &mac).await;
    let entries = |machine: &Machine| {
        let saved = machine.storage.0.lock().unwrap()["account"].clone();
        let saved: serde_json::Value = serde_json::from_slice(&saved).unwrap();
        saved["entries"].as_array().unwrap().len()
    };
    let before = entries(&laptop);
    server
        .network
        .lose_replies
        .store(u32::MAX, Ordering::SeqCst);
    let service = tokio::time::timeout(Duration::ZERO, mac.account.new_recovery_code());
    let _ = service.await;
    until("the server has it", || entries(&laptop) > before).await;
    let mac = mac.restarted(&server);
    server.network.lose_replies.store(0, Ordering::SeqCst);
    mac.account.start();
    until("it is missed", || mac.state().is_recovery_code_unsaved).await;
    assert!(!laptop.state().is_recovery_code_unsaved);
}

/// Out is out, even if this device can't write it down.
#[tokio::test(flavor = "multi_thread")]
async fn a_full_disk_doesnt_keep_a_removed_device() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    add(&laptop, &mac).await;
    assert_eq!((mac.trusted.all().len(), mac.hosts.all().len()), (1, 1));
    mac.storage.1.store(true, Ordering::SeqCst);
    laptop.account.sign_out().await;
    until("the Mac lets go of it", || {
        mac.trusted.all().is_empty() && mac.hosts.all().is_empty()
    })
    .await;
    assert_eq!(mac.phase(), AccountPhase::Active);
}

/// The server sends about 64 KiB of entries at once.
#[tokio::test(flavor = "multi_thread")]
async fn a_long_list_is_read_to_the_end() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let mut log = mac.list();
    for _ in 1..=300 {
        let recovery_key = &public(&SoftwareKey::new());
        append(
            &mut log,
            &Change::Recovery { recovery_key },
            &mac.viewer_key,
        );
    }
    let size: usize = log.entries().iter().map(|entry| entry.body.len()).sum();
    assert!(size > 64 * 1024, "{size} bytes are only one page");
    server.shows(&log);

    // One device goes on from what it has, and the other starts from nothing.
    let mac = mac.restarted(&server);
    mac.account.start();
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    add(&laptop, &mac).await;
    assert_eq!(laptop.names(), ["Studio", "Laptop"]);
}

/// A wrong proxy setting must not take every device of every owner off their account.
#[tokio::test(flavor = "multi_thread")]
async fn only_the_server_itself_can_say_that_a_device_is_out() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    server.network.is_misdirected.store(true, Ordering::SeqCst);
    let mac = mac.restarted(&server);
    mac.account.start();
    tokio::time::sleep(Duration::from_secs(4)).await;
    assert_eq!(mac.phase(), AccountPhase::Active);
    server.network.is_misdirected.store(false, Ordering::SeqCst);
    until("it connects again", || mac.state().is_connected).await;
}

/// The same for a change that this device makes. Only one that is really off the list forgets the account.
#[tokio::test(flavor = "multi_thread")]
async fn a_no_to_a_change_from_something_in_between_leaves_the_account_alone() {
    let server = Server::start().await;
    let refuses = |now| (server.network.refuses_entries).store(now, Ordering::SeqCst);
    let (mac, _) = first(&server, "Studio").await;
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    add(&laptop, &mac).await;
    refuses(true);
    mac.account.remove(laptop.id()).await;
    let state = mac.state();
    assert_eq!(state.phase, AccountPhase::Active);
    assert!(matches!(state.problem, Some(AccountProblem::Server { .. })));
    laptop.account.sign_out().await;
    assert_eq!(laptop.phase(), AccountPhase::Active);
    assert_eq!((mac.names(), laptop.names()), (laptop.names(), mac.names()));
    assert!(!mac.trusted.all().is_empty() && !laptop.trusted.all().is_empty());
    assert_eq!(server.count_entries(), 2);
    refuses(false);
    mac.account.remove(laptop.id()).await;
    assert_eq!(
        (mac.names(), mac.state().problem),
        (vec!["Studio".into()], None)
    );
    until("the laptop is out", || laptop.is_out()).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn lost_files_dont_lock_the_owner_out() {
    let server = Server::start().await;
    let (mac, old_code) = first(&server, "Studio").await;
    // The only device: taking up its own list again trusts nobody else.
    let mac = mac.wiped(&server);
    assert!(mac.is_out());
    let asked = mac.viewer_key.used();
    mac.sign_in("me").await;
    assert_eq!(
        (mac.phase(), mac.state().problem),
        (AccountPhase::Active, None)
    );
    // Nobody knows who has the old code, so there is a new one, which takes the owner.
    let code = mac.state().recovery_code.unwrap().join("-");
    assert_ne!(code, old_code);
    assert_eq!(mac.viewer_key.used(), asked + 1);
    assert!(!mac.state().is_recovery_code_unsaved, "it is being shown");
    let mac = mac.restarted(&server);
    assert!(mac.state().is_recovery_code_unsaved, "nobody said so");
    mac.account.recovery_code_saved();
    assert!(!mac.state().is_recovery_code_unsaved);
    let mac = mac.restarted(&server);
    assert!(!mac.state().is_recovery_code_unsaved);
    mac.account.start();

    // One of two: the server's word isn't enough to trust the other one, so this one starts over.
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    until("the first device connects", || mac.state().is_connected).await;
    add(&laptop, &mac).await;
    let laptop = laptop.wiped(&server);
    laptop.sign_in("me").await;
    assert_eq!((laptop.phase(), laptop.state().problem), (WAITING, None));
    assert!(laptop.hosts.all().is_empty() && laptop.trusted.all().is_empty());
    until("it is off the list", || mac.names() == ["Studio"]).await;
}

/// The list still has the old key, which opens nothing any more. A new one gets there only with another device's yes.
#[tokio::test(flavor = "multi_thread")]
async fn a_new_viewer_key_has_to_be_added_again() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let pc = Machine::new(&server, "Office", DevicePlatform::Windows);
    add(&pc, &mac).await;
    let (old, entries) = (pc.viewer_key.clone(), server.count_entries());

    let pc = pc.restarted_with(&server, SoftwareKey::new());
    let state = pc.state();
    assert_eq!(state.phase, AccountPhase::SignedOut);
    assert_eq!(state.problem, Some(AccountProblem::NotOnAccount));
    assert!(state.devices.is_empty());
    assert!(pc.hosts.all().is_empty() && pc.trusted.all().is_empty());
    pc.account.start();
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(pc.is_out() && server.count_entries() == entries);

    // Nothing was thrown away, so with the old key everything is as before.
    let pc = pc.restarted_with(&server, old.clone());
    let state = pc.state();
    assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
    assert!(!pc.hosts.all().is_empty());

    let pc = pc.restarted_with(&server, SoftwareKey::new());
    pc.sign_in("me").await;
    assert_eq!((pc.phase(), pc.state().problem), (WAITING, None));
    until("the old key is off the list", || mac.names() == ["Studio"]).await;
    assert!(mac.trusted.all().is_empty() && pc.hosts.all().is_empty());
    both_see_the_code(&pc, &mac).await;
    mac.account.approve().await;
    assert!(pc.account.codes_match().await);
    until("it is added", || pc.phase() == AccountPhase::Active).await;
    assert!(mac.trusted.peer(&pc.viewer_key.public()).is_some());
    assert!(mac.trusted.peer(&old.public()).is_none());
    // And now its yes counts again.
    until("the PC connects", || pc.state().is_connected).await;
    mac.account.sign_out().await;
    until("the PC is alone", || pc.names() == ["Office"]).await;
    let phone = Machine::new(&server, "Phone", DevicePlatform::Android);
    add(&phone, &pc).await;
}

/// Nobody is left who could add it, and an empty list would help nobody.
#[tokio::test(flavor = "multi_thread")]
async fn the_only_device_with_a_new_viewer_key_needs_the_recovery_code() {
    let server = Server::start().await;
    let (pc, code) = first(&server, "Office").await;
    let old = pc.viewer_key.clone();
    let pc = pc.restarted_with(&server, SoftwareKey::new());
    pc.sign_in("me").await;
    let stays = |problem| {
        let state = pc.state();
        assert_eq!((state.phase, state.problem), (WAITING, problem));
        assert!(state.request_ended && !state.may_be_listed);
        assert_eq!(state.end_reason, Some(AccountProblem::NeedsRecoveryCode));
        assert_eq!(server.count_entries(), 1);
    };
    stays(None);
    pc.account.ask_again().await;
    stays(None);
    pc.account.recover(WRONG.into()).await;
    stays(Some(AccountProblem::WrongRecoveryCode));
    pc.account.recover(code).await;
    let state = pc.state();
    assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
    assert!(state.recovery_code.is_some());
    assert!(!state.request_ended && state.end_reason.is_none());
    let listed = pc.list().devices()[0].record.viewer_key;
    assert!(listed == public(&pc.viewer_key) && listed != public(&old));
}

/// The page for the recovery code stays until the account is recovered, also when the network fails on the way.
#[tokio::test(flavor = "multi_thread")]
async fn a_recovery_keeps_its_reason_until_it_is_done() {
    let server = Server::start().await;
    let hold = || {
        let ((is_there, arrives), (go, wait)) = (oneshot::channel(), oneshot::channel());
        *server.network.hold_reply.lock().unwrap() = Some(HeldReply { is_there, go: wait });
        (arrives, go)
    };
    let (pc, code) = first(&server, "Office").await;
    let pc = Arc::new(pc.restarted_with(&server, SoftwareKey::new()));
    pc.sign_in("me").await;
    let needs_code = |problem| {
        let state = pc.state();
        assert_eq!((state.phase, state.problem), (WAITING, problem));
        assert!(state.request_ended && !state.may_be_listed);
        assert_eq!(state.end_reason, Some(AccountProblem::NeedsRecoveryCode));
    };
    needs_code(None);

    // First it leaves the list, then it sends the recovery.
    let (leaves, go) = hold();
    let (own, typed) = (pc.clone(), code.clone());
    let recovering = tokio::spawn(async move { own.account.recover(typed).await });
    leaves.await.unwrap();
    needs_code(None);
    server.network.lose_replies.store(1, Ordering::SeqCst);
    let (recovers, go_on) = hold();
    go.send(()).unwrap();
    recovers.await.unwrap();
    needs_code(None);

    server.network.is_down.send_replace(true);
    go_on.send(()).unwrap();
    recovering.await.unwrap();
    needs_code(Some(AccountProblem::Offline));

    server.network.is_down.send_replace(false);
    pc.account.recover(code).await;
    let state = pc.state();
    assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
    assert!(!state.request_ended && state.end_reason.is_none());
}

#[tokio::test(flavor = "multi_thread")]
async fn two_first_devices_at_once_become_one_and_a_request() {
    let server = Server::start().await;
    let (a, b) = (
        Machine::new(&server, "A", DevicePlatform::Mac),
        Machine::new(&server, "B", DevicePlatform::Mac),
    );
    tokio::join!(a.sign_in("me"), b.sign_in("me"));
    let mut phases = [a.phase(), b.phase()];
    phases.sort_by_key(|phase| *phase == WAITING);
    assert_eq!(phases, [AccountPhase::Active, WAITING]);
}

/// Two taps, or two devices of the owner's at the same time.
#[tokio::test(flavor = "multi_thread")]
async fn changes_at_the_same_time_all_arrive() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    compare(&laptop, &mac).await;
    tokio::join!(mac.account.approve(), mac.account.approve());
    assert_eq!((mac.state().problem, mac.names().len()), (None, 2));
    assert!(laptop.account.codes_match().await);
    until("it is added", || laptop.phase() == AccountPhase::Active).await;
    tokio::join!(
        mac.account.new_recovery_code(),
        laptop.account.new_recovery_code()
    );
    assert_eq!((mac.state().problem, laptop.state().problem), (None, None));
    // Only the last one works, so only that one may stay on a screen.
    until("one code is left", || {
        mac.state().recovery_code.is_some() != laptop.state().recovery_code.is_some()
    })
    .await;
}

/// The server hands the new device something else than the other one sent.
#[tokio::test(flavor = "multi_thread")]
async fn a_dishonest_server_is_caught() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    // It answers in the Mac's place.
    laptop.sign_in("me").await;
    until("the request arrives", || mac.state().request.is_some()).await;
    server.sql("UPDATE joins SET answer_nonce = zeroblob(32), answer_head = zeroblob(32)");
    until("the laptop shows a code", || laptop.phase() != WAITING).await;
    until("the Mac leaves it to whoever answered", || {
        mac.state().request.is_none()
    })
    .await;
    laptop.account.cancel_joining();

    // It passes on the Mac's answer, but claims another list.
    laptop.sign_in("me").await;
    laptop.account.pause();
    until("the request arrives", || mac.state().request.is_some()).await;
    mac.account.look(mac.state().request.unwrap().id).await;
    server.sql("UPDATE joins SET answer_head = zeroblob(32)");
    laptop.account.resume();
    until("both show a code", || {
        laptop.phase() != WAITING && mac.state().request.is_some_and(|new| new.code.is_some())
    })
    .await;
    let code = mac.state().request.unwrap().code;
    assert_ne!(laptop.phase(), AccountPhase::Waiting { code });
    // Even if the person doesn't compare anything, the list must go on from what the other device showed.
    mac.account.approve().await;
    assert!(laptop.account.codes_match().await);
    until("the laptop refuses", || laptop.is_out()).await;
    assert_eq!(laptop.state().problem, Some(AccountProblem::UntrustedList));
    assert!(laptop.hosts.all().is_empty() && laptop.trusted.all().is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_saved_list_that_was_changed_is_not_used() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    add(&laptop, &mac).await;
    let saved = String::from_utf8(mac.storage.0.lock().unwrap()["account"].clone()).unwrap();
    // One other character in the last signature.
    let at = saved.rfind("\"signature\":\"").unwrap() + 20;
    let mut broken = saved.into_bytes();
    broken[at] = if broken[at] == b'A' { b'B' } else { b'A' };
    let broken = mac
        .storage
        .0
        .lock()
        .unwrap()
        .insert("account".into(), broken);
    assert!(broken.is_some());
    let mac = mac.restarted(&server);
    assert!(mac.is_out());
    assert!(
        mac.hosts.all().is_empty() && mac.trusted.all().is_empty(),
        "and nobody from it is trusted any more"
    );
}

/// The whole of it, through the interface the apps use: turning remote access on is all it takes.
#[cfg(feature = "uniffi")]
#[tokio::test(flavor = "multi_thread")]
async fn a_computer_on_the_account_opens_from_far_away() {
    use tiptop_engine::bindings::Tiptop;

    #[derive(Default)]
    struct App(Mutex<Option<u16>>);
    #[async_trait::async_trait]
    impl HostPlatform for App {
        fn changed(&self) {}
        fn listening(&self, port: Option<u16>) {
            *self.0.lock().unwrap() = port;
        }
        async fn show(&self, session: HostSession) {
            show_numbers(session).await;
        }
    }
    let server = Server::start().await;
    let device = |name: &str, platform| {
        let (key, device_key) = (SoftwareKey::new(), SoftwareKey::new());
        let storage = Arc::new(Memory::default());
        let device = Tiptop::new(name.into(), key, device_key, storage).unwrap();
        let account = device
            .account(
                server.url.clone(),
                platform,
                None,
                "0.1".into(),
                0,
                Arc::new(News::default()),
            )
            .unwrap();
        (Arc::new(device), account)
    };
    let (pc, at_pc) = device("Office", DevicePlatform::Windows);
    let (phone, on_phone) = device("Phone", DevicePlatform::Android);
    let app = Arc::new(App::default());
    let hosting = pc
        .hosting(Some("tower-classic".into()), app.clone())
        .unwrap();
    // Before there is an account, so the account has to find out by itself.
    hosting.start(0);
    assert_eq!(*app.0.lock().unwrap(), hosting.port());

    let me = || Arc::new(Test("me".into()));
    at_pc.sign_in("test".into(), me()).await;
    on_phone.sign_in("test".into(), me()).await;
    until("the phone asks", || at_pc.state().request.is_some()).await;
    at_pc.look(at_pc.state().request.unwrap().id).await;
    until("both show the code", || {
        let code = at_pc.state().request.and_then(|request| request.code);
        code.is_some() && on_phone.state().phase == AccountPhase::Waiting { code }
    })
    .await;
    at_pc.approve().await;
    assert!(on_phone.codes_match().await);
    until("the phone sees that the PC is on", || {
        let devices = on_phone.state().devices;
        // Online too: that one also waits for the phone's own connection, and nothing opens without it.
        let is_ready = |device: &AccountDevice| device.is_online && device.is_hosting;
        devices.iter().any(is_ready)
    })
    .await;

    let key = phone.hosts()[0].key.clone();
    let open = || {
        let (phone, key) = (phone.clone(), key.clone());
        async move {
            let person = Person::typing(&[]);
            let far = phone.open_host(key, None, PORT, person, Arc::new(Quiet));
            far.await
        }
    };
    let watch = |session: Arc<tiptop_engine::bindings::Session>| {
        tokio::task::spawn_blocking(move || session.next_picture())
    };
    let session = Arc::new(open().await.unwrap());
    assert_eq!(session.host().name, "Office");
    let picture = watch(session.clone()).await.unwrap().unwrap();
    assert_eq!(picture.format.unwrap().codec, HEVC);
    assert_eq!(hosting.state().viewer.as_deref(), Some("Phone"));

    // Taken off the account while it is looking: that is the end of it.
    let mut devices = at_pc.state().devices.into_iter();
    let other = devices.find(|device| !device.is_this).unwrap();
    at_pc.remove(other.id).await;
    while watch(session.clone()).await.unwrap().is_some() {}
    assert!(open().await.is_err());

    hosting.stop();
    assert_eq!(*app.0.lock().unwrap(), None);
}

/// It knows everything about a device from its sign-in, except its keys. So it can make up a list with only that device left on
/// it, and keep the recovery code.
#[tokio::test(flavor = "multi_thread")]
async fn a_dishonest_server_cant_add_its_own_device() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let record = mac.record();
    let invented = || {
        let keys = (SoftwareKey::new(), SoftwareKey::new());
        let record = Record {
            viewer_key: public(&keys.0),
            device_key: public(&keys.1),
            name: "Studio 2".into(),
            platform: Platform::Mac,
            look: None,
        };
        (keys, record.write().unwrap())
    };
    let ((bait, bait_record), (thief, thief_record)) = (invented(), invented());
    let recovery = SoftwareKey::new();
    let mut log = AccountLog::new(mac.list().account());
    let start = Change::Start {
        record: &bait_record,
        recovery_key: &public(&recovery),
    };
    append(&mut log, &start, &bait.0);
    append(&mut log, &Change::Add { record: &record }, &bait.0);
    let device = Id::of(&public(&bait.1));
    append(&mut log, &Change::Remove { device }, &bait.0);
    server.shows(&log);

    // The owner signs in again, and the server hands out that list.
    let mac = mac.wiped(&server);
    mac.sign_in("me").await;
    assert_eq!(mac.phase(), AccountPhase::Active);
    assert_eq!(mac.names(), ["Studio"]);

    // Now it uses the code it kept, on top of whatever the Mac did, and puts the Mac back beside its own device.
    let mut both = AccountLog::new(log.account());
    for entry in log.entries() {
        both.append(entry.clone()).unwrap();
    }
    let recover = Change::Recover {
        record: &thief_record,
        recovery_key: &public(&SoftwareKey::new()),
    };
    append(&mut both, &recover, &recovery);
    append(&mut both, &Change::Add { record: &record }, &thief.0);
    let kept = mac.list();
    assert_ne!(kept.recovery_key(), log.recovery_key());
    let body = kept.write(&recover, 0);
    let on_top = Entry {
        signer: public(&recovery),
        signature: recovery
            .signature(&entry_message(&body))
            .try_into()
            .unwrap(),
        body,
    };
    assert!(kept.clone().append(on_top).is_err());
    server.shows(&both);
    let mac = mac.restarted(&server);
    mac.account.start();
    until("it notices", || {
        mac.state().problem == Some(AccountProblem::UntrustedList)
    })
    .await;
    assert_eq!(mac.names(), ["Studio"]);
    assert!(mac.trusted.all().is_empty() && mac.hosts.all().is_empty());

    // Nothing the person does makes the warning go before its cause is gone.
    let warning = Some(AccountProblem::UntrustedList);
    assert!(mac.account.sign_ins().await.is_some());
    assert_eq!(mac.state().problem, warning);
    let _ = mac.account.take_off_sign_in("nobody".into()).await;
    assert_eq!(mac.state().problem, warning);
    server.sql("ALTER TABLE sign_ins RENAME TO away");
    assert!(mac.account.sign_ins().await.is_none());
    assert_eq!(mac.state().problem, warning);
    server.sql("ALTER TABLE away RENAME TO sign_ins");
    assert!(mac.account.sign_ins().await.is_some());
    server.shows(&kept);
    mac.account.pause();
    mac.account.start();
    until("it adds up again", || mac.state().problem.is_none()).await;
    assert_eq!(mac.names(), ["Studio"]);
}

/// Being taken off ends the account here, whatever comes after it.
#[tokio::test(flavor = "multi_thread")]
async fn a_device_comes_back_only_when_its_own_person_asks() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    add(&laptop, &mac).await;
    let laptop = laptop.restarted(&server);
    let (mut log, record) = (laptop.list(), laptop.record());
    let device = Id::of(&public(&laptop.device_key));
    append(&mut log, &Change::Remove { device }, &mac.viewer_key);
    append(&mut log, &Change::Add { record: &record }, &mac.viewer_key);
    server.shows(&log);
    laptop.account.start();
    until("it is out", || laptop.is_out()).await;
}

/// Signs in as someone Google knows by name.
struct Named(&'static str);

#[async_trait::async_trait]
impl IdTokens for Named {
    async fn ask(&self, nonce: String) -> Result<String, PlatformError> {
        let picture = "https://example.com/not-googles.jpg";
        let claims =
            serde_json::json!({ "sub": "me", "nonce": nonce, "name": self.0, "picture": picture });
        Ok(claims.to_string())
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn names_and_the_picture_are_the_same_everywhere() {
    let server = Server::start().await;
    let mac = Machine::new(&server, "Studio", DevicePlatform::Mac);
    let tokens = Arc::new(Named("Alex Morgan"));
    mac.account.sign_in("test".into(), tokens).await;
    until("the name from the sign-in is used", || {
        mac.state().name.as_deref() == Some("Alex Morgan")
    })
    .await;
    assert_eq!(mac.state().photo, None);
    mac.account.recovery_code_saved();
    let phone = Machine::new(&server, "Phone", DevicePlatform::Android);
    add(&phone, &mac).await;
    until("the new device has it", || {
        phone.state().name.is_some() && phone.sees(&mac).is_some_and(|mac| mac.is_online)
    })
    .await;

    // Both at once: neither change is lost.
    let photo = [&[0xFF, 0xD8, 0xFF][..], &[7; 500]].concat();
    tokio::join!(
        mac.account.rename_device(mac.id(), "Desk\u{202E}".into()),
        phone.account.rename_device(phone.id(), "Pocket".into()),
        phone.account.set_photo(Some(photo.clone())),
        mac.account.set_name("Sam".into()),
    );
    for machine in [&mac, &phone] {
        until("both have everything", || {
            let state = machine.state();
            machine.names() == ["Desk", "Pocket"]
                && (state.name.as_deref(), &state.photo) == (Some("Sam"), &Some(photo.clone()))
        })
        .await;
        assert_eq!(machine.state().problem, None);
    }
    assert_eq!(phone.sees(&mac).unwrap().own_name, "Studio");
    // Where computers are opened and devices are trusted they go by it too, and are still the same ones.
    until("the new names are everywhere", || {
        let host = phone.hosts.peer(&mac.device_key.public()).unwrap();
        let device = mac.trusted.peer(&phone.viewer_key.public()).unwrap();
        (&*host.name, &*device.name) == ("Desk", "Pocket")
    })
    .await;

    // One that was paired by hand is renamed only here.
    let own = SoftwareKey::new().public();
    let hosts = &phone.hosts;
    hosts.trust(&own, "Old PC".into(), None, None).unwrap();
    hosts.rename(&own, " Attic ").unwrap();
    hosts.rename(&own, "\u{200B}").unwrap();
    hosts.rename(&mac.device_key.public(), "Other").unwrap();
    assert_eq!(hosts.peer(&own).unwrap().name, "Attic");
    let known = hosts.peer(&mac.device_key.public()).unwrap();
    assert_eq!(known.name, "Desk");

    // It is there without the server, and a picture that isn't one is refused.
    let phone = phone.restarted(&server);
    assert_eq!(phone.names(), ["Desk", "Pocket"]);
    assert_eq!(phone.state().photo, Some(photo));
    phone.account.start();
    phone.account.set_photo(Some(b"<svg>".to_vec())).await;
    assert!(matches!(
        phone.state().problem,
        Some(AccountProblem::Device { .. })
    ));

    // An empty name gives a device back its own.
    phone.account.rename_device(phone.id(), " ".into()).await;
    phone.account.set_photo(None).await;
    until("the changes arrive", || {
        mac.names() == ["Desk", "Phone"] && mac.state().photo.is_none()
    })
    .await;
    phone.account.sign_out().await;
    assert_eq!((phone.state().name, phone.names()), (None, vec![]));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_name_from_the_server_is_only_a_name() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let hex = |json: String| -> String { json.bytes().map(|b| format!("{b:02x}")).collect() };
    let stranger = "f".repeat(32);
    let body = serde_json::json!({ "name": "\u{202E}Eve", "photo": "aGk=", "devices": { mac.id(): "Fake", stranger: "Extra" } });
    server.sql(&format!(
        "INSERT OR REPLACE INTO profiles SELECT id, 9, X'{}' FROM accounts;",
        hex(body.to_string())
    ));
    // Any change finds out that the server has another version.
    mac.account.set_name("Sam".into()).await;
    let state = mac.state();
    assert_eq!((state.name.as_deref(), state.photo), (Some("Sam"), None));
    assert_eq!(mac.names(), ["Fake"], "no device appears that isn't signed");
    assert_eq!(mac.sees(&mac).unwrap().own_name, "Studio");
}

/// The server hands the approving device another record than the one the new device committed to.
#[tokio::test(flavor = "multi_thread")]
async fn a_swapped_reveal_adds_nobody() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    laptop.sign_in("me").await;
    // It never gets to reveal its own.
    laptop.account.pause();
    until("the request arrives", || mac.state().request.is_some()).await;
    mac.account.look(mac.state().request.unwrap().id).await;
    let keys = (SoftwareKey::new(), SoftwareKey::new());
    let record = Record {
        viewer_key: public(&keys.0),
        device_key: public(&keys.1),
        name: "Laptop".into(),
        platform: Platform::Windows,
        look: None,
    }
    .write()
    .unwrap();
    let hex = |bytes: &[u8]| -> String { bytes.iter().map(|b| format!("{b:02x}")).collect() };
    let [id, ..] = server.join_of(&laptop);
    let id = hex(&id.unwrap());
    server.sql(&format!(
        "UPDATE joins SET reveal_nonce = X'{}', reveal_device = X'{}' WHERE id = X'{id}'",
        hex(&[7; 32]),
        hex(&record)
    ));
    until("the Mac drops the request", || {
        mac.state().request.is_none()
    })
    .await;
    let declined = || {
        let database = rusqlite::Connection::open(&server.database).unwrap();
        let sql = format!("SELECT declined FROM joins WHERE id = X'{id}'");
        database
            .query_row(&sql, [], |row| row.get::<_, bool>(0))
            .unwrap()
    };
    until("and says no to it", declined).await;
    mac.account.approve().await;
    assert_eq!(server.count_entries(), 1, "nobody was added");
    assert_eq!(mac.names(), ["Studio"]);
    laptop.account.resume();
    tokio::time::sleep(Duration::from_secs(1)).await;
    assert!(laptop.phase() != AccountPhase::Active && laptop.trusted.all().is_empty());
    assert!(mac.trusted.all().is_empty());
}

/// The server goes back to the list from before a removal. Devices that have the newer one keep it.
#[tokio::test(flavor = "multi_thread")]
async fn an_older_list_does_not_bring_a_removed_device_back() {
    let server = Server::start().await;
    let (mac, _) = first(&server, "Studio").await;
    let laptop = Machine::new(&server, "Laptop", DevicePlatform::Windows);
    let phone = Machine::new(&server, "Phone", DevicePlatform::Android);
    add(&laptop, &mac).await;
    add(&phone, &mac).await;
    until("the laptop knows the phone", || {
        laptop.names().contains(&"Phone".into())
    })
    .await;
    mac.account.remove(phone.id()).await;
    until("the laptop hears", || {
        !laptop.names().contains(&"Phone".into())
    })
    .await;
    until("the phone is out", || phone.is_out()).await;

    let newer = mac.list();
    let entries = newer.entries();
    let older = AccountLog::read(newer.account(), entries[..entries.len() - 1].to_vec()).unwrap();
    assert!(older.device(Id::of(&public(&phone.device_key))).is_some());
    server.shows(&older);
    let (viewer, device) = (phone.viewer_key.public(), phone.device_key.public());
    let (mac, laptop) = (mac.restarted(&server), laptop.restarted(&server));
    for machine in [&mac, &laptop] {
        machine.account.start();
        until("it connects", || machine.state().is_connected).await;
    }
    tokio::time::sleep(Duration::from_secs(2)).await;
    for machine in [&mac, &laptop] {
        assert_eq!(machine.phase(), AccountPhase::Active, "{}", machine.name);
        assert!(
            !machine.names().contains(&"Phone".into()),
            "{}",
            machine.name
        );
        assert!(machine.trusted.peer(&viewer).is_none(), "{}", machine.name);
        assert!(machine.hosts.peer(&device).is_none(), "{}", machine.name);
    }

    // A change on top of what it has: the server knows nothing newer. It gives up and says so.
    let changing = tokio::time::timeout(Duration::from_secs(60), mac.account.new_recovery_code());
    assert!(changing.await.is_ok(), "it doesn't try for ever");
    assert!(mac.state().problem.is_some());
    assert!(!mac.names().contains(&"Phone".into()));
    assert!(mac.trusted.peer(&viewer).is_none());
}
