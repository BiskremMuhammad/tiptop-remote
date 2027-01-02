mod common;
use aws_lc_rs::{
    aead::{AES_256_GCM, Aad, LessSafeKey, Nonce, UnboundKey},
    encoding::{AsDer, Pkcs8V1Der, PublicKeyX509Der},
    rsa::{KeySize, OAEP_SHA256_MGF1SHA256, OaepPrivateDecryptingKey, PrivateDecryptingKey},
};
use axum::{
    Router,
    extract::{Path, State},
    http::{HeaderMap, StatusCode},
    routing::{get, post},
};
use base64::prelude::BASE64_URL_SAFE_NO_PAD as B64;
use base64::{Engine, prelude::BASE64_STANDARD};
use common::{passkey::Key, *};
use p256::{
    ecdsa::{Signature, VerifyingKey, signature::Verifier},
    pkcs8::DecodePublicKey,
};
use serde_json::{Value, json};
use std::sync::{Arc, LazyLock, Mutex};
use tiptop_admin::Release;

async fn add(browser: &mut Browser, key: &Key) -> (u16, Value, Option<Key>) {
    let (status, question) = browser.act(key, json!({ "what": "addReleaseKey" })).await;
    if status != 200 {
        return (status, question, None);
    }
    assert_eq!(
        question["publicKey"]["pubKeyCredParams"],
        json!([{ "type": "public-key", "alg": -7 }])
    );
    let user = &question["publicKey"]["user"];
    for name in ["name", "displayName"] {
        assert_eq!(user[name], "Release to everybody");
    }
    let (new, made) = Key::make(&question);
    let (status, answer) = browser
        .post("/api/releasekey", json!({ "name": "", "passkey": made }))
        .await;
    (status, answer, Some(new))
}

#[tokio::test]
async fn the_release_passkey_is_apart_from_the_one_for_signing_in() {
    let site = Site::new().await;
    let mut sam = site.browser();
    let (key, _) = sam.join("1", FIRST).await;
    assert_eq!(sam.me().await["releaseKey"], Value::Null);
    let (status, _, release) = add(&mut sam, &key).await;
    let release = release.unwrap();
    assert_eq!(status, 200);
    let me = sam.me().await;
    assert_eq!(me["passkeys"].as_array().unwrap().len(), 1);

    // What the page shows is the public half, as others read it.
    let der = BASE64_STANDARD
        .decode(me["releaseKey"]["key"].as_str().unwrap())
        .unwrap();
    let public = VerifyingKey::from_public_key_der(&der).unwrap();
    let signature: Signature = release.sign_bytes(b"x");
    public.verify(b"x", &signature).unwrap();

    // Its name is only a label: the key stays, and what it may do.
    let rename = json!({ "name": "For releasing" });
    assert_eq!(sam.post("/api/passkey/name", rename).await.0, 200);
    let me = sam.me().await;
    assert_eq!(me["releaseKey"]["name"], "For releasing");
    assert_eq!(BASE64_STANDARD.encode(&der), me["releaseKey"]["key"]);
    assert_eq!(me["passkeys"][0]["name"], "Mac");
    assert_eq!(me["log"][0]["what"], "releaseKeyRenamed");

    // It is for somebody else than the one for signing in: else Apple would replace that one.
    assert_ne!(release.user(), key.user());
    // It signs nobody in, whatever name it says, and proves nothing.
    let id = site.ask::<Vec<u8>>("SELECT id FROM users");
    for one in [release.clone(), release.clone().of(&id)] {
        let mut other = site.browser();
        let (_, question) = other.post("/api/signin/ask", json!({})).await;
        assert_eq!(other.post("/api/signin", one.sign(&question)).await.0, 401);
    }
    assert_eq!(
        sam.act(&release, json!({ "what": "newRecovery" })).await.0,
        401
    );
    assert_eq!(
        sam.act(&release, json!({ "what": "removeReleaseKey" }))
            .await
            .0,
        401
    );

    // Nor is it a second step, also when it says the name of the right one.
    let mut other = site.browser();
    other.first_step("google", "1", FIRST).await;
    let mut named = release.clone().of(&id);
    for is_named in [false, true] {
        if is_named {
            named.id = key.id.clone();
        }
        let (status, question) = other.post("/api/second/ask", json!({})).await;
        assert_eq!(status, 200);
        let answer = json!({ "passkey": named.sign(&question) });
        assert_eq!(other.post("/api/second", answer).await.0, 401);
        assert_eq!(other.me().await["state"], "half");
    }

    // One at a time, and a new one only after the old one is gone.
    assert_eq!(add(&mut sam, &key).await.1["error"], "full");
    assert_eq!(
        sam.act(&key, json!({ "what": "removeReleaseKey" })).await.0,
        200
    );
    assert_eq!(
        sam.act(&key, json!({ "what": "removeReleaseKey" })).await.0,
        404
    );
    assert_eq!(add(&mut sam, &key).await.0, 200);
}

#[tokio::test]
async fn only_a_super_admin_gets_one_and_only_with_a_fresh_passkey() {
    let site = Site::new().await;
    let (mut sam, mut eve) = (site.browser(), site.browser());
    let (key, _) = sam.join("1", FIRST).await;
    let (theirs, _) = eve.join("2", SECOND).await;
    for role in ["admin", "support", "viewer"] {
        site.sql(&format!(
            "UPDATE users SET role = '{role}' WHERE email = '{SECOND}'"
        ));
        for what in ["addReleaseKey", "removeReleaseKey"] {
            assert_eq!(eve.post("/api/ask", json!({ "what": what })).await.0, 403);
        }
    }
    // Asked while still a super admin, and answered afterwards.
    site.sql("UPDATE users SET role = 'super'");
    let (_, question) = eve.act(&theirs, json!({ "what": "addReleaseKey" })).await;
    let made = json!({ "name": "", "passkey": Key::make(&question).1 });
    site.sql(&format!(
        "UPDATE users SET role = 'viewer' WHERE email = '{SECOND}'"
    ));
    assert_eq!(eve.post("/api/releasekey", made).await.0, 403);

    // Without the question before, or with the answer to another one.
    let (_, question) = sam.act(&key, json!({ "what": "addPasskey" })).await;
    let made = json!({ "name": "", "passkey": Key::make(&question).1 });
    assert_eq!(sam.post("/api/releasekey", made.clone()).await.0, 401);
    assert_eq!(sam.post("/api/releasekey", made).await.0, 401);
    let (_, question) = sam.act(&key, json!({ "what": "addReleaseKey" })).await;
    let made = json!({ "name": "", "passkey": Key::make(&question).1 });
    assert_eq!(
        sam.post("/api/passkey", made).await.0,
        401,
        "it doesn't become one for signing in"
    );
    assert_eq!(
        site.browser().post("/api/releasekey", json!({})).await.0,
        422
    );
    assert_eq!(site.ask::<i64>("SELECT count(*) FROM release_keys"), 0);
}

static LOCK: LazyLock<PrivateDecryptingKey> =
    LazyLock::new(|| PrivateDecryptingKey::generate(KeySize::Rsa3072).unwrap());

fn lock() -> String {
    let public: PublicKeyX509Der = LOCK.public_key().as_der().unwrap();
    BASE64_STANDARD.encode(public.as_ref())
}

fn app_key() -> String {
    let key = PrivateDecryptingKey::generate(KeySize::Rsa2048).unwrap();
    let key: Pkcs8V1Der = key.as_der().unwrap();
    // As GitHub gives it out, without the PKCS#8 wrapper.
    BASE64_STANDARD.encode(&key.as_ref()[26..])
}

/// As the job opens it.
fn open(locked: &str) -> Value {
    let parts: Vec<&str> = locked.split('.').collect();
    let [_, key, once, body, tag] = [0, 1, 2, 3, 4].map(|i| B64.decode(parts[i]).unwrap());
    assert_eq!(
        serde_json::from_slice::<Value>(&B64.decode(parts[0]).unwrap()).unwrap(),
        json!({ "alg": "RSA-OAEP-256", "enc": "A256GCM" })
    );
    let private = OaepPrivateDecryptingKey::new(LOCK.clone()).unwrap();
    let mut space = vec![0; private.min_output_size()];
    let key = private
        .decrypt(&OAEP_SHA256_MGF1SHA256, &key, &mut space, None)
        .unwrap();
    let mut body = [body, tag].concat();
    let text = LessSafeKey::new(UnboundKey::new(&AES_256_GCM, key).unwrap())
        .open_in_place(
            Nonce::try_assume_unique_for_key(&once).unwrap(),
            Aad::from(parts[0].as_bytes()),
            &mut body,
        )
        .unwrap();
    serde_json::from_slice(text).unwrap()
}

/// A pretend GitHub.
struct Hub {
    held: Option<Value>,
    released: Option<Value>,
    runs: Value,
    /// 0: there is no list.
    out: u32,
    /// The list for Windows. None: there is no list.
    windows: Option<String>,
    windows_released: Option<Value>,
    started: Vec<Value>,
    logins: u32,
    /// The login that counts. Another one gets a 401.
    good: String,
    refuses: bool,
    /// It takes the word, and then says something that isn't an answer.
    stutters: bool,
}
type Shared = Arc<Mutex<Hub>>;

/// As the job puts it online.
fn windows_list(build: u32) -> String {
    format!(
        "c2ln\ntiptop windows update v1\nversion 1.27.0101\nbuild {build}\nsize 5\nsha256 {}\ndate 2027-01-05T10:00:00Z\n",
        "a".repeat(64)
    )
}

fn held(build: u32) -> Value {
    json!({ "for": "mac", "id": format!("{build:032x}"), "version": "1.2.3", "build": build, "zip": "b".repeat(64), "list": "c".repeat(64), "time": 1000, "locked": "x", "changed": 2, "changes": ["changed: .github/x", "new: signer/<b>y"] })
}

fn is_in(hub: &Hub, headers: &HeaderMap) -> bool {
    headers["authorization"] == format!("Bearer {}", hub.good)
}

async fn hub() -> (String, Shared) {
    let hub = Arc::new(Mutex::new(Hub {
        held: Some(held(8)),
        released: None,
        runs: json!({ "workflow_runs": [] }),
        out: 7,
        windows: Some(windows_list(2)),
        windows_released: None,
        started: vec![],
        logins: 0,
        good: String::new(),
        refuses: false,
        stutters: false,
    }));
    let repo = "/repos/BiskremMuhammad/tiptop-updates";
    let app = Router::new()
        .route(
            &format!("{repo}/installation"),
            get(async |headers: HeaderMap| {
                // Three parts: a signed token, and no login from before.
                let word = headers["authorization"].to_str().unwrap();
                assert_eq!(word.split('.').count(), 3);
                json!({ "id": 5 }).to_string()
            }),
        )
        .route(
            "/app/installations/{id}/access_tokens",
            post(async |State(hub): State<Shared>, Path(id): Path<u32>, body: String| {
                assert_eq!(id, 5);
                let wish: Value = serde_json::from_str(&body).unwrap();
                assert_eq!(wish, json!({ "repositories": ["tiptop-updates"], "permissions": { "actions": "write" } }));
                let mut hub = hub.lock().unwrap();
                hub.logins += 1;
                hub.good = format!("login-{}", hub.logins);
                (StatusCode::CREATED, json!({ "token": hub.good }).to_string())
            }),
        )
        .route(
            &format!("{repo}/contents/held.json"),
            get(async |State(hub): State<Shared>, headers: HeaderMap| {
                let hub = hub.lock().unwrap();
                if !is_in(&hub, &headers) {
                    return (StatusCode::UNAUTHORIZED, String::new());
                }
                match &hub.held {
                    Some(held) => (StatusCode::OK, held.to_string()),
                    None => (StatusCode::NOT_FOUND, String::new()),
                }
            }),
        )
        .route(
            &format!("{repo}/contents/released.json"),
            get(async |State(hub): State<Shared>| {
                let hub = hub.lock().unwrap();
                match &hub.released {
                    Some(released) => (StatusCode::OK, released.to_string()),
                    None => (StatusCode::NOT_FOUND, String::new()),
                }
            }),
        )
        .route(
            &format!("{repo}/contents/held-windows.json"),
            get(async || {
                let mut held = held(3);
                held["for"] = json!("windows");
                held.to_string()
            }),
        )
        .route(
            "/windows",
            get(async |State(hub): State<Shared>| {
                hub.lock().unwrap().windows.clone().ok_or(StatusCode::NOT_FOUND)
            }),
        )
        .route(
            &format!("{repo}/contents/released-windows.json"),
            get(async |State(hub): State<Shared>| {
                let released = hub.lock().unwrap().windows_released.clone();
                released.map(|one| one.to_string()).ok_or(StatusCode::NOT_FOUND)
            }),
        )
        .route(
            &format!("{repo}/actions/workflows/release.yml/runs"),
            get(async |State(hub): State<Shared>| hub.lock().unwrap().runs.to_string()),
        )
        .route(
            &format!("{repo}/actions/workflows/release.yml/dispatches"),
            post(async |State(hub): State<Shared>, headers: HeaderMap, body: String| {
                let mut hub = hub.lock().unwrap();
                assert!(is_in(&hub, &headers));
                if hub.refuses {
                    return StatusCode::UNPROCESSABLE_ENTITY;
                }
                // As release.yml declares it. GitHub takes no other name, and one like "yes" is none: YAML reads it as true.
                let said: Value = serde_json::from_str(&body).unwrap();
                let inputs = said["inputs"].as_object().unwrap();
                if said["ref"] != "main" || inputs.keys().ne(["signed"]) {
                    return StatusCode::UNPROCESSABLE_ENTITY;
                }
                hub.started.push(said);
                if hub.stutters {
                    return StatusCode::BAD_GATEWAY;
                }
                StatusCode::NO_CONTENT
            }),
        )
        .route(
            "/list",
            get(async |State(hub): State<Shared>| {
                let out = hub.lock().unwrap().out;
                if out == 0 {
                    return Err(StatusCode::NOT_FOUND);
                }
                Ok(format!("<pubDate>Wed, 30 Dec 2026 22:06:39 +0200</pubDate><sparkle:version>{out}</sparkle:version><sparkle:shortVersionString>1.2.2</sparkle:shortVersionString>"))
            }),
        )
        .with_state(hub.clone());
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(async { axum::serve(listener, app).await });
    (address, hub)
}

/// A site that can release, its GitHub, and a super admin with both passkeys.
async fn ready() -> (Site, Shared, Browser, Key, Key) {
    ready_with(false).await
}

async fn ready_with(windows: bool) -> (Site, Shared, Browser, Key, Key) {
    let (address, hub) = hub().await;
    let site = Site::with(|config| {
        config.places.everybody = format!("{address}/list");
        config.places.windows = windows.then(|| format!("{address}/windows"));
        let mut release = Release::read("12", &app_key(), &lock()).unwrap();
        release.github = address;
        config.release = Some(release);
    })
    .await;
    let mut sam = site.browser();
    let (key, _) = sam.join("1", FIRST).await;
    let (_, _, release) = add(&mut sam, &key).await;
    (site, hub, sam, key, release.unwrap())
}

#[tokio::test]
async fn one_press_hands_the_locked_yes_to_the_job() {
    let (site, hub, mut sam, _, release) = ready().await;
    let (_, all) = sam.get("/api/release").await;
    assert_eq!(all["windows"], json!({ "state": "off" }));
    let now = &all["mac"];
    assert_eq!(now["state"], "ready");
    assert_eq!(
        (&now["changed"], &now["changes"]),
        (
            &json!(2),
            &json!(["changed: .github/x", "new: signer/<b>y"])
        )
    );
    assert_eq!(now["version"]["build"], 8);
    assert_eq!(
        now["everybody"],
        json!({ "name": "1.2.2", "build": 7, "made": "Wed, 30 Dec 2026 22:06:39 +0200" })
    );

    let wish = json!({ "for": "mac", "id": now["version"]["id"] });
    let (status, question) = sam.post("/api/release/ask", wish).await;
    assert_eq!(status, 200, "{question}");
    let answer = release.sign(&question);
    assert_eq!(sam.post("/api/release", answer.clone()).await.0, 200);
    // It counts once.
    assert_eq!(sam.post("/api/release", answer).await.0, 401);

    let started = hub.lock().unwrap().started.clone();
    assert_eq!(started.len(), 1);
    assert_eq!(started[0]["ref"], "main");
    let locked = started[0]["inputs"]["signed"].as_str().unwrap();
    assert!(locked.len() < 8192);
    assert_eq!(started[0]["inputs"].as_object().unwrap().len(), 1);
    // What the job finds: the lines, and our name only in there.
    let yes = open(locked);
    let part = |name: &str| BASE64_STANDARD.decode(yes[name].as_str().unwrap()).unwrap();
    let client: Value = serde_json::from_slice(&part("client")).unwrap();
    assert_eq!(client["origin"], ORIGIN);
    let text = B64.decode(client["challenge"].as_str().unwrap()).unwrap();
    let text = String::from_utf8(text).unwrap();
    let lines: Vec<&str> = text.split('\n').collect();
    let (id, b, c) = (format!("{:032x}", 8), "b".repeat(64), "c".repeat(64));
    assert_eq!(
        lines[..7],
        ["Release to everybody", "mac", &id, "1.2.3", "8", &b, &c]
    );
    assert_eq!(lines.len(), 8);
    assert_eq!(yes["for"], "mac");

    assert_eq!(sam.get("/api/release").await.1["mac"]["state"], "going");
    let (_, again) = sam
        .post("/api/release/ask", json!({ "for": "mac", "id": id }))
        .await;
    assert_eq!(again["error"], "another", "it goes out already");
    assert_eq!(
        site.ask::<String>("SELECT about FROM log WHERE what = 'released'"),
        "1.2.3, with “A browser on a device”"
    );
}

#[tokio::test]
async fn nothing_goes_out_without_the_right_yes() {
    let (site, hub, mut sam, key, release) = ready().await;
    let id = json!({ "for": "mac", "id": format!("{:032x}", 8) });
    // Another version waits than the page showed.
    let (_, other) = sam
        .post("/api/release/ask", json!({ "for": "mac", "id": "x" }))
        .await;
    assert_eq!(other["error"], "another");

    let wrong: [fn(&mut Key); 4] = [
        |key| key.flags = 1,
        |key| key.origin = "https://elsewhere.example.com".into(),
        |key| key.name = "elsewhere.example.com".into(),
        |key| key.flags = 4,
    ];
    for change in wrong {
        let mut one = release.clone();
        change(&mut one);
        let (_, question) = sam.post("/api/release/ask", id.clone()).await;
        assert_eq!(sam.post("/api/release", one.sign(&question)).await.0, 401);
    }
    // The passkey for signing in, also under the other one's name.
    let (_, question) = sam.post("/api/release/ask", id.clone()).await;
    assert_eq!(sam.post("/api/release", key.sign(&question)).await.0, 401);
    let (_, question) = sam.post("/api/release/ask", id.clone()).await;
    let mut forged = key.clone();
    forged.id = release.id.clone();
    assert_eq!(
        sam.post("/api/release", forged.sign(&question)).await.0,
        401
    );
    // The answer to an older question.
    let (_, old) = sam.post("/api/release/ask", id.clone()).await;
    let mut changed = old.clone();
    changed["publicKey"]["challenge"] = json!(B64.encode("Release to everybody"));
    assert_eq!(
        sam.post("/api/release", release.sign(&changed)).await.0,
        401
    );
    assert_eq!(sam.post("/api/release", release.sign(&old)).await.0, 401);

    // No super admin any more, in between and before.
    let (_, question) = sam.post("/api/release/ask", id.clone()).await;
    site.sql("UPDATE users SET role = 'admin'");
    assert_eq!(
        sam.post("/api/release", release.sign(&question)).await.0,
        403
    );
    assert_eq!(sam.post("/api/release/ask", id.clone()).await.0, 403);
    site.sql("UPDATE users SET role = 'super'");
    // The passkey was removed in between.
    let (_, question) = sam.post("/api/release/ask", id.clone()).await;
    site.sql("DELETE FROM release_keys");
    assert_eq!(
        sam.post("/api/release", release.sign(&question)).await.0,
        401
    );
    let (_, none) = sam.post("/api/release/ask", id.clone()).await;
    assert_eq!(none["error"], "noReleaseKey");
    assert_eq!(site.browser().post("/api/release/ask", id).await.0, 401);
    assert_eq!(site.browser().get("/api/release").await.0, 401);
    assert!(hub.lock().unwrap().started.is_empty());
    assert_eq!(
        site.ask::<i64>("SELECT count(*) FROM log WHERE what = 'released'"),
        0
    );
}

#[tokio::test]
async fn what_github_says_is_not_trusted_and_a_failure_is_no_release() {
    let (site, hub, mut sam, _, release) = ready().await;
    let id = json!({ "for": "mac", "id": format!("{:032x}", 8) });
    sam.get("/api/release").await;
    // A login that GitHub took back is made anew.
    hub.lock().unwrap().good = "taken back".into();
    let (status, question) = sam.post("/api/release/ask", id.clone()).await;
    assert_eq!(status, 200);
    assert_eq!(hub.lock().unwrap().logins, 2);
    hub.lock().unwrap().refuses = true;
    let (status, answer) = sam.post("/api/release", release.sign(&question)).await;
    assert_eq!((status, &answer["error"]), (503, &json!("github")));
    assert_eq!(
        site.ask::<i64>("SELECT count(*) FROM log WHERE what = 'released'"),
        0
    );

    // A line more in the version would be a line more that is signed.
    for (name, value) in [
        ("version", json!("1.2.3\n9")),
        ("id", json!("../x")),
        ("zip", json!("B")),
        ("build", json!("8")),
        ("for", json!("windows")),
        ("for", json!("else")),
    ] {
        let mut bad = held(8);
        bad[name] = value;
        hub.lock().unwrap().held = Some(bad);
        assert_eq!(
            sam.post("/api/release/ask", id.clone()).await.0,
            503,
            "{name}"
        );
    }
    hub.lock().unwrap().held = None;
    let (_, none) = sam.post("/api/release/ask", id).await;
    assert_eq!(none["error"], "another");
}

#[tokio::test]
async fn without_the_settings_there_is_no_button() {
    let site = Site::new().await;
    let mut sam = site.browser();
    sam.join("1", FIRST).await;
    let off = json!({ "state": "off" });
    assert_eq!(
        sam.get("/api/release").await.1,
        json!({ "mac": off, "windows": off })
    );
    assert_eq!(sam.me().await["isReleaseSetUp"], false);
    let small = PrivateDecryptingKey::generate(KeySize::Rsa2048).unwrap();
    let small: PublicKeyX509Der = small.public_key().as_der().unwrap();
    let small = BASE64_STANDARD.encode(small.as_ref());
    assert!(Release::read("12", &app_key(), &small).is_err());
    assert!(Release::read("12", "AAAA", &lock()).is_err());
    assert!(Release::read("12", &app_key(), "AAAA").is_err());
    assert!(Release::read("1 2", &app_key(), &lock()).is_err());
}

#[tokio::test]
async fn hold_needs_no_finger_but_the_role_and_the_right_version() {
    let (site, hub, mut sam, _, _) = ready().await;
    let id = format!("{:032x}", 8);
    let wish = json!({ "for": "mac", "id": id });
    assert_eq!(
        site.browser()
            .post("/api/release/hold", wish.clone())
            .await
            .0,
        401
    );
    site.sql("UPDATE users SET role = 'admin'");
    assert_eq!(sam.post("/api/release/hold", wish.clone()).await.0, 403);
    site.sql("UPDATE users SET role = 'super'");
    let (_, other) = sam
        .post("/api/release/hold", json!({ "for": "mac", "id": "x" }))
        .await;
    assert_eq!(other["error"], "another");
    assert!(hub.lock().unwrap().started.is_empty());

    assert_eq!(sam.post("/api/release/hold", wish.clone()).await.0, 200);
    let started = hub.lock().unwrap().started.clone();
    assert_eq!(started.len(), 1);
    let word = open(started[0]["inputs"]["signed"].as_str().unwrap());
    assert_eq!(word, json!({ "for": "mac", "hold": id }));
    assert_eq!(sam.get("/api/release").await.1["mac"]["state"], "holding");
    // Neither again nor out while the job is at it.
    for path in ["/api/release/hold", "/api/release/ask"] {
        assert_eq!(sam.post(path, wish.clone()).await.1["error"], "another");
    }
    assert_eq!(
        site.ask::<String>("SELECT about FROM log WHERE what = 'releaseHeld'"),
        "1.2.3"
    );
}

#[tokio::test]
async fn taking_back_ends_after_a_day() {
    let (_site, hub, mut sam, _, _) = ready().await;
    let id = format!("{:032x}", 8);
    let now = jsonwebtoken::get_current_timestamp();
    let out = |at: u64| json!({ "out": { "id": id, "version": "1.2.3", "build": 8, "at": at, "isBack": false, "more": 1 }, "held": null });
    for (at, status) in [(now - 90_000, 409), (now - 80_000, 200)] {
        {
            let mut hub = hub.lock().unwrap();
            (hub.held, hub.out, hub.released) = (None, 8, Some(out(at)));
        }
        let answer = sam
            .post("/api/release/hold", json!({ "for": "mac", "id": id }))
            .await;
        assert_eq!(answer.0, status, "{}", answer.1);
    }
}

#[tokio::test]
async fn when_github_stutters_nobody_says_that_nothing_went_out() {
    let (_site, hub, mut sam, _, release) = ready().await;
    hub.lock().unwrap().stutters = true;
    let wish = json!({ "for": "mac", "id": format!("{:032x}", 8) });
    let (_, question) = sam.post("/api/release/ask", wish).await;
    assert_eq!(
        sam.post("/api/release", release.sign(&question)).await.0,
        200
    );
    assert_eq!(hub.lock().unwrap().started.len(), 1);
    assert_eq!(sam.get("/api/release").await.1["mac"]["state"], "going");
}

#[tokio::test]
async fn windows_has_its_own_files_and_its_own_line() {
    let (site, hub, mut sam, _, release) = ready_with(true).await;
    let (_, all) = sam.get("/api/release").await;
    assert_eq!(all["windows"]["version"]["build"], 3);
    assert_eq!(all["mac"]["version"]["build"], 8);
    // The id of one is nothing for the other.
    let id = format!("{:032x}", 3);
    let wrong = json!({ "for": "mac", "id": id });
    assert_eq!(
        sam.post("/api/release/ask", wrong).await.1["error"],
        "another"
    );
    let wish = json!({ "for": "windows", "id": id });
    let (_, question) = sam.post("/api/release/ask", wish).await;
    assert_eq!(
        sam.post("/api/release", release.sign(&question)).await.0,
        200
    );
    let yes = open(
        hub.lock().unwrap().started[0]["inputs"]["signed"]
            .as_str()
            .unwrap(),
    );
    assert_eq!(yes["for"], "windows");
    let client = BASE64_STANDARD
        .decode(yes["client"].as_str().unwrap())
        .unwrap();
    let client: Value = serde_json::from_slice(&client).unwrap();
    let text = B64.decode(client["challenge"].as_str().unwrap()).unwrap();
    assert!(text.starts_with(format!("Release to everybody\nwindows\n{id}\n").as_bytes()));
    let (_, all) = sam.get("/api/release").await;
    assert_eq!(
        (&all["windows"]["state"], &all["mac"]["state"]),
        (&json!("going"), &json!("ready"))
    );
    assert_eq!(
        site.ask::<String>("SELECT about FROM log WHERE what = 'released'"),
        "1.2.3 for Windows, with “A browser on a device”"
    );

    // Without its list nobody can release for it.
    let (_site, _, mut sam, _, _) = ready().await;
    let wish = json!({ "for": "windows", "id": id });
    for path in ["/api/release/ask", "/api/release/hold"] {
        assert_eq!(sam.post(path, wish.clone()).await.0, 404);
    }
}

#[tokio::test]
async fn the_first_windows_version_needs_no_list_from_before() {
    let (_site, hub, mut sam, _, _) = ready_with(true).await;
    hub.lock().unwrap().windows = None;
    let wish = json!({ "for": "windows", "id": format!("{:032x}", 3) });
    let now = async |sam: &mut Browser| {
        // Asking looks anew.
        let (status, _) = sam.post("/api/release/ask", wish.clone()).await;
        (status, sam.get("/api/release").await.1)
    };
    let (status, all) = now(&mut sam).await;
    let first = &all["windows"];
    assert_eq!((status, &first["state"]), (200, &json!("ready")));
    assert_eq!(first["everybody"], Value::Null);
    assert_eq!(first["wasOut"], false);

    let at = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs();
    let mut out = json!({ "id": format!("{:032x}", 3), "version": "1.2.3", "build": 3, "at": at, "isBack": false });
    {
        let mut hub = hub.lock().unwrap();
        hub.windows = Some(windows_list(3));
        hub.windows_released = Some(json!({ "out": out }));
    }
    let (_, all) = now(&mut sam).await;
    let one = &all["windows"];
    assert_eq!(
        (&one["state"], &one["canHold"]),
        (&json!("out"), &json!(true))
    );
    assert_eq!(
        one["everybody"],
        json!({ "name": "1.27.0101", "build": 3, "made": "2027-01-05T10:00:00Z" })
    );

    // Taken back, there is none again.
    out["isBack"] = json!(true);
    {
        let mut hub = hub.lock().unwrap();
        hub.windows = None;
        hub.windows_released = Some(json!({ "out": out }));
    }
    let (_, all) = now(&mut sam).await;
    assert_eq!(all["windows"]["state"], "back");
    assert_eq!(all["windows"]["wasOut"], true);

    // What isn't our list says nothing, and never that there is none. The Mac always has a list.
    hub.lock().unwrap().windows = Some("<html>".into());
    let (status, all) = now(&mut sam).await;
    assert_ne!(status, 200);
    assert_eq!(all["windows"], json!({ "state": "unknown" }));
    hub.lock().unwrap().out = 0;
    let wish = json!({ "for": "mac", "id": format!("{:032x}", 8) });
    assert_ne!(sam.post("/api/release/ask", wish).await.0, 200);
    let (_, all) = sam.get("/api/release").await;
    assert_eq!(all["mac"], json!({ "state": "unknown" }));
}
