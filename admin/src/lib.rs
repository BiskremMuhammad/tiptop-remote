//! Tiptop's admin page. A program of its own: it can't reach the app's server, its data or its keys, and it can't open a device.

mod board;
mod config;
mod fail;
mod insights;
mod job;
mod limits;
mod login;
mod notes;
mod release;
mod releasers;
mod second;
mod secret;
mod store;
mod team;
mod testers;
mod token;
mod totals;

pub use board::Places;
pub use config::{Config, Provider, database};
pub use job::Settings as Release;
pub use store::{Store, forget_second_step};

use axum::{
    Router,
    extract::{DefaultBodyLimit, Request, State},
    http::{
        HeaderName, HeaderValue, Method,
        header::{
            CACHE_CONTROL, CONTENT_SECURITY_POLICY, CONTENT_TYPE, HOST, ORIGIN, REFERRER_POLICY,
            X_CONTENT_TYPE_OPTIONS,
        },
    },
    middleware::{Next, from_fn_with_state},
    response::Response,
    routing::{get, post},
};
use fail::{Fail, Result};
use limits::{Limits, Rule, caller};
use std::{sync::Arc, time::Duration};
use url::Url;
use webauthn_rs::{Webauthn, WebauthnBuilder};

/// The largest real one is an ID token or a new passkey, about 4 KiB.
const LARGEST_BODY: usize = 32 * 1024;

/// How long a question to a passkey counts.
const ASKED: Duration = Duration::from_secs(120);

struct App {
    board: board::Board,
    website: testers::Website,
    release: release::Releases,
    config: Config,
    store: Store,
    checkers: Vec<token::Checker>,
    limits: Limits,
    starts: secret::Waiting<login::Start>,
    halves: secret::Waiting<login::Half>,
    asked: secret::Waiting<second::Asked>,
    /// The secrets of authenticators that somebody is setting up.
    new_codes: secret::Waiting<[u8; 20]>,
    passkeys: Webauthn,
}

impl App {
    fn checker(&self, provider: &str) -> Option<&token::Checker> {
        self.checkers
            .iter()
            .find(|one| one.provider.name == provider)
    }
}

pub fn router(mut config: Config) -> Result<Router, String> {
    let store = Store::open(&config.database).map_err(|error| {
        format!(
            "Can't open the database {}: {error}",
            config.database.display()
        )
    })?;
    // Exactly our name and our address: no neighbour, no other port.
    let origin = Url::parse(&config.origin()).map_err(|error| error.to_string())?;
    let passkeys = WebauthnBuilder::new(&config.host, &origin)
        .and_then(|one| one.rp_name("Tiptop Dashboard").timeout(ASKED).build());
    let app = Arc::new(App {
        board: board::Board::new(config.places.clone()),
        website: testers::Website::default(),
        release: release::Releases::new(config.release.take()),
        passkeys: passkeys.map_err(|error| error.to_string())?,
        asked: secret::Waiting::new(ASKED),
        new_codes: secret::Waiting::new(config.step_lives),
        checkers: config
            .providers
            .iter()
            .cloned()
            .map(token::Checker::new)
            .collect(),
        limits: Limits::default(),
        starts: secret::Waiting::new(config.step_lives),
        halves: secret::Waiting::new(config.step_lives),
        store,
        config,
    });
    if app.config.looks {
        insights::start(&app);
    }
    let file = |kind: &'static str, bytes: &'static [u8]| {
        get(async move || ([(CONTENT_TYPE, kind)], bytes))
    };
    // The same pictures lie in the public repository.
    macro_rules! pictures {
        ($($name:literal)*) => {
            Router::new()$(.route(
                concat!("/img/", $name, ".webp"),
                file("image/webp", include_bytes!(concat!("../page/img/", $name, ".webp"))),
            ))*
        };
    }
    let pictures = pictures!(
        "logo-light" "logo-dark" "logo-small-light" "logo-small-dark"
        "mac" "iphone" "android" "windows" "website" "server" "signer"
    );
    let router = pictures
        .route(
            "/",
            file(
                "text/html; charset=utf-8",
                include_bytes!("../page/index.html"),
            ),
        )
        .route(
            "/admin.css",
            file(
                "text/css; charset=utf-8",
                include_bytes!("../page/admin.css"),
            ),
        )
        .route(
            "/look.js",
            file(
                "text/javascript; charset=utf-8",
                include_bytes!("../page/look.js"),
            ),
        )
        .route(
            "/testers.js",
            file(
                "text/javascript; charset=utf-8",
                include_bytes!("../page/testers.js"),
            ),
        )
        .route(
            "/admin.js",
            file(
                "text/javascript; charset=utf-8",
                include_bytes!("../page/admin.js"),
            ),
        )
        .route(
            "/release.js",
            file(
                "text/javascript; charset=utf-8",
                include_bytes!("../page/release.js"),
            ),
        )
        .route(
            "/releasers.js",
            file(
                "text/javascript; charset=utf-8",
                include_bytes!("../page/releasers.js"),
            ),
        )
        .route(
            "/insights.js",
            file(
                "text/javascript; charset=utf-8",
                include_bytes!("../page/insights.js"),
            ),
        )
        .route(
            "/good.js",
            file(
                "text/javascript; charset=utf-8",
                include_bytes!("../page/good.js"),
            ),
        )
        .route(
            "/insights.css",
            file(
                "text/css; charset=utf-8",
                include_bytes!("../page/insights.css"),
            ),
        )
        .route(
            "/good.css",
            file(
                "text/css; charset=utf-8",
                include_bytes!("../page/good.css"),
            ),
        )
        .route(
            "/icon.svg",
            file(
                "image/svg+xml",
                include_bytes!("../../design/icon/icon-small.svg"),
            ),
        )
        .route(
            "/google.png",
            file("image/png", include_bytes!("../page/google.png")),
        )
        .route(
            "/apple.svg",
            file("image/svg+xml", include_bytes!("../page/apple.svg")),
        )
        .route("/health", get(health))
        .route("/in/google", post(login::google))
        .route("/in/apple", post(login::apple))
        .route("/api/me", get(login::me))
        .route("/api/board", get(board::board))
        .route("/api/team", get(team::team))
        .route("/api/testers", get(testers::testers))
        .route("/testers.json", get(testers::list))
        .route("/api/insights", get(insights::insights))
        .route("/api/start", post(login::start))
        .route("/api/out", post(login::out))
        .route("/api/out/everywhere", post(second::out_everywhere))
        .route("/api/signin/ask", post(second::ask_sign_in))
        .route("/api/signin", post(second::sign_in))
        .route("/api/second/ask", post(second::ask_second))
        .route("/api/second", post(second::second))
        .route("/api/setup", post(second::set_up))
        .route("/api/passkey", post(second::add_passkey))
        .route("/api/passkey/name", post(second::rename))
        .route("/api/code", post(second::add_code))
        .route("/api/releasekey", post(releasers::add_key))
        .route("/api/releasekeys", get(releasers::stand))
        .route("/api/release", get(release::now_at).post(release::release))
        .route("/api/release/ask", post(release::ask))
        .route("/api/release/hold", post(release::hold))
        .route("/api/ask", post(second::ask))
        .route("/api/do", post(second::act));
    Ok(router
        .fallback(async || Fail::NOT_HERE)
        .layer(DefaultBodyLimit::max(LARGEST_BODY))
        .layer(from_fn_with_state(app.clone(), front_door))
        .with_state(app))
}

async fn health(State(app): State<Arc<App>>) -> axum::Json<serde_json::Value> {
    axum::Json(serde_json::json!({ "build": app.config.build }))
}

/// Nothing from elsewhere, no page around ours, and only our own script.
const POLICY: &str = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; \
    form-action 'none'; frame-ancestors 'none'; base-uri 'none'";

/// Every request passes here first.
async fn front_door(State(app): State<Arc<App>>, request: Request, next: Next) -> Response {
    let is_picture = request.uri().path().starts_with("/img/");
    let mut answer = match may_enter(&app, &request) {
        Ok(()) => next.run(request).await,
        Err(fail) => axum::response::IntoResponse::into_response(fail),
    };
    // Nobody on the way keeps anything or puts something into it. Only the browser itself keeps the pictures, so they don't come again with each look.
    let keeps = if is_picture && answer.status().is_success() {
        "private, max-age=3600, no-transform"
    } else {
        "no-store, no-transform"
    };
    let own = |name| HeaderName::from_static(name);
    for (name, value) in [
        (CACHE_CONTROL, keeps),
        (own("x-robots-tag"), "noindex, nofollow"),
        (CONTENT_SECURITY_POLICY, POLICY),
        (X_CONTENT_TYPE_OPTIONS, "nosniff"),
        (REFERRER_POLICY, "no-referrer"),
        (own("cross-origin-opener-policy"), "same-origin"),
        (own("cross-origin-resource-policy"), "same-origin"),
        (
            own("permissions-policy"),
            "publickey-credentials-get=(self), publickey-credentials-create=(self)",
        ),
    ] {
        answer
            .headers_mut()
            .insert(name, HeaderValue::from_static(value));
    }
    answer
}

fn may_enter(app: &App, request: &Request) -> Result<()> {
    let (headers, path) = (request.headers(), request.uri().path());
    // The machine asks this without a name, whether a new version works.
    if path == "/health" {
        return Ok(());
    }
    app.limits.count(Rule::Request(caller(headers)))?;
    let says = |name| headers.get(name).and_then(|value| value.to_str().ok());
    if says(HOST) != Some(&app.config.host) {
        return Err(Fail::NOT_HERE);
    }
    // A browser says truly where a request comes from. Only the answers of Google and Apple come from elsewhere: they need the cookie of their start.
    let is_answer = path.starts_with("/in/");
    if request.method() != Method::GET && !is_answer && says(ORIGIN) != Some(&*app.config.origin())
    {
        return Err(Fail::ELSEWHERE);
    }
    Ok(())
}
