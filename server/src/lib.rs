//! The account server from `packages/protocol/ACCOUNT.md`. It keeps signed lists of devices and passes messages
//! between them. It can't add a device, open one, or read what they send each other.

mod address;
mod api;
mod apple;
mod challenge;
mod config;
mod error;
mod hub;
mod idtoken;
mod limits;
mod live;
mod note;
mod patience;
mod push;
mod relay;
mod store;
mod traffic;

pub use address::AddressKey;
pub use config::{
    Config, GooglePush, ProviderConfig, PushService, PushServices, database, is_private,
};
pub use store::Store;

use axum::{
    Router,
    body::Body,
    extract::{DefaultBodyLimit, FromRequestParts, Request, State},
    http::{
        HeaderValue, StatusCode,
        header::{AUTHORIZATION, CACHE_CONTROL},
        request::Parts,
    },
    middleware::{Next, from_fn_with_state},
    response::Response,
    routing::{delete, get, post, put},
};
use base64::{Engine, prelude::BASE64_STANDARD};
use error::{Fail, Result};
use hyper::{body::Incoming, server::conn::http1, service::service_fn};
use hyper_util::rt::{TokioIo, TokioTimer};
use limits::{Rule, Who};
use patience::Patience;
use serde::Deserialize;
use std::{net::IpAddr, pin::pin, sync::Arc, time::Duration};
use tiptop_account::{Hash, Nonce, base64_bytes, sha256};
use tokio::{
    net::{TcpListener, TcpStream},
    select,
    sync::Semaphore,
    time::{interval, sleep, timeout},
};
use tower::ServiceExt;

/// The largest real request is a sign-in with its ID token, about 4 KiB.
const LARGEST_BODY: usize = 16 * 1024;
/// With a picture in base64, inside base64.
const LARGEST_PROFILE: usize = 176 * 1024;
const CONNECTIONS: usize = 20_000;
const LIVE_SOCKETS: usize = 20_000;

struct App {
    config: Config,
    store: Store,
    providers: Vec<idtoken::Provider>,
    /// Only with a Services ID in the settings.
    apple: Option<apple::InBrowser>,
    challenges: challenge::Challenges,
    limits: limits::Limits,
    /// Only for the weekly note, which is remembered much longer than everything else.
    note_limits: limits::Limits,
    hub: hub::Hub,
    /// Only with a key from Apple in the settings.
    bell: Option<push::Bell>,
    traffic: traffic::Traffic,
    notes: note::Notes,
    live_slots: Arc<Semaphore>,
    relay_slots: Arc<Semaphore>,
}

/// Serves until `stop` finishes. Plain HTTP: put a proxy with TLS in front.
pub async fn serve(
    listener: TcpListener,
    config: Config,
    stop: impl Future<Output = ()>,
) -> Result<(), String> {
    let address = listener.local_addr().map_err(|error| error.to_string())?;
    if config.test_provider {
        if !is_private(address.ip()) {
            return Err(format!(
                "The test provider lets anyone sign in as anyone, so it only runs on a private address, not {address}."
            ));
        }
        tracing::warn!(
            "TEST PROVIDER IS ON: anyone who can reach {address} can sign in as anyone. Never use real accounts here."
        );
    }
    if !config.behind_proxy && !(is_private(address.ip()) && config.sign_in_providers().is_empty())
    {
        tracing::warn!(
            "Set TIPTOP_BEHIND_PROXY=1 behind a proxy. Without it everyone shares one rate limit, and one stranger can use it up."
        );
    }
    if !config.new_accounts {
        tracing::info!("no new accounts, because of TIPTOP_NO_NEW_ACCOUNTS");
    }
    let store = Store::open(&config.database).map_err(|error| {
        format!(
            "Can't open the database {}: {error}",
            config.database.display()
        )
    })?;
    match &config.address_key {
        None => tracing::warn!(
            "Without a TIPTOP_ADDRESS_KEY that works Apple and Google don't open the same account for the same address."
        ),
        Some(key) => {
            let fits = store.use_address_key(&key.check_value());
            if fits.map_err(|error| format!("Can't read the database: {error}"))? {
                tracing::info!("Apple and Google open the same account for the same address");
            } else {
                tracing::error!(
                    "TIPTOP_ADDRESS_KEY isn't the key this database was used with, so addresses are ignored. \
                     Put the old key back. If it is lost, run --forget-addresses and start again."
                );
            }
        }
    }
    let (bell, sending) = push::Bell::start(&store, config.push.clone());
    if bell.is_none() {
        tracing::info!(
            "Without a key from Apple or Google nobody is notified when a new device asks"
        );
    }
    if config.weekly_note {
        tracing::info!("takes the weekly note, because of TIPTOP_WEEKLY_NOTE");
    }
    let relays = config.relays;
    let app = Arc::new(App {
        providers: config
            .sign_in_providers()
            .into_iter()
            .map(idtoken::Provider::new)
            .collect(),
        apple: config.apple_web.clone().map(apple::InBrowser::new),
        limits: limits::Limits::new(config.loose_limits, limits::MOST_REMEMBERED),
        note_limits: limits::Limits::new(config.loose_limits, config.note_callers),
        traffic: traffic::Traffic::new(
            config.relay_per_account,
            config.relay_in_all,
            config.relay_speed,
        ),
        notes: note::Notes::open(&config.database, config.weekly_note, store::now()),
        config,
        store,
        challenges: challenge::Challenges::new(),
        hub: Default::default(),
        bell,
        live_slots: Arc::new(Semaphore::new(LIVE_SOCKETS)),
        relay_slots: Arc::new(Semaphore::new(relays as usize)),
    });
    let cleaning = tokio::spawn(clean(app.clone()));
    let router = router(app.clone());
    let connections = Arc::new(Semaphore::new(CONNECTIONS));
    tracing::info!(%address, "listening");

    let mut stop = pin!(stop);
    loop {
        let accept = async {
            let slot = connections.clone().acquire_owned().await;
            (listener.accept().await, slot)
        };
        let (accepted, slot) = select! {
            accepted = accept => accepted,
            _ = &mut stop => break,
        };
        match accepted {
            Ok((stream, peer)) => {
                let connection =
                    serve_connection(stream, peer.ip(), router.clone(), app.config.behind_proxy);
                tokio::spawn(async move {
                    let _slot = slot;
                    connection.await;
                });
            }
            Err(error) => {
                // Usually too many open files. Trying again at once would only spin.
                tracing::error!(%error, "can't accept a connection");
                sleep(Duration::from_millis(100)).await;
            }
        }
    }

    tracing::info!("stopping");
    cleaning.abort();
    for sending in sending {
        sending.abort();
    }
    app.hub.close_all();
    let sockets = async {
        let _ = app.live_slots.acquire_many(LIVE_SOCKETS as u32).await;
        let _ = app.relay_slots.acquire_many(relays).await;
    };
    let _ = timeout(Duration::from_secs(5), sockets).await;
    app.store.finish();
    Ok(())
}

async fn serve_connection(stream: TcpStream, peer: IpAddr, router: Router, behind_proxy: bool) {
    // The relay carries mouse movements: nothing may wait for a fuller packet.
    let _ = stream.set_nodelay(true);
    let service = service_fn(move |request: hyper::Request<Incoming>| {
        let mut request = request.map(Body::new);
        request.extensions_mut().insert(Peer(peer));
        router.clone().oneshot(request)
    });
    // A proxy deals with slow callers itself, and keeps idle connections open to use again.
    let patience = Duration::from_secs(if behind_proxy { 150 } else { 15 });
    let mut http = http1::Builder::new();
    http.timer(TokioTimer::new())
        .header_read_timeout(patience)
        .max_buf_size(32 * 1024);
    // Errors here are callers that left or don't speak HTTP.
    let _ = http
        .serve_connection(TokioIo::new(Patience::new(stream)), service)
        .with_upgrades()
        .await;
}

fn router(app: Arc<App>) -> Router {
    let mut v1 = Router::new()
        .route("/health", get(api::health))
        .route("/challenge", post(api::challenge))
        .route("/signin", post(api::sign_in))
        .route("/token", post(api::token))
        .route("/head", get(api::head))
        .route("/entries", get(api::entries).post(api::add_entry))
        .route("/devices", get(api::devices))
        .route(
            "/profile",
            get(api::profile)
                .put(api::set_profile)
                .layer(DefaultBodyLimit::max(LARGEST_PROFILE)),
        )
        .route("/push", put(api::set_push).delete(api::unset_push))
        .route("/joins", get(api::joins).post(api::ask))
        .route("/joins/{id}/answer", post(api::answer))
        .route("/joins/{id}/reveal", post(api::reveal))
        .route("/joins/{id}/decline", post(api::decline))
        .route("/account", delete(api::delete_account))
        .route("/signins", get(api::sign_ins))
        .route("/signins/{provider}", delete(api::take_off))
        .route("/live", get(live::open))
        .route("/relay", get(relay::open));
    // Without the setting these addresses don't exist, whatever is asked of them.
    if app.apple.is_some() {
        v1 = v1
            .route("/apple/return", post(apple::come_back))
            .route("/apple/collect", post(apple::collect))
            .route("/apple/app", get(apple::app_link));
    }
    if app.config.weekly_note {
        let largest = DefaultBodyLimit::max(note::LARGEST);
        v1 = v1.route("/note", post(note::take).layer(largest));
    }
    let mut all = Router::new().nest("/v1", v1);
    if !app.config.android_fingerprints.is_empty() {
        all = all.route("/.well-known/assetlinks.json", get(apple::android_app));
    }
    all.fallback(async || Fail::missing("notFound"))
        .method_not_allowed_fallback(async || Fail(StatusCode::METHOD_NOT_ALLOWED, "method"))
        .layer(DefaultBodyLimit::max(LARGEST_BODY))
        .layer(from_fn_with_state(app.clone(), front_door))
        .with_state(app)
}

#[derive(Clone, Copy)]
struct Peer(IpAddr);

/// Every request passes here first.
async fn front_door(
    State(app): State<Arc<App>>,
    mut request: Request,
    next: Next,
) -> Result<Response> {
    let Peer(peer) = *request.extensions().get::<Peer>().ok_or(Fail::BROKEN)?;
    let who = limits::caller(peer, request.headers(), app.config.behind_proxy);
    app.limits.check(Rule::Request, who)?;
    request.extensions_mut().insert(who);
    // WebSockets are answered at once and carry on outside of this.
    let answer = timeout(app.config.answer_within, next.run(request)).await;
    let mut answer = answer.map_err(|_| Fail(StatusCode::REQUEST_TIMEOUT, "timeout"))?;
    answer
        .headers_mut()
        .insert(CACHE_CONTROL, HeaderValue::from_static("no-store"));
    Ok(answer)
}

/// The hash of the token a request carries. The token itself goes no further.
struct Token(Hash);

impl Token {
    fn make() -> (String, Hash) {
        let text = BASE64_STANDARD.encode(challenge::random::<32>());
        let hash = sha256(&[text.as_bytes()]);
        (text, hash)
    }
}

impl<S: Send + Sync> FromRequestParts<S> for Token {
    type Rejection = Fail;
    async fn from_request_parts(parts: &mut Parts, _: &S) -> Result<Self> {
        let header = parts.headers.get(AUTHORIZATION).ok_or(Fail::TOKEN)?;
        let token = header
            .as_bytes()
            .strip_prefix(b"Bearer ")
            .ok_or(Fail::TOKEN)?;
        Ok(Token(sha256(&[token])))
    }
}

impl App {
    /// Looks up who a token belongs to and does the work in the same transaction, so a device that was just
    /// removed can't slip in between.
    async fn signed_in<T: Send + 'static>(
        self: &Arc<Self>,
        token: Token,
        work: impl FnOnce(&rusqlite::Transaction, store::Caller) -> Result<T> + Send + 'static,
    ) -> Result<T> {
        let app = self.clone();
        let run = self.store.run(move |db| {
            let caller = store::caller(db, &token.0)?;
            // Counted per device: someone else on the account must not be able to use up the owner's share.
            app.limits.check(Rule::Device, Who::Device(caller.device))?;
            work(db, caller)
        });
        run.await
    }

    /// Who this person is, according to the provider.
    async fn person(&self, provider: &str, id_token: &str, nonce: &Nonce) -> Result<store::Person> {
        // The second one and the addresses are for trying how sign-ins are joined, and never in a release build.
        let is_test = provider == "test" || cfg!(debug_assertions) && provider == "test2";
        if is_test && self.config.test_provider {
            #[derive(Deserialize)]
            struct TestToken {
                sub: String,
                #[serde(with = "base64_bytes")]
                nonce: Nonce,
                #[serde(flatten)]
                claims: address::Claims,
            }
            let token: TestToken = serde_json::from_str(id_token).map_err(|_| Fail::SIGN_IN)?;
            return if token.nonce == *nonce {
                Ok(store::Person {
                    provider: provider.into(),
                    subject: token.sub,
                    address: self.fingerprint(
                        (token.claims.address("google")).filter(|_| cfg!(debug_assertions)),
                    ),
                })
            } else {
                Err(Fail::SIGN_IN)
            };
        }
        let known = self.providers.iter().find(|known| known.name() == provider);
        let person = known
            .ok_or(Fail::bad("provider"))?
            .person(id_token, &BASE64_STANDARD.encode(nonce))
            .await?;
        Ok(store::Person {
            provider: provider.into(),
            subject: person.subject,
            address: self.fingerprint(person.address),
        })
    }

    /// With the check value of the key it is made with.
    fn fingerprint(&self, address: Option<String>) -> Option<(Hash, Hash)> {
        let key = self.config.address_key.as_ref()?;
        Some((key.fingerprint(&address?), key.check_value()))
    }
}

async fn clean(app: Arc<App>) {
    let mut minute = interval(Duration::from_secs(60));
    loop {
        minute.tick().await;
        app.challenges.clean();
        if let Some(apple) = &app.apple {
            apple.clean();
        }
        app.limits.clean();
        app.note_limits.clean();
        app.traffic.clean();
        app.notes.tidy(store::now());
        let connected = app.hub.connected();
        let cleaned = app.store.run(move |db| {
            store::still_here(db, &connected)?;
            store::clean(db)
        });
        let _ = cleaned.await;
    }
}
