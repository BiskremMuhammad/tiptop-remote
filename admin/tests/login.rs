mod common;
use axum::body::Body;
use common::*;
use jsonwebtoken::Algorithm;
use serde_json::json;
use std::time::Duration;

#[tokio::test]
async fn a_first_super_admin_gets_as_far_as_the_second_step() {
    let site = Site::new().await;
    let mut sam = site.browser();
    assert_eq!(
        sam.me().await,
        json!({ "state": "out", "ways": ["google", "apple"] })
    );
    assert_eq!(sam.first_step("google", "1", "S.am@gmail.com").await, "/");
    assert!(!sam.cookies.contains_key("__Host-start"));
    let me = sam.me().await;
    assert_eq!(
        (&me["state"], &me["role"], &me["mustSetUp"]),
        (&json!("half"), &json!("super"), &json!(true))
    );
    // The same number again is the same person, whatever the address is by now.
    let mut again = site.browser();
    assert_eq!(
        again.first_step("google", "1", "other@example.com").await,
        "/"
    );
    assert_eq!(site.ask::<i64>("SELECT count(*) FROM users"), 1);
    assert_eq!(sam.post("/api/out", json!({})).await.0, 200);
    assert_eq!(sam.me().await["state"], "out");
    assert_eq!(again.me().await["state"], "half");
}

#[tokio::test]
async fn an_address_counts_once_and_only_from_google() {
    let site = Site::new().await;
    assert_eq!(site.browser().first_step("apple", "9", FIRST).await, "/?no");
    assert_eq!(
        site.browser()
            .first_step("google", "8", "stranger@gmail.com")
            .await,
        "/?no"
    );
    assert_eq!(site.browser().first_step("google", "1", FIRST).await, "/");
    assert_eq!(
        site.browser().first_step("google", "2", FIRST).await,
        "/?no"
    );
    // Not even after its user is gone.
    site.sql("PRAGMA foreign_keys = ON; DELETE FROM users");
    assert_eq!(
        site.browser().first_step("google", "1", FIRST).await,
        "/?no"
    );
    assert_eq!(site.browser().first_step("google", "3", SECOND).await, "/");
}

#[tokio::test]
async fn an_answer_counts_once_in_its_own_browser_and_for_its_own_provider() {
    let site = Site::new().await;
    let mut sam = site.browser();
    let nonce = sam.leave("google").await;
    let token = signed(
        &claims("our-google", "1", FIRST, &nonce),
        &KEY,
        Algorithm::RS256,
    );
    assert_eq!(
        site.browser().arrive("google", &token).await,
        "/?no",
        "another browser"
    );
    let start = sam.cookies.clone();
    assert_eq!(sam.clone().arrive("google", "rubbish").await, "/?no");
    assert_eq!(
        sam.arrive("google", &token).await,
        "/?no",
        "spent by the wrong one before"
    );

    let nonce = sam.leave("google").await;
    let token = signed(
        &claims("our-google", "1", FIRST, &nonce),
        &KEY,
        Algorithm::RS256,
    );
    let used = sam.cookies.clone();
    assert_eq!(sam.arrive("google", &token).await, "/");
    for cookies in [start, used] {
        sam.cookies = cookies;
        assert_eq!(sam.arrive("google", &token).await, "/?no");
    }

    // Begun at Google, answered as Apple.
    let nonce = sam.leave("google").await;
    let token = signed(
        &claims("our-apple", "1", FIRST, &nonce),
        &KEY,
        Algorithm::RS256,
    );
    assert_eq!(sam.arrive("apple", &token).await, "/?no");
}

#[tokio::test]
async fn wrong_tokens_are_refused() {
    let site = Site::new().await;
    let stranger = rsa();
    let mut sam = site.browser();
    for (name, value) in [
        ("aud", json!("somebody-elses")),
        ("aud", json!(["our-google"])),
        ("iss", json!("https://appleid.apple.com")),
        ("nonce", json!("another")),
        ("exp", json!(1)),
        ("nbf", json!(4_000_000_000_u32)),
        ("sub", json!("")),
        ("email_verified", json!(false)),
        ("email_verified", json!(null)),
        ("email", json!(["sam@gmail.com"])),
        ("email", json!("sam@gmail.com.example.com")),
    ] {
        let nonce = sam.leave("google").await;
        let mut claims = claims("our-google", "1", FIRST, &nonce);
        claims[name] = value.clone();
        assert_eq!(
            sam.arrive("google", &signed(&claims, &KEY, Algorithm::RS256))
                .await,
            "/?no",
            "{name}: {value}"
        );
    }
    let nonce = sam.leave("google").await;
    let claims = claims("our-google", "1", FIRST, &nonce);
    assert_eq!(
        sam.arrive("google", &signed(&claims, &stranger, Algorithm::RS256))
            .await,
        "/?no"
    );
    sam.leave("google").await;
    assert_eq!(
        sam.arrive("google", &signed(&claims, &KEY, Algorithm::RS512))
            .await,
        "/?no"
    );
    assert_eq!(site.ask::<i64>("SELECT count(*) FROM users"), 0);
    assert_eq!(
        sam.first_step("google", "1", FIRST).await,
        "/",
        "or the refusals prove nothing"
    );
}

#[tokio::test]
async fn too_slow_is_too_late() {
    let site = Site::with(|config| config.step_lives = Duration::from_secs(2)).await;
    let mut sam = site.browser();
    assert_eq!(sam.first_step("google", "1", FIRST).await, "/");
    assert_eq!(sam.me().await["state"], "half");
    let nonce = sam.leave("google").await;
    tokio::time::sleep(Duration::from_millis(2100)).await;
    assert_eq!(sam.me().await["state"], "out");
    let token = signed(
        &claims("our-google", "1", FIRST, &nonce),
        &KEY,
        Algorithm::RS256,
    );
    assert_eq!(sam.arrive("google", &token).await, "/?no");
}

#[tokio::test]
async fn cookies_are_as_strict_as_they_can_be() {
    let site = Site::new().await;
    let mut sam = site.browser();
    let nonce = sam.leave("google").await;
    assert!(
        sam.lines[0].starts_with("__Host-start=")
            && sam.lines[0].contains("; Path=/; Secure; HttpOnly; SameSite=None; Max-Age=600")
    );
    let token = signed(
        &claims("our-google", "1", FIRST, &nonce),
        &KEY,
        Algorithm::RS256,
    );
    sam.arrive("google", &token).await;
    let half = sam
        .lines
        .iter()
        .find(|line| line.starts_with("__Host-half="))
        .unwrap();
    assert!(half.contains("; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=600"));
    // What we keep opens nothing.
    let file = std::fs::read(&site.file).unwrap();
    let value = sam.cookies["__Host-half"].as_bytes();
    assert!(!file.windows(value.len()).any(|part| part == value));
}

#[tokio::test]
async fn only_our_own_page_may_ask() {
    let site = Site::new().await;
    let mut sam = site.browser();
    let body = || Body::from(json!({ "provider": "google" }).to_string());
    let from_elsewhere = sam
        .request("POST", "/api/start", false)
        .header("content-type", "application/json")
        .body(body())
        .unwrap();
    assert_eq!(sam.send(from_elsewhere).await.0, 403);
    let plain = sam
        .request("POST", "/api/start", true)
        .header("content-type", "text/plain")
        .body(body())
        .unwrap();
    assert_eq!(sam.send(plain).await.0, 415);
    let other_name = axum::http::Request::get("/")
        .header("host", "other.example.com")
        .body(Body::empty())
        .unwrap();
    assert_eq!(sam.send(other_name).await.0, 404);
    let machine = axum::http::Request::get("/health")
        .body(Body::empty())
        .unwrap();
    assert_eq!(sam.send(machine).await.0, 200);
    let large = sam
        .request("POST", "/in/google", false)
        .header("content-type", "application/x-www-form-urlencoded");
    let (_, page) = sam
        .send(
            large
                .body(format!("id_token={}", "x".repeat(40_000)).into())
                .unwrap(),
        )
        .await;
    assert!(page.contains("/?no"));
}

#[tokio::test]
async fn sign_ins_are_limited_per_address() {
    let site = Site::new().await;
    let mut sam = site.browser();
    for _ in 0..30 {
        assert_eq!(
            sam.post("/api/start", json!({ "provider": "google" }))
                .await
                .0,
            200
        );
    }
    assert_eq!(
        sam.post("/api/start", json!({ "provider": "google" }))
            .await
            .0,
        429
    );
}

#[tokio::test]
async fn a_session_ends_by_itself() {
    let site = Site::new().await;
    let mut sam = site.browser();
    sam.first_step("google", "1", FIRST).await;
    // SHA-256 of "abc".
    let hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
    sam.cookies = [("__Host-session".to_owned(), "abc".to_owned())].into();
    for (made, used, state) in [
        (0, 0, "in"),
        (0, 14, "in"),
        (15, 15, "out"),
        (479, 1, "in"),
        (480, 1, "out"),
    ] {
        site.sql(&format!(
            "DELETE FROM sessions; INSERT INTO sessions SELECT x'{hash}', id, (unixepoch() - {made} * 60) * 1000, (unixepoch() - {used} * 60) * 1000, '' FROM users"
        ));
        assert_eq!(sam.me().await["state"], state, "{made} {used}");
    }
}

#[tokio::test]
async fn the_log_cant_be_changed() {
    let site = Site::new().await;
    site.browser().first_step("google", "1", FIRST).await;
    let db = rusqlite::Connection::open(&site.file).unwrap();
    assert_eq!(site.ask::<String>("SELECT what FROM log"), "firstSignIn");
    assert!(db.execute("UPDATE log SET email = ''", []).is_err());
    assert!(db.execute("DELETE FROM log", []).is_err());
    // What is 90 days old goes with the next entry, and doesn't stop it.
    let just = "INSERT INTO log (at, user, email, what, about) SELECT CAST(unixepoch('subsec') * 1000 AS INTEGER) - 7776000000 - 1, user, email, 'old', '' FROM log";
    db.execute(just, []).unwrap();
    assert_eq!(site.browser().first_step("google", "2", SECOND).await, "/");
    assert_eq!(
        site.ask::<i64>("SELECT count(*) FROM log WHERE what = 'old'"),
        0
    );
}

#[tokio::test]
async fn a_copy_can_be_put_back() {
    let site = Site::new().await;
    site.browser().first_step("google", "1", FIRST).await;
    let copy = site.file.with_file_name("copy.db");
    tiptop_admin::Store::backup(&site.file, &copy).unwrap();
    assert!(
        tiptop_admin::Store::backup(&site.file, &copy).is_err(),
        "never over another file"
    );
    #[cfg(unix)]
    for file in [&site.file, &copy] {
        let mode = std::os::unix::fs::PermissionsExt::mode(
            &std::fs::metadata(file).unwrap().permissions(),
        );
        assert_eq!(mode & 0o777, 0o600);
    }
    let new = Site::with(|config| {
        std::fs::copy(&copy, &config.database).unwrap();
    })
    .await;
    assert_eq!(new.browser().first_step("google", "1", FIRST).await, "/");
}

#[tokio::test]
async fn a_newer_file_is_left_alone() {
    let site = Site::new().await;
    site.sql("PRAGMA user_version = 99");
    assert!(tiptop_admin::Store::open(&site.file).is_err());
}

/// Everything in the file that the first version knew.
fn all(file: &std::path::Path) -> Vec<String> {
    let db = rusqlite::Connection::open(file).unwrap();
    let mut rows = vec![];
    for table in [
        "users",
        "ways",
        "claimed",
        "sessions",
        "passkeys",
        "authenticators",
        "recovery",
        "log",
    ] {
        let mut find = db
            .prepare(&format!("SELECT * FROM {table} ORDER BY 1, 2"))
            .or_else(|_| db.prepare(&format!("SELECT * FROM {table}")))
            .unwrap();
        let width = find.column_count();
        let mut found = find.query([]).unwrap();
        while let Some(row) = found.next().unwrap() {
            let row: Vec<rusqlite::types::Value> =
                (0..width).map(|at| row.get(at).unwrap()).collect();
            rows.push(format!("{table} {row:?}"));
        }
    }
    rows
}

#[tokio::test]
async fn a_file_from_before_the_later_tables_goes_on_and_back() {
    let site = Site::new().await;
    let (mut sam, mut eve) = (site.browser(), site.browser());
    let (key, _) = sam.join("1", FIRST).await;
    eve.join("2", SECOND).await;
    // As the first version made it.
    site.sql("DROP TABLE invitations; DROP TABLE tests; DROP TABLE testers; DROP TABLE looks; DROP TABLE totals; DROP TABLE weeks; DROP TABLE release_keys; DROP TABLE more_release_keys; DROP TABLE release_keys_seen");
    let before = all(&site.file);
    assert!(before.len() > 25, "{}", before.len());
    let new = Site::with(|config| {
        tiptop_admin::Store::backup(&site.file, &config.database).unwrap();
    })
    .await;
    assert_eq!(all(&new.file), before);
    // The program from before looks at this number, and refuses a higher one than its own.
    assert_eq!(new.ask::<i64>("PRAGMA user_version"), 1);
    for table in [
        "invitations",
        "testers",
        "tests",
        "looks",
        "totals",
        "weeks",
        "release_keys",
        "more_release_keys",
        "release_keys_seen",
    ] {
        let count = new.ask::<i64>(&format!("SELECT count(*) FROM {table}"));
        assert_eq!(count, 0, "{table}");
    }
    let mut later = new.browser();
    let (_, question) = later.post("/api/signin/ask", json!({})).await;
    assert_eq!(later.post("/api/signin", key.sign(&question)).await.0, 200);
    assert_eq!(later.me().await["recoveryLeft"], 10);
    // Opened once more, nothing happens.
    let now = all(&new.file);
    tiptop_admin::Store::open(&new.file).unwrap();
    assert_eq!(all(&new.file), now);
}
