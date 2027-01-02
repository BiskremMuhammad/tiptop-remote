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
    assert_eq!(sam.me().await["releaseKeys"], json!([]));
    let (status, _, release) = add(&mut sam, &key).await;
    let release = release.unwrap();
    assert_eq!(status, 200);
    let me = sam.me().await;
    assert_eq!(me["passkeys"].as_array().unwrap().len(), 1);

    // What the page shows is the public half, as others read it.
    let der = BASE64_STANDARD
        .decode(me["releaseKeys"][0]["key"].as_str().unwrap())
        .unwrap();
    let public = VerifyingKey::from_public_key_der(&der).unwrap();
    let signature: Signature = release.sign_bytes(b"x");
    public.verify(b"x", &signature).unwrap();

    // Its name is only a label: the key stays, and what it may do.
    let rename = json!({ "id": release.name_id(), "name": "For releasing" });
    assert_eq!(sam.post("/api/passkey/name", rename).await.0, 200);
    let me = sam.me().await;
    assert_eq!(me["releaseKeys"][0]["name"], "For releasing");
    assert_eq!(BASE64_STANDARD.encode(&der), me["releaseKeys"][0]["key"]);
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
    assert_eq!(sam.act(&release, remove(&release)).await.0, 401);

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

    // Three at most. None of them is another's.
    let (_, _, second) = add(&mut sam, &key).await;
    let (_, _, third) = add(&mut sam, &key).await;
    assert_eq!(add(&mut sam, &key).await.1["error"], "full");
    let (second, third) = (second.unwrap(), third.unwrap());
    assert_eq!(names(&mut sam).await.len(), 3);
    // The program from before finds one where it looks.
    assert_eq!(site.ask::<i64>("SELECT count(*) FROM release_keys"), 1);
    // Without the settings nothing is released from here, so each of them can go, also the last one.
    for (one, status) in [
        (&release, 200),
        (&release, 404),
        (&third, 200),
        (&second, 200),
    ] {
        assert_eq!(sam.act(&key, remove(one)).await.0, status);
    }
    assert_eq!(names(&mut sam).await.len(), 0);
    assert_eq!(add(&mut sam, &key).await.0, 200);
}

fn remove(one: &Key) -> Value {
    json!({ "what": "removeReleaseKey", "id": one.name_id() })
}

async fn names(browser: &mut Browser) -> Vec<Value> {
    browser.me().await["releaseKeys"]
        .as_array()
        .unwrap()
        .clone()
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
        for what in [
            json!({ "what": "addReleaseKey" }),
            json!({ "what": "removeReleaseKey", "id": "AAAA" }),
        ] {
            assert_eq!(eve.post("/api/ask", what).await.0, 403);
        }
        assert_eq!(eve.get("/api/releasekeys").await.0, 403);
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
    /// The line with the passkeys in the job's own file. None: GitHub doesn't say it.
    counted: Option<String>,
    /// How often it was asked for.
    asked: u32,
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
    json!({ "for": "mac", "id": format!("{build:032x}"), "version": "1.2.3", "build": build, "zip": "b".repeat(64), "list": "c".repeat(64), "time": 1000, "locked": "x" })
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
        counted: None,
        asked: 0,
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
            &format!("{repo}/contents/.github/workflows/release.yml"),
            get(async |State(hub): State<Shared>| {
                let mut hub = hub.lock().unwrap();
                hub.asked += 1;
                let line = hub.counted.clone().ok_or(StatusCode::BAD_GATEWAY)?;
                Ok::<_, StatusCode>(format!("env:\n  {line}\n  UPDATE_KEY: \"x\"\n"))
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
    let site = site_at(&address, windows, None).await;
    let mut sam = site.browser();
    let (key, _) = sam.join("1", FIRST).await;
    let (_, _, release) = add(&mut sam, &key).await;
    (site, hub, sam, key, release.unwrap())
}

/// $file: a data file that is there already.
async fn site_at(address: &str, windows: bool, file: Option<&std::path::Path>) -> Site {
    Site::with(|config| {
        if let Some(file) = file {
            config.database = file.into();
        }
        config.places.everybody = format!("{address}/list");
        config.places.windows = windows.then(|| format!("{address}/windows"));
        let mut release = Release::read("12", &app_key(), &lock()).unwrap();
        release.github = address.into();
        config.release = Some(release);
    })
    .await
}

#[tokio::test]
async fn one_press_hands_the_locked_yes_to_the_job() {
    let (site, hub, mut sam, _, release) = ready().await;
    let (_, all) = sam.get("/api/release").await;
    assert_eq!(all["windows"], json!({ "state": "off" }));
    let now = &all["mac"];
    assert_eq!(now["state"], "ready");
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

/// What the job's file says when these count. $name: RELEASE_KEY in the job from before, and RELEASE_KEYS in the one that knows a list.
async fn count(hub: &Shared, sam: &mut Browser, name: &str, which: &[&Key]) {
    let all = names(sam).await;
    let half = |one: &&Key| {
        let found = all.iter().find(|shown| shown["id"] == one.name_id());
        found.unwrap()["key"].as_str().unwrap().to_owned()
    };
    let halves: Vec<_> = which.iter().map(half).collect();
    hub.lock().unwrap().counted = Some(format!("{name}: \"{}\"", halves.join(" ")));
}

/// Another site on the same file, so that nothing is known from before.
async fn again(site: &Site, address: &str, sam: &Browser) -> (Site, Browser) {
    let new = site_at(address, false, Some(&site.file)).await;
    let mut browser = new.browser();
    browser.cookies = sam.cookies.clone();
    (new, browser)
}

fn allowed(question: &Value) -> Vec<String> {
    let all = question["publicKey"]["allowCredentials"].as_array();
    let id = |one: &Value| one["id"].as_str().unwrap().to_owned();
    all.unwrap().iter().map(id).collect()
}

/// A site with the three passkeys, and where its GitHub is.
async fn three() -> (Site, String, Shared, Browser, Key, [Key; 3]) {
    let (address, hub) = hub().await;
    let site = site_at(&address, false, None).await;
    let mut sam = site.browser();
    let (key, _) = sam.join("1", FIRST).await;
    let mut all = vec![];
    for _ in 0..3 {
        all.push(add(&mut sam, &key).await.2.unwrap());
    }
    let all = all.try_into().ok().unwrap();
    (site, address, hub, sam, key, all)
}

#[tokio::test]
async fn each_that_counts_releases_and_no_look_ever_stops_it() {
    let (site, address, hub, sam, _, [a, b, c]) = three().await;
    let wish = json!({ "for": "mac", "id": format!("{:032x}", 8) });
    let [x, y, z] = [&a, &b, &c].map(Key::name_id);
    let all = vec![x.clone(), y.clone(), z.clone()];
    for (name, which, offered) in [
        // The job from before, and a list.
        ("RELEASE_KEY", vec![&a], vec![x.clone()]),
        ("RELEASE_KEYS", vec![&a], vec![x.clone()]),
        ("RELEASE_KEYS", vec![&a, &c], vec![x, z]),
        ("RELEASE_KEYS", vec![&a, &b, &c], all.clone()),
    ] {
        let (_site, mut sam) = again(&site, &address, &sam).await;
        count(&hub, &mut sam, name, &which).await;
        for one in &which {
            hub.lock().unwrap().started.clear();
            let (_new, mut sam) = again(&site, &address, &sam).await;
            let (status, question) = sam.post("/api/release/ask", wish.clone()).await;
            assert_eq!((status, allowed(&question)), (200, offered.clone()));
            assert_eq!(sam.post("/api/release", one.sign(&question)).await.0, 200);
            assert_eq!(hub.lock().unwrap().started.len(), 1);
        }
    }
    // Nobody says which ones count, or something that isn't ours: then it is as it was before there was a list.
    let strange = format!("RELEASE_KEYS: \"{}\"", "A".repeat(124));
    for line in [None, Some("RELEASE_KEYS: x".into()), Some(strange)] {
        hub.lock().unwrap().counted = line;
        let (_new, mut sam) = again(&site, &address, &sam).await;
        let (status, question) = sam.post("/api/release/ask", wish.clone()).await;
        assert_eq!((status, allowed(&question)), (200, all.clone()));
        assert_eq!(sam.post("/api/release", a.sign(&question)).await.0, 200);
    }
    // One that wasn't offered doesn't count, also when it signs the right words.
    let (_new, mut sam) = again(&site, &address, &sam).await;
    count(&hub, &mut sam, "RELEASE_KEYS", &[&a]).await;
    let (_, question) = sam.post("/api/release/ask", wish.clone()).await;
    assert_eq!(sam.post("/api/release", b.sign(&question)).await.0, 401);
    // Nor does one say another's name.
    let mut forged = b.clone();
    forged.id = a.id.clone();
    let (_, question) = sam.post("/api/release/ask", wish).await;
    assert_eq!(
        sam.post("/api/release", forged.sign(&question)).await.0,
        401
    );
}

#[tokio::test]
async fn the_page_says_which_ones_count_and_the_last_of_those_stays() {
    let (site, address, hub, sam, key, [a, b, c]) = three().await;
    let [x, y, z] = [&a, &b, &c].map(Key::name_id);
    let look = async || {
        let (new, mut sam) = again(&site, &address, &sam).await;
        let all = sam.get("/api/releasekeys").await.1;
        (new, sam, all)
    };
    // Nobody can say it. Then none goes either.
    let (_new, mut sam, all) = look().await;
    assert_eq!(all, json!({ "state": "unknown" }));
    assert_eq!(sam.act(&key, remove(&a)).await.1["error"], "github");

    count(&hub, &mut sam, "RELEASE_KEY", &[&a]).await;
    let (_new, mut sam, all) = look().await;
    assert_eq!(all["state"], "one");
    assert_eq!(
        all["keys"],
        json!({ &x: "counts", &y: "notYet", &z: "notYet" })
    );
    assert_eq!(sam.act(&key, remove(&a)).await.1["error"], "last");

    count(&hub, &mut sam, "RELEASE_KEYS", &[&a, &b]).await;
    let (_new, mut sam, all) = look().await;
    assert_eq!(all["released"], json!([]));
    let wish = json!({ "for": "mac", "id": format!("{:032x}", 8) });
    let (_, question) = sam.post("/api/release/ask", wish).await;
    assert_eq!(sam.post("/api/release", b.sign(&question)).await.0, 200);
    assert_eq!(look().await.2["released"], json!([&y]));
    count(&hub, &mut sam, "RELEASE_KEYS", &[&b]).await;
    let (_new, mut sam, all) = look().await;
    assert_eq!(
        all["keys"],
        json!({ &x: "gone", &y: "counts", &z: "notYet" }),
        "one that was taken away isn't a new one"
    );
    assert_eq!(sam.act(&key, remove(&b)).await.1["error"], "last");
    // The first one goes. Where the program from before looks, there is now the one that counts.
    assert_eq!(sam.act(&key, remove(&a)).await.0, 200);
    let first = "SELECT id FROM release_keys";
    assert_eq!(site.ask::<Vec<u8>>(first), b.id);
    assert_eq!(names(&mut sam).await.len(), 2);

    // Taken off this page only: it still counts, and the page says that there is one more.
    count(&hub, &mut sam, "RELEASE_KEYS", &[&b, &c]).await;
    let (_new, mut sam, all) = look().await;
    assert_eq!(all["others"], 0);
    assert_eq!(sam.act(&key, remove(&b)).await.0, 200);
    let (_new, mut sam, all) = look().await;
    assert_eq!(
        (&all["others"], &all["keys"]),
        (&json!(1), &json!({ &z: "counts" }))
    );
    assert_eq!(site.ask::<Vec<u8>>(first), c.id);

    // Watching doesn't keep a session alive, and nobody from outside makes us ask GitHub.
    let (used, asked) = (
        site.ask::<i64>("SELECT used FROM sessions"),
        hub.lock().unwrap().asked,
    );
    sam.get("/api/releasekeys").await;
    assert_eq!(site.ask::<i64>("SELECT used FROM sessions"), used);
    let mut other = again(&site, &address, &sam).await.1;
    other.cookies.clear();
    assert_eq!(other.get("/api/releasekeys").await.0, 401);
    let wrong = json!({ "do": remove(&c), "proof": { "code": "1" } });
    assert_eq!(other.post("/api/do", wrong).await.0, 401);
    assert_eq!(hub.lock().unwrap().asked, asked);
}

#[tokio::test]
async fn what_the_setup_writes_down_for_itself_disturbs_nothing() {
    let (_site, hub, mut sam, _, _) = ready().await;
    let tried = json!({ "id": "a", "at": 1, "by": "b" });
    hub.lock().unwrap().released = Some(json!({ "out": null, "held": null, "tried": tried }));
    assert_eq!(sam.get("/api/release").await.1["mac"]["state"], "ready");
}

#[tokio::test]
async fn an_update_keeps_the_passkey_and_the_way_back_works() {
    let (address, hub) = hub().await;
    let site = site_at(&address, false, None).await;
    let mut sam = site.browser();
    let (key, _) = sam.join("1", FIRST).await;
    let a = add(&mut sam, &key).await.2.unwrap();
    // As the program from before leaves the file, with one passkey in it.
    site.sql("DROP TABLE more_release_keys; DROP TABLE release_keys_seen");
    let version = "SELECT user_version FROM pragma_user_version";
    assert_eq!(site.ask::<i64>(version), 1);
    let (_new, mut sam) = again(&site, &address, &sam).await;
    count(&hub, &mut sam, "RELEASE_KEY", &[&a]).await;
    let wish = json!({ "for": "mac", "id": format!("{:032x}", 8) });
    let (_, question) = sam.post("/api/release/ask", wish).await;
    assert_eq!(allowed(&question), [a.name_id()]);
    assert_eq!(sam.post("/api/release", a.sign(&question)).await.0, 200);
    // A page that was open during the update still finds it.
    let me = sam.me().await;
    assert_eq!(me["releaseKey"], me["releaseKeys"][0]);

    let b = add(&mut sam, &key).await.2.unwrap();
    assert_eq!(
        site.ask::<i64>(version),
        1,
        "the program from before opens it"
    );
    let before = "SELECT id FROM release_keys";
    assert_eq!(site.ask::<Vec<u8>>(before), a.id, "and finds the same one");
    // There it is removed, and the update comes once more.
    site.sql("DELETE FROM release_keys");
    let (_new, mut sam) = again(&site, &address, &sam).await;
    let left = names(&mut sam).await;
    assert!(left.len() == 1 && left[0]["id"] == b.name_id());
    // With its person all of it goes.
    site.sql("PRAGMA foreign_keys = ON; DELETE FROM users");
    for table in ["release_keys", "more_release_keys", "release_keys_seen"] {
        assert_eq!(site.ask::<i64>(&format!("SELECT count(*) FROM {table}")), 0);
    }
}
