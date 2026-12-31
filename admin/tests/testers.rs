mod common;
use axum::{Router, http::StatusCode, routing::get};
use common::{passkey::Key, *};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    sync::{Arc, Mutex},
    time::Duration,
};

const KIM: &str = "kim@example.com";

/// A site whose website has the list that a test puts there. None: no list.
async fn site() -> (Site, Arc<Mutex<Option<String>>>) {
    let list = Arc::new(Mutex::new(None::<String>));
    let shown = list.clone();
    let answer = async move || match shown.lock().unwrap().clone() {
        Some(list) => (StatusCode::OK, list),
        None => (StatusCode::NOT_FOUND, "<html>".into()),
    };
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let there = format!("http://{}/list", listener.local_addr().unwrap());
    let app = Router::new().route("/list", get(answer));
    tokio::spawn(async { axum::serve(listener, app).await });
    let site = Site::with(|config| {
        config.places.list = there;
        config.list_lives = Duration::ZERO;
        config.takes_testers = true;
    })
    .await;
    (site, list)
}
async fn sam(site: &Site) -> (Browser, Key) {
    let mut sam = site.browser();
    let (key, _) = sam.join("1", FIRST).await;
    (sam, key)
}
fn put(what: &str, email: &str, on: &[&str]) -> Value {
    json!({ "what": what, "email": email, "on": on })
}
async fn testers(browser: &mut Browser) -> Value {
    let (status, answer) = browser.get("/api/testers").await;
    assert_eq!(status, 200, "{answer}");
    answer["testers"].clone()
}
async fn wanted(site: &Site) -> Value {
    let (status, list) = site.browser().get("/testers.json").await;
    assert_eq!(status, 200);
    list
}

#[tokio::test]
async fn the_mac_link_comes_only_when_the_website_knows_it() {
    let (site, website) = site().await;
    let (mut sam, key) = sam(&site).await;
    assert_eq!(testers(&mut sam).await, json!([]));
    assert_eq!(wanted(&site).await, json!({ "testers": [] }));
    let add = put("addTester", " Kim@Example.com", &["mac"]);
    assert_eq!(sam.act(&key, add).await.0, 200);
    let waits = json!({ "mac": { "state": "wanted" } });
    for list in [
        None,
        Some("{"),
        Some(r#"{"testers":["x"]}"#),
        Some(r#"{"testers":[]}"#),
    ] {
        *website.lock().unwrap() = list.map(Into::into);
        let all = testers(&mut sam).await;
        assert_eq!((&all[0]["email"], &all[0]["on"]), (&json!(KIM), &waits));
    }
    let list = wanted(&site).await;
    *website.lock().unwrap() = Some(list.to_string());
    let all = testers(&mut sam).await;
    let number = all[0]["on"]["mac"]["number"].as_str().unwrap().to_owned();
    assert!(number.len() == 32 && !list.to_string().contains(&number));
    let hash: String = Sha256::digest(number.as_bytes())
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect();
    assert_eq!(list, json!({ "testers": [hash] }));

    // Removed: our list forgets them at once, and we forget the address when the website has.
    let out = put("setTester", KIM, &[]);
    assert_eq!(sam.act(&key, out).await.0, 200);
    assert_eq!(wanted(&site).await, json!({ "testers": [] }));
    for list in [Some(list.to_string()), None] {
        *website.lock().unwrap() = list;
        let all = testers(&mut sam).await;
        assert_eq!(all[0]["on"], json!({ "mac": { "state": "leaving" } }));
    }
    *website.lock().unwrap() = Some(r#"{"testers":[]}"#.into());
    wanted(&site).await;
    assert_eq!(site.ask::<i64>("SELECT count(*) FROM testers"), 0);
    let log: i64 = site.ask("SELECT count(*) FROM log WHERE about LIKE '%kim%'");
    assert_eq!(log, 0, "the address isn't in the log");
}

#[tokio::test]
async fn at_the_stores_a_person_says_what_is_done() {
    let (site, _) = site().await;
    let (mut sam, key) = sam(&site).await;
    let on = |all: &Value| all[0]["on"].clone();
    sam.act(&key, put("addTester", KIM, &["iphone", "android"]))
        .await;
    let done = |on: &str| json!({ "what": "testerDone", "email": KIM, "on": on });
    assert_eq!(sam.act(&key, done("iphone")).await.0, 200);
    assert_eq!(sam.act(&key, done("iphone")).await.0, 404, "only once");
    assert_eq!(sam.act(&key, done("mac")).await.0, 404);
    let now = json!({ "iphone": { "state": "done" }, "android": { "state": "wanted" } });
    assert_eq!(on(&testers(&mut sam).await), now);
    let to_do = json!({ "people": 1, "at": ["android"] });
    assert_eq!(sam.me().await["testersToDo"], to_do);
    // Android was never done, so nothing is left there. Apple still has them.
    let out = put("setTester", KIM, &[]);
    assert_eq!(sam.act(&key, out.clone()).await.0, 200);
    let left = json!({ "iphone": { "state": "leaving" } });
    assert_eq!(on(&testers(&mut sam).await), left);
    // Back before anybody took them off.
    let back = put("addTester", KIM, &["iphone"]);
    assert_eq!(sam.act(&key, back).await.0, 200);
    let there = json!({ "iphone": { "state": "done" } });
    assert_eq!(on(&testers(&mut sam).await), there);
    sam.act(&key, out).await;
    assert_eq!(sam.act(&key, done("iphone")).await.0, 200);
    assert_eq!(testers(&mut sam).await, json!([]));
    let nothing = json!({ "people": 0, "at": [] });
    assert_eq!(sam.me().await["testersToDo"], nothing);
}

#[tokio::test]
async fn wrong_testers_are_refused() {
    let (site, _) = site().await;
    let (mut sam, key) = sam(&site).await;
    sam.act(&key, put("addTester", "k.im@gmail.com", &["mac"]))
        .await;
    for (what, status, why) in [
        (
            put("addTester", "KIM@gmail.com", &["mac"]),
            409,
            "alreadyTests",
        ),
        (put("addTester", "kim", &["mac"]), 400, "noAddress"),
        (put("addTester", KIM, &[]), 400, "noPlatform"),
        (put("setTester", KIM, &["mac"]), 404, "notHere"),
    ] {
        let (is, says) = sam.act(&key, what).await;
        assert_eq!((is, &says["error"]), (status, &json!(why)));
    }
    let windows = put("addTester", KIM, &["windows"]);
    assert_eq!(sam.post("/api/ask", windows).await.0, 422);
}

#[tokio::test]
async fn only_super_admins_and_admins_with_a_passkey() {
    let (site, _) = site().await;
    let (mut sam, key) = sam(&site).await;
    let mut eve = site.browser();
    let (theirs, _) = eve.join("2", SECOND).await;
    let add = put("addTester", KIM, &["mac"]);
    let (_, asked) = eve.post("/api/ask", add.clone()).await;
    for role in ["support", "viewer"] {
        site.sql(&format!(
            "UPDATE users SET role = '{role}' WHERE email = '{SECOND}'"
        ));
        assert_eq!(eve.get("/api/testers").await.0, 403);
        assert_eq!(eve.me().await["testersToDo"], Value::Null);
        assert_eq!(eve.post("/api/ask", add.clone()).await.0, 403);
        let proof = json!({ "do": add, "proof": { "passkey": theirs.sign(&asked) } });
        assert_eq!(eve.post("/api/do", proof).await.0, 403);
    }
    assert_eq!(site.browser().get("/api/testers").await.0, 401);
    site.sql(&format!(
        "UPDATE users SET role = 'admin' WHERE email = '{SECOND}'"
    ));
    assert_eq!(eve.act(&theirs, add).await.0, 200);
    assert_eq!(testers(&mut eve).await[0]["email"], KIM);
    // Still nothing of the team.
    assert_eq!(eve.get("/api/team").await.0, 403);
    // With only an authenticator they see it, but change nothing.
    site.sql("DELETE FROM passkeys WHERE user = (SELECT id FROM users WHERE role = 'admin')");
    assert_eq!(eve.get("/api/testers").await.0, 200);
    let out = put("setTester", KIM, &[]);
    let (status, why) = eve.post("/api/ask", out.clone()).await;
    assert_eq!((status, &why["error"]), (409, &json!("passkeyFirst")));
    let code = json!({ "do": out, "proof": { "code": "123456" } });
    assert_eq!(eve.post("/api/do", code).await.0, 409);
    let (_, team) = sam.get("/api/team").await;
    assert_eq!(team["log"][0]["what"], "testerAdded");
    let _ = key;
}

#[tokio::test]
async fn until_the_privacy_page_says_so_only_the_first_super_admins() {
    // As it is when nobody changes a setting.
    let site = Site::new().await;
    let (mut sam, key) = sam(&site).await;
    for who in [KIM, "ann@gmail.com"] {
        let (status, why) = sam.act(&key, put("addTester", who, &["iphone"])).await;
        assert_eq!((status, &why["error"]), (409, &json!("notYet")));
    }
    assert_eq!(site.ask::<i64>("SELECT count(*) FROM testers"), 0);
    let first = put("addTester", "s.am@gmail.com", &["iphone"]);
    assert_eq!(sam.act(&key, first).await.0, 200);
    // Whoever is there can always go.
    let out = put("setTester", FIRST, &[]);
    assert_eq!(sam.act(&key, out).await.0, 200);
    assert_eq!(testers(&mut sam).await, json!([]));
}
