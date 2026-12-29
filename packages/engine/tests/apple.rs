//! Signing in with Apple in a browser against the real server, with a key of our own as Apple's. The test does the browser's work.
mod support;

#[allow(dead_code)]
#[path = "../../../server/tests/common/keys.rs"]
mod keys;

use std::{
    collections::HashMap,
    path::PathBuf,
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicU32, Ordering},
    },
    time::Duration,
};

use jsonwebtoken::{Algorithm, EncodingKey, encode, get_current_timestamp};
use support::*;
use tiptop_engine::*;
use tiptop_server::{Config, ProviderConfig, serve};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    sync::{Notify, oneshot},
};

const WEB: &str = "com.biskremer.tiptop.web";
const GOOGLE: &str = "tiptop.apps.googleusercontent.com";

struct Server {
    address: String,
    key: EncodingKey,
    database: PathBuf,
    stop: Option<oneshot::Sender<()>>,
}

impl Server {
    async fn start(knows_apple: bool) -> Self {
        Self::start_with(|config| {
            if !knows_apple {
                config.apple_web = None;
            }
        })
        .await
    }

    async fn start_with(change: impl FnOnce(&mut Config)) -> Self {
        static COUNT: AtomicU32 = AtomicU32::new(0);
        let count = COUNT.fetch_add(1, Ordering::Relaxed);
        let database =
            std::env::temp_dir().join(format!("tiptop-apple-{}-{count}.db", std::process::id()));
        let key = keys::rsa_key();
        let (_, keys_url) = keys::Keys::serve(&[keys::public(&key, Algorithm::RS256, "a")]).await;
        let mut config = Config::new(vec!["127.0.0.1".into()], database.clone());
        config.loose_limits = true;
        config.apple_web = Some(ProviderConfig {
            keys_url: keys_url.clone(),
            ..ProviderConfig::apple(vec![WEB.into()])
        });
        config.providers = vec![ProviderConfig {
            keys_url,
            ..ProviderConfig::google(vec![GOOGLE.into()])
        }];
        change(&mut config);
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap().to_string();
        let (stop, stopped) = oneshot::channel::<()>();
        tokio::spawn(serve(listener, config, async { drop(stopped.await) }));
        Server {
            address,
            key,
            database,
            stop: Some(stop),
        }
    }

    fn device(&self, device_key: Arc<dyn SigningKey>) -> AccountService {
        self.device_through(&self.address, device_key)
    }

    fn device_through(&self, address: &str, device_key: Arc<dyn SigningKey>) -> AccountService {
        let storage = Arc::new(Memory::default());
        AccountService::new(AccountSetup {
            server: format!("http://{address}"),
            name: "Tower".into(),
            platform: DevicePlatform::Windows,
            look: None,
            version: "0.1".into(),
            build: 0,
            key: SoftwareKey::new(),
            device_key,
            storage: storage.clone(),
            hosts: Arc::new(PeerStore::hosts(storage.clone()).unwrap()),
            devices: Arc::new(PeerStore::devices(storage).unwrap()),
            events: Arc::new(News),
            called: Arc::new(|_| {}),
        })
        .unwrap()
    }

    /// The person signs in on Apple's page or says no, and the browser is led back. Returns where to.
    async fn sign_in(&self, page: &str, says_yes: bool) -> String {
        let query = page
            .strip_prefix("https://appleid.apple.com/auth/authorize?")
            .unwrap();
        let asked: HashMap<&str, String> = query
            .split('&')
            .map(|pair| pair.split_once('=').unwrap())
            .map(|(name, value)| (name, plain(value)))
            .collect();
        let back = format!("http://{}/v1/apple/return", self.address);
        for (name, wanted) in [
            ("client_id", WEB),
            ("redirect_uri", &back),
            ("response_type", "code id_token"),
            ("response_mode", "form_post"),
            ("scope", "name email"),
        ] {
            assert_eq!(asked[name], wanted);
        }
        let claims = serde_json::json!({
            "iss": "https://appleid.apple.com", "aud": WEB, "sub": "001234.abcdef",
            "exp": get_current_timestamp() + 3600, "nonce": asked["nonce"],
        });
        let token = encode(&keys::header(Algorithm::RS256, "a"), &claims, &self.key).unwrap();
        // {"name":{"firstName":"Sam","lastName":"Doe"}}
        let user =
            "%7B%22name%22%3A%7B%22firstName%22%3A%22Sam%22%2C%22lastName%22%3A%22Doe%22%7D%7D";
        let form = match says_yes {
            true => format!(
                "state={}&code=c&id_token={token}&user={user}",
                asked["state"]
            ),
            false => format!("state={}&error=user_cancelled_authorize", asked["state"]),
        };
        let request = format!(
            "POST /v1/apple/return HTTP/1.1\r\nhost: {}\r\ncontent-type: application/x-www-form-urlencoded\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{form}",
            self.address,
            form.len(),
        );
        let mut browser = TcpStream::connect(&self.address).await.unwrap();
        browser.write_all(request.as_bytes()).await.unwrap();
        let mut answer = String::new();
        browser.read_to_string(&mut answer).await.unwrap();
        // Android's way back is a button on a page, the others are led there.
        let (from, to) = match answer.starts_with("HTTP/1.1 303") {
            true => ("location: ", "\r\n"),
            false => ("href=\"", "\""),
        };
        let link = answer.split_once(from).unwrap().1;
        link.split_once(to).unwrap().0.replace("&amp;", "&")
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

fn plain(text: &str) -> String {
    let mut parts = text.split('%');
    let mut bytes = parts.next().unwrap().as_bytes().to_vec();
    for part in parts {
        bytes.push(u8::from_str_radix(&part[..2], 16).unwrap());
        bytes.extend_from_slice(&part.as_bytes()[2..]);
    }
    String::from_utf8(bytes).unwrap()
}

struct News;
impl AccountEvents for News {
    fn changed(&self) -> Result<(), PlatformError> {
        Ok(())
    }
}

/// What the person does in their browser.
#[derive(Clone, Copy, PartialEq)]
enum Does {
    SignsIn,
    SaysNo,
    Leaves,
    /// The app hands over an answer that isn't its own.
    BringsAnother,
}

struct Browser {
    server: Arc<Server>,
    does: Does,
    opened: Mutex<Vec<String>>,
}

#[async_trait::async_trait]
impl AppleBrowser for Browser {
    async fn ask(&self, page: String, state: String) -> Result<String, PlatformError> {
        self.opened.lock().unwrap().push(page.clone());
        if self.does == Does::Leaves {
            return Err(PlatformError::Cancelled);
        }
        let back = self.server.sign_in(&page, self.does != Does::SaysNo).await;
        assert!(is_apple_answer(back.clone(), state.clone()));
        let another = back.replace(&state, &"ab".repeat(32));
        assert!(!is_apple_answer(another.clone(), state));
        Ok(if self.does == Does::BringsAnother {
            another
        } else {
            back
        })
    }
}

/// Google's answer about someone, with our key as Google's.
struct Google(Arc<Server>);

#[async_trait::async_trait]
impl IdTokens for Google {
    async fn ask(&self, nonce: String) -> Result<String, PlatformError> {
        let claims = serde_json::json!({
            "iss": "https://accounts.google.com", "aud": GOOGLE, "sub": "1234567890",
            "exp": get_current_timestamp() + 3600, "nonce": nonce,
        });
        Ok(encode(&keys::header(Algorithm::RS256, "a"), &claims, &self.0.key).unwrap())
    }
}

fn browser(server: &Arc<Server>, does: Does) -> Arc<Browser> {
    Arc::new(Browser {
        server: server.clone(),
        does,
        opened: Mutex::default(),
    })
}

const WINDOWS: AppleWay = AppleWay::Windows { port: 49152 };

#[tokio::test(flavor = "multi_thread")]
async fn a_person_signs_in_and_their_name_is_suggested() {
    let server = Arc::new(Server::start(true).await);
    let first = server.device(SoftwareKey::new());
    first
        .sign_in_with_apple(WINDOWS, browser(&server, Does::SignsIn))
        .await;
    let state = first.state();
    assert_eq!((state.phase, state.problem), (AccountPhase::Active, None));
    first.recovery_code_saved();
    for _ in 0..500 {
        if first.state().name.is_some() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    assert_eq!(first.state().name.as_deref(), Some("Sam Doe"));
    // The other ways lead the same person to the same account.
    for way in [AppleWay::Linux { port: 1024 }, AppleWay::Android] {
        let next = server.device(SoftwareKey::new());
        next.sign_in_with_apple(way, browser(&server, Does::SignsIn))
            .await;
        let waiting = AccountPhase::Waiting { code: None };
        assert_eq!((next.state().phase, next.state().problem), (waiting, None));
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_no_ends_quietly_and_another_answer_signs_nobody_in() {
    let server = Arc::new(Server::start(true).await);
    let device = server.device(SoftwareKey::new());
    for (does, problem) in [
        (Does::SaysNo, None),
        (Does::Leaves, None),
        (Does::BringsAnother, Some(AccountProblem::SignInFailed)),
    ] {
        device
            .sign_in_with_apple(WINDOWS, browser(&server, does))
            .await;
        let state = device.state();
        assert_eq!(
            (state.phase, state.problem),
            (AccountPhase::SignedOut, problem)
        );
    }
    device
        .sign_in_with_apple(WINDOWS, browser(&server, Does::SignsIn))
        .await;
    assert_eq!(device.state().phase, AccountPhase::Active);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_server_that_doesnt_know_it_says_so_before_the_page_opens() {
    let server = Arc::new(Server::start(false).await);
    let (device, browser) = (
        server.device(SoftwareKey::new()),
        browser(&server, Does::SignsIn),
    );
    device.sign_in_with_apple(WINDOWS, browser.clone()).await;
    let state = device.state();
    let problem = Some(AccountProblem::NoAppleHere);
    assert_eq!(
        (state.phase, state.problem),
        (AccountPhase::SignedOut, problem)
    );
    assert!(browser.opened.lock().unwrap().is_empty());
}

/// On the way to the server: stops the last question before the page opens, and lets it go on when it is told to.
struct Gate {
    address: String,
    is_asked: Arc<Notify>,
    may_go_on: Arc<Notify>,
}

impl Gate {
    async fn before(server: &Server) -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let gate = Gate {
            address: listener.local_addr().unwrap().to_string(),
            is_asked: Arc::default(),
            may_go_on: Arc::default(),
        };
        let (is_asked, may_go_on) = (gate.is_asked.clone(), gate.may_go_on.clone());
        let server = server.address.clone();
        tokio::spawn(async move {
            while let Ok((app, _)) = listener.accept().await {
                let (is_asked, may_go_on) = (is_asked.clone(), may_go_on.clone());
                let server = TcpStream::connect(&server).await.unwrap();
                tokio::spawn(async move {
                    let (mut from_app, mut to_app) = app.into_split();
                    let (mut from_server, mut to_server) = server.into_split();
                    tokio::spawn(async move {
                        let _ = tokio::io::copy(&mut from_server, &mut to_app).await;
                    });
                    let mut bytes = vec![0; 64 * 1024];
                    while let Ok(count @ 1..) = from_app.read(&mut bytes).await {
                        if bytes[..count].starts_with(b"GET /v1/apple/app") {
                            is_asked.notify_one();
                            may_go_on.notified().await;
                        }
                        if to_server.write_all(&bytes[..count]).await.is_err() {
                            return;
                        }
                    }
                });
            }
        });
        gate
    }
}

/// Not "try again": that never helps here.
#[tokio::test(flavor = "multi_thread")]
async fn whoever_has_no_account_on_a_server_without_new_ones_hears_that() {
    for takes_new in [false, true] {
        let server = Arc::new(Server::start_with(|config| config.new_accounts = takes_new).await);
        let (by_google, by_apple) = (
            server.device(SoftwareKey::new()),
            server.device(SoftwareKey::new()),
        );
        by_google
            .sign_in("google".into(), Arc::new(Google(server.clone())))
            .await;
        by_apple
            .sign_in_with_apple(WINDOWS, browser(&server, Does::SignsIn))
            .await;
        let wanted = match takes_new {
            true => (AccountPhase::Active, None),
            false => (AccountPhase::SignedOut, Some(AccountProblem::NoAccountHere)),
        };
        for state in [by_google.state(), by_apple.state()] {
            assert_eq!((state.phase, state.problem), wanted);
        }
    }
}

/// "Not now" in the app holds for the whole sign-in.
#[tokio::test(flavor = "multi_thread")]
async fn whoever_changes_their_mind_sees_no_page_and_is_not_signed_in() {
    /// The last step before our server hears of it: the person leaves right then.
    struct Leaving {
        key: Arc<SoftwareKey>,
        account: Arc<OnceLock<Arc<AccountService>>>,
    }
    #[async_trait::async_trait]
    impl SigningKey for Leaving {
        fn public_key(&self) -> Result<Vec<u8>, PlatformError> {
            self.key.public_key()
        }
        fn existing_public_key(&self) -> Result<Option<Vec<u8>>, PlatformError> {
            self.key.existing_public_key()
        }
        async fn sign(
            &self,
            message: Vec<u8>,
            reason: SignReason,
        ) -> Result<Vec<u8>, PlatformError> {
            if let Some(account) = self.account.get() {
                account.cancel_joining();
            }
            self.key.sign(message, reason).await
        }
    }
    let server = Arc::new(Server::start(true).await);

    // Right before the page would open.
    let gate = Gate::before(&server).await;
    let account = Arc::new(server.device_through(&gate.address, SoftwareKey::new()));
    let asked = browser(&server, Does::SignsIn);
    let signing_in = {
        let (account, asked) = (account.clone(), asked.clone());
        tokio::spawn(async move { account.sign_in_with_apple(WINDOWS, asked).await })
    };
    let limit = Duration::from_secs(60);
    let is_asked = tokio::time::timeout(limit, gate.is_asked.notified());
    is_asked.await.expect("the server was never asked");
    assert_eq!(account.state().phase, AccountPhase::Working);
    account.cancel_joining();
    gate.may_go_on.notify_one();
    signing_in.await.unwrap();
    assert!(asked.opened.lock().unwrap().is_empty());

    let place = Arc::new(OnceLock::new());
    let account = Arc::new(server.device(Arc::new(Leaving {
        key: SoftwareKey::new(),
        account: place.clone(),
    })));
    assert!(place.set(account.clone()).is_ok());
    account
        .sign_in_with_apple(WINDOWS, browser(&server, Does::SignsIn))
        .await;
    let state = account.state();
    let nothing = AccountState {
        stay: state.stay,
        ..AccountState::default()
    };
    assert_eq!(state, nothing);
    let database = rusqlite::Connection::open(&server.database).unwrap();
    let known: u32 = database
        .query_row("SELECT count(*) FROM accounts", [], |row| row.get(0))
        .unwrap();
    assert_eq!(known, 0, "the server never heard who it was");
}
