mod common;
use axum::{
    Router,
    body::Body,
    http::{Request, StatusCode},
    routing::get,
};
use common::*;
use serde_json::{Value, json};
use std::{
    sync::{
        Arc,
        atomic::{AtomicU32, Ordering},
    },
    time::Duration,
};
use tiptop_admin::Places;
use tower::ServiceExt;

const LIST: &str = "<pubDate>Wed, 30 Dec 2026 22:06:39 +0200</pubDate><sparkle:version>7</sparkle:version><sparkle:shortVersionString>1.2.3</sparkle:shortVersionString>";

const SHA: &str = "abcdefabcdefabcdefabcdefabcdefabcdefabcd";

fn run(id: u32, name: &str, from: &str) -> Value {
    json!({ "id": id, "name": name, "event": "push", "display_title": "Merge pull request #1", "status": "completed", "conclusion": "success",
        "run_started_at": "2026-12-31T12:00:00Z", "updated_at": "2026-12-31T12:09:00Z", "head_commit": { "message": "Merge pull request #1\n\nA <b>title</b>", "author": { "email": "secret" } },
        "head_sha": SHA, "head_repository": { "full_name": from }, "actor": { "login": "secret" } })
}

/// A pretend GitHub, website and server. Testers' list is missing. Gives back how often it was asked for the runs, and for what a release sent.
async fn world() -> (Places, Arc<AtomicU32>, Arc<AtomicU32>) {
    let count = Arc::new(AtomicU32::new(0));
    let counts = count.clone();
    let released = Arc::new(AtomicU32::new(0));
    let asked = released.clone();
    let ours = "BiskremMuhammad/tiptop-remote";
    let runs = json!({ "workflow_runs": [run(1, "CI", ours), run(2, "CI", "stranger/tiptop-remote"), run(3, "Look from outside", ours), run(4, "Release", ours)] }).to_string();
    let signer = json!([{ "user": { "login": "tiptop-signer-biskremer[bot]" }, "title": "The signer is awake", "body": json!({ "time": "2026-12-31T12:00:00Z", "stops": ["secret#1"], "lifted": [] }).to_string() }]).to_string();
    let releases = json!({ "workflow_runs": [run(5, "Release", "stranger/tiptop-remote"), run(4, "Release", ours)] }).to_string();
    let jobs = json!({ "jobs": [{ "name": "proof", "conclusion": "success" }, { "name": "testflight", "conclusion": "success", "runner_name": "secret" },
        { "name": "google-play", "conclusion": "failure" }] });
    let last = "<https://api.example.com/commits?per_page=1&page=1723>; rel=\"last\"";
    let app = Router::new()
        .route(
            "/releases",
            get(async move || {
                asked.fetch_add(1, Ordering::Relaxed);
                releases
            }),
        )
        .route("/run/4/jobs", get(async move || jobs.to_string()))
        .route("/commits", get(([("link", last)], "[]")))
        .route(
            &format!("/{SHA}/WHATS_NEW.md"),
            get("# New\n\n## 1.2.3 (2)\n\n### Fixed\n- A thing\n"),
        )
        .route("/list", get(LIST))
        .route(
            "/new",
            get("# New\n\n## 1.2.3\n\n### Fixed\n- A thing\n- Another\n"),
        )
        .route(
            "/runs",
            get(async move || {
                counts.fetch_add(1, Ordering::Relaxed);
                runs
            }),
        )
        .route("/signer", get(async move || signer))
        .route("/server", get(r#"{"build":"abc1"}"#))
        .route("/website", get(StatusCode::BAD_GATEWAY));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let there = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(async { axum::serve(listener, app).await });
    let at = |path: &str| format!("{there}/{path}");
    let places = Places {
        windows: None,
        everybody: at("list"),
        testers: at("nothing"),
        new: at("new"),
        runs: at("runs"),
        releases: at("releases"),
        run: at("run"),
        commit: at("commits?per_page=1&sha="),
        text: there.clone(),
        signer: at("signer"),
        ships: at("releases"),
        macs: at("macs"),
        downloads: at("downloads"),
        server: at("server"),
        website: at("website"),
        list: at("nothing"),
    };
    (places, count, released)
}

async fn looked(sam: &mut Browser) -> Value {
    for _ in 0..200 {
        let (status, board) = sam.get("/api/board").await;
        assert_eq!(status, 200);
        if !board["at"].is_null() {
            return board;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("it never looked");
}

#[tokio::test]
async fn who_is_signed_in_sees_only_what_is_on_the_list() {
    let (places, count, released) = world().await;
    let site = Site::with(|config| config.places = places).await;
    let mut sam = site.browser();
    assert_eq!(sam.get("/api/board").await.0, 401);
    assert_eq!(sam.first_step("google", "1", FIRST).await, "/");
    assert_eq!(sam.get("/api/board").await.0, 401);
    // Nobody who isn't in makes it look.
    assert_eq!(count.load(Ordering::Relaxed), 0);

    let mut sam = site.browser();
    sam.join("1", FIRST).await;
    let mut board = looked(&mut sam).await;
    assert!(board["server"]["ms"].is_u64());
    board["server"]["ms"] = json!(0);
    board["at"] = json!(0);
    assert_eq!(
        board,
        json!({ "at": 0, "missing": ["testers"], "everybody": { "name": "1.2.3", "build": 7, "made": "Wed, 30 Dec 2026 22:06:39 +0200" }, "testers": null,
            "stores": { "iphone": { "version": "1.2.3 (2)", "build": 1723 }, "android": null, "runs": [{ "id": 4, "missing": ["Android"] }] },
            "new": [{ "version": "1.2.3", "groups": [{ "name": "Fixed", "points": ["A thing", "Another"] }] }],
            "runs": [{ "id": 1, "kind": "CI", "title": "A <b>title</b>", "merged": true, "status": "completed", "result": "success",
                "start": "2026-12-31T12:00:00Z", "end": "2026-12-31T12:09:00Z" },
                { "id": 4, "kind": "Release", "title": "A <b>title</b>", "merged": true, "status": "completed", "result": "success",
                "start": "2026-12-31T12:00:00Z", "end": "2026-12-31T12:09:00Z" }],
            "signer": { "time": "2026-12-31T12:00:00Z", "stopped": true, "asked": null }, "server": { "works": true, "build": "abc1", "ms": 0 }, "website": false })
    );
    // Asking again soon doesn't ask GitHub again.
    for _ in 0..5 {
        sam.get("/api/board").await;
    }
    assert_eq!(count.load(Ordering::Relaxed), 1);
    assert_eq!(released.load(Ordering::Relaxed), 1);
}

#[tokio::test]
async fn watching_does_not_keep_a_session_alive() {
    let (places, ..) = world().await;
    let site = Site::with(|config| config.places = places).await;
    let mut sam = site.browser();
    sam.join("1", FIRST).await;
    site.sql("UPDATE sessions SET used = used - 14 * 60 * 1000");
    let used = "SELECT used FROM sessions";
    let before: i64 = site.ask(used);
    assert_eq!(sam.get("/api/board").await.0, 200);
    assert_eq!(site.ask::<i64>(used), before);
    site.sql("UPDATE sessions SET used = used - 60 * 1000");
    assert_eq!(sam.get("/api/board").await.0, 401);
    assert_eq!(sam.me().await["state"], "out");
}

#[tokio::test]
async fn only_the_pictures_stay_in_the_browser() {
    let site = Site::new().await;
    let keeps = async |path: &str| {
        let request = Request::get(path).header("host", HOST).body(Body::empty());
        let answer = site.router.clone().oneshot(request.unwrap()).await.unwrap();
        let kept = answer.headers()["cache-control"].to_str().unwrap();
        (answer.status().as_u16(), kept.to_owned())
    };
    let never = "no-store, no-transform".to_owned();
    let picture = keeps("/img/mac.webp").await;
    assert_eq!(picture, (200, "private, max-age=3600, no-transform".into()));
    for path in ["/", "/look.js", "/admin.js", "/api/me"] {
        assert_eq!(keeps(path).await, (200, never.clone()));
    }
    assert_eq!(keeps("/img/nothing.webp").await, (404, never));
}
