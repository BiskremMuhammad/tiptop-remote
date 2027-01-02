mod common;
use axum::{
    Router,
    http::StatusCode,
    routing::{any, get},
};
use common::*;
use serde_json::{Value, json};
use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicU32, Ordering::Relaxed},
    },
    time::Duration,
};
use tiptop_admin::{Config, Places, router};

const SHA: &str = "abcdefabcdefabcdefabcdefabcdefabcdefabcd";
const OURS: &str = "BiskremMuhammad/tiptop-remote";

#[derive(Default)]
struct World {
    server_is_off: AtomicBool,
    all_is_off: AtomicBool,
    jobs: AtomicU32,
}

async fn world() -> (Places, Arc<World>) {
    let world = Arc::new(World::default());
    let run = |id: u32, from: &str, status: &str| {
        json!({ "id": id, "status": status, "head_sha": SHA, "created_at": "2026-12-31T12:00:00Z",
        "updated_at": "2026-12-31T12:40:00Z", "head_repository": { "full_name": from }, "actor": { "login": "secret" } })
    };
    let runs = json!({ "workflow_runs": [run(3, OURS, "in_progress"), run(2, "stranger/tiptop-remote", "completed"), run(4, OURS, "completed"), run(1, OURS, "completed")] }).to_string();
    let jobs = json!({ "jobs": [{ "name": "proof", "conclusion": "success" }, { "name": "proof-others", "conclusion": "success" }, { "name": "testflight", "conclusion": "success", "completed_at": "2026-12-31T12:30:00Z", "runner_name": "secret" },
        { "name": "google-play", "conclusion": "failure", "completed_at": "2026-12-31T12:20:00Z" }] }).to_string();
    let release = |tag: &str, who: &str, zip: u32| {
        json!({ "tag_name": tag, "draft": false, "published_at": "2026-12-31T13:00:00Z", "author": { "login": who }, "body": format!("From commit {SHA}. More"),
        "assets": [{ "name": "Tiptop.zip", "download_count": zip }] })
    };
    let macs = json!([release("mac/v1.2.3+7", "tiptop-signer-biskremer[bot]", 4)]).to_string();
    let downloads = json!([release("mac/v1.2.2+5", "somebody", 30)]).to_string();
    let (one, two, three) = (world.clone(), world.clone(), world.clone());
    let app = Router::new()
        .route("/runs", get(runs))
        .route(
            "/run/1/jobs",
            get(async move || {
                one.jobs.fetch_add(1, Relaxed);
                jobs
            }),
        )
        .route("/macs", get(macs))
        .route("/downloads", get(downloads))
        .route(
            "/commits",
            get((
                [("link", "<https://x/?per_page=1&page=7>; rel=\"last\"")],
                "[]",
            )),
        )
        .route(
            &format!("/{SHA}/WHATS_NEW.md"),
            get("# New\n\n## 1.2.3\n\n### Fixed\n- A thing\n"),
        )
        .route(
            "/server",
            get(async move || {
                let is_off = two.server_is_off.load(Relaxed) || two.all_is_off.load(Relaxed);
                if is_off {
                    Err(StatusCode::BAD_GATEWAY)
                } else {
                    Ok(r#"{"build":"abc1"}"#)
                }
            }),
        )
        .route(
            "/website",
            any(async move || {
                if three.all_is_off.load(Relaxed) {
                    StatusCode::BAD_GATEWAY
                } else {
                    StatusCode::OK
                }
            }),
        );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let there = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(async { axum::serve(listener, app).await });
    let at = |path: &str| format!("{there}/{path}");
    let nothing = at("nothing");
    let places = Places {
        windows: None,
        everybody: nothing.clone(),
        testers: nothing.clone(),
        new: nothing.clone(),
        runs: nothing.clone(),
        releases: nothing.clone(),
        list: nothing.clone(),
        signer: nothing,
        run: at("run"),
        commit: at("commits?per_page=1&sha="),
        text: there.clone(),
        ships: at("runs"),
        macs: at("macs"),
        downloads: at("downloads"),
        server: at("server"),
        website: at("website"),
    };
    (places, world)
}

fn looking(places: Places) -> impl FnOnce(&mut Config) {
    |config| {
        config.places = places;
        config.looks = true;
        config.try_again = Duration::from_millis(1);
    }
}

async fn until(sam: &mut Browser, is_there: impl Fn(&Value) -> bool) -> Value {
    for _ in 0..200 {
        let (status, says) = sam.get("/api/insights?east=60").await;
        assert_eq!(status, 200);
        if is_there(&says) {
            return says;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("it never looked");
}

#[tokio::test]
async fn it_looks_by_itself_and_only_who_is_signed_in_sees_it() {
    let (places, world) = world().await;
    let site = Site::with(looking(places.clone())).await;
    let mut sam = site.browser();
    assert_eq!(sam.get("/api/insights").await.0, 401);
    assert_eq!(sam.first_step("google", "1", FIRST).await, "/");
    assert_eq!(sam.get("/api/insights").await.0, 401);
    let mut sam = site.browser();
    sam.join("1", FIRST).await;
    let says = until(&mut sam, |says| !says["github"]["at"].is_null()).await;
    // One run of ours can't be read, and the others are there all the same.
    assert_eq!(says["github"]["isSilent"], false);
    assert_eq!(
        says["github"]["ships"],
        json!([{ "commit": SHA, "version": "1.2.3", "build": 7, "start": "2026-12-31T12:00:00Z", "built": true,
        "iphone": { "how": "sent", "at": "2026-12-31T12:30:00Z" }, "android": { "how": "failed", "at": null }, "mac": "2026-12-31T13:00:00Z" }])
    );
    assert_eq!(
        says["github"]["downloads"],
        json!([{ "version": "1.2.3", "build": 7, "made": "2026-12-31T13:00:00Z", "dmg": 0, "zip": 4, "before": null },
            { "version": "1.2.2", "build": 5, "made": "2026-12-31T13:00:00Z", "dmg": 0, "zip": 30, "before": null }])
    );
    assert_eq!(says["server"]["works"], true);
    assert_eq!(says["server"]["now"]["looks"], 1);
    assert!(!says.to_string().contains("secret"));

    // Started again on the same file, a week later. It knows the run, so it doesn't ask for its jobs, and it can compare.
    site.sql(
        "UPDATE downloads SET day = day - 7, loaded = loaded - 1; UPDATE looks SET at = at - 1000",
    );
    let mut config = Config::new(HOST.into(), site.file.clone());
    looking(places)(&mut config);
    let _second = router(config).unwrap();
    for _ in 0..200 {
        if site.ask::<i64>("SELECT count(*) FROM downloads") == 4 {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert_eq!(site.ask::<i64>("SELECT count(*) FROM looks"), 2);
    assert_eq!(site.ask::<i64>("SELECT count(*) FROM ships"), 1);
    assert_eq!(world.jobs.load(Relaxed), 1);
}

#[tokio::test]
async fn silence_is_an_outage_only_when_something_else_answers() {
    let (places, world) = world().await;
    world.server_is_off.store(true, Relaxed);
    let site = Site::with(looking(places.clone())).await;
    let mut sam = site.browser();
    sam.join("1", FIRST).await;
    let says = until(&mut sam, |says| !says["server"]["at"].is_null()).await;
    assert_eq!(says["server"]["works"], false);
    assert_eq!(says["server"]["outages"][0]["to"], Value::Null);

    // Nothing answers at all: that may be our own line, so it isn't kept. GitHub answers here, so we know when it has looked.
    world.all_is_off.store(true, Relaxed);
    let site = Site::with(looking(places)).await;
    let mut sam = site.browser();
    sam.join("1", FIRST).await;
    let says = until(&mut sam, |says| !says["github"]["at"].is_null()).await;
    assert_eq!(says["server"]["at"], Value::Null);
    assert_eq!(site.ask::<i64>("SELECT count(*) FROM looks"), 0);
}

#[tokio::test]
async fn a_silent_github_is_said_and_nothing_is_made_up() {
    let (mut places, _) = world().await;
    places.ships = "http://127.0.0.1:1/".into();
    places.macs = places.ships.clone();
    let site = Site::with(looking(places)).await;
    let mut sam = site.browser();
    sam.join("1", FIRST).await;
    let says = until(&mut sam, |says| says["github"]["isSilent"] == true).await;
    let nothing = json!({ "at": null, "isSilent": true, "ships": [], "downloads": [] });
    assert_eq!(says["github"], nothing);
}

/// Starts once more on the same file, with these totals, and looks once.
async fn with_totals(
    site: &Site,
    sam: &Browser,
    places: &Places,
    folder: &std::path::Path,
) -> Value {
    let before = site.ask::<i64>("SELECT count(*) FROM looks");
    let again = Site::with(|config| {
        looking(places.clone())(config);
        config.database = site.file.clone();
        config.totals = Some(folder.into());
    })
    .await;
    let mut still = again.browser();
    still.cookies = sam.cookies.clone();
    for _ in 0..200 {
        if site.ask::<i64>("SELECT count(*) FROM looks") > before {
            break;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    tokio::time::sleep(Duration::from_millis(100)).await;
    still.get("/api/insights").await.1["use"].clone()
}

#[tokio::test]
async fn the_nights_stay_for_400_days_and_by_kind_only_roughly() {
    let (places, _) = world().await;
    let site = Site::with(looking(places.clone())).await;
    let mut sam = site.browser();
    sam.join("1", FIRST).await;
    let says = until(&mut sam, |says| !says["server"]["at"].is_null()).await;
    assert_eq!(says["use"], Value::Null, "nobody counts yet");

    site.sql("INSERT INTO totals SELECT date('now', value || ' days'), '{}' FROM json_each('[-401, -400, -30]')");
    let day = |ago: i32| site.ask::<String>(&format!("SELECT date('now', '{ago} days')"));
    let now = site.ask::<i64>("SELECT unixepoch()");
    let folder = site.file.with_file_name("totals");
    std::fs::create_dir(&folder).unwrap();
    let write =
        |name: &str, what: &Value| std::fs::write(folder.join(name), what.to_string()).unwrap();
    let kinds = |mac, iphone, android, windows| json!({ "mac": mac, "iphone": iphone, "android": android, "windows": windows });
    let night = json!({ "day": day(0), "at": now - 60, "accounts": 23, "new": 2, "people": 3, "people30": 7, "kinds": kinds(5, 4, 0, 1), "kinds30": kinds(6, 4, 3, 2) });
    let today = json!({ "at": now - 60, "until": now + 3600, "accounts": 24, "new": null, "people": 1, "kinds": kinds(1, 0, 0, 0) });

    let mut more = night.clone();
    more["who"] = json!(["somebody"]);
    write("night.json", &more);
    write(
        "now.json",
        &json!({ "at": now - 60, "until": now + 3600, "accounts": 24, "new": null, "people": 1, "kinds": kinds(1, 0, 0, 0), "who": "somebody" }),
    );
    let says = with_totals(&site, &sam, &places, &folder).await;
    assert_eq!((&says["night"], &says["today"]), (&night, &today));
    let days = |says: &Value| -> Vec<Value> {
        says["nights"]
            .as_array()
            .unwrap()
            .iter()
            .map(|one| one["day"].clone())
            .collect()
    };
    assert_eq!(
        days(&says),
        [json!(day(-400)), json!(day(-30)), json!(day(0))]
    );
    let rough =
        json!({ "accounts": 23, "new": 2, "people": 3, "people30": 7, "kinds": kinds(5, 0, 0, 0) })
            .to_string()
            .replace(":0", ":\"under 5\"");
    let kept: String = site.ask("SELECT body FROM totals ORDER BY day DESC");
    assert_eq!(
        serde_json::from_str::<Value>(&kept).unwrap(),
        serde_json::from_str::<Value>(&rough).unwrap(),
        "no exact small number, nothing by kind about 30 days, nothing of today"
    );

    // Two days old, and a day that is over: then nobody knows, and what is kept stays.
    let mut old = night.clone();
    old["at"] = json!(now - 49 * 3600);
    write("night.json", &old);
    let mut over = today.clone();
    over["until"] = json!(now - 1);
    write("now.json", &over);
    let says = with_totals(&site, &sam, &places, &folder).await;
    assert_eq!(
        (&says["night"], &says["today"]),
        (&Value::Null, &Value::Null)
    );
    assert_eq!(days(&says).len(), 3);

    // A day still to come, no day at all, and no right file.
    for (what, wrong) in [
        ("day", json!(day(3))),
        ("day", json!("2026-02-31")),
        ("people", json!(-1)),
        ("kinds", json!(5)),
        ("accounts", Value::Null),
    ] {
        let mut file = night.clone();
        file[what] = wrong;
        write("night.json", &file);
        assert_eq!(
            days(&with_totals(&site, &sam, &places, &folder).await).len(),
            3,
            "{what}"
        );
        assert_eq!(
            site.ask::<String>("SELECT body FROM totals ORDER BY day DESC"),
            kept
        );
    }
    std::fs::remove_dir_all(&folder).unwrap();
    let says = with_totals(&site, &sam, &places, &folder).await;
    assert_eq!((days(&says).len(), &says["night"]), (3, &Value::Null));
}

#[tokio::test]
async fn the_weeks_are_kept_only_without_exact_numbers_about_a_few() {
    let (places, _) = world().await;
    let site = Site::with(looking(places.clone())).await;
    let mut sam = site.browser();
    sam.join("1", FIRST).await;
    until(&mut sam, |says| !says["server"]["at"].is_null()).await;
    site.sql("INSERT INTO weeks SELECT date('now', value || ' days'), '{}' FROM json_each('[-401, -400]')");
    let folder = site.file.with_file_name("weeks");
    std::fs::create_dir(&folder).unwrap();
    let day = site.ask::<String>("SELECT date('now')");
    let group = |people: u32, two: Value, online: Value| json!({ "weeks": 1, "people": people, "two": two, "online": online, "phone": "some" });
    let (right, month) = (
        group(12, json!(6), json!("all but a few")),
        group(9, json!(0), json!(9)),
    );
    let count = "SELECT count(*) FROM weeks";
    for (week, why) in [
        (group(4, json!(0), json!(4)), "fewer than five people"),
        (group(12, json!(3), json!(6)), "a few who did"),
        (group(12, json!(9), json!(6)), "a few who didn't"),
        (group(12, json!(13), json!(6)), "more than all"),
        (group(12, json!("maya"), json!(6)), "another word"),
    ] {
        let file = json!({ "day": day, "at": 1, "week": week, "month": null }).to_string();
        std::fs::write(folder.join("week.json"), file).unwrap();
        with_totals(&site, &sam, &places, &folder).await;
        assert_eq!(site.ask::<i64>(count), 1, "{why}");
    }
    let mut more = right.clone();
    more["who"] = json!(["somebody"]);
    let file = json!({ "day": day, "at": 1, "week": more, "month": month, "who": "somebody" });
    std::fs::write(folder.join("week.json"), file.to_string()).unwrap();
    let says = with_totals(&site, &sam, &places, &folder).await;
    assert_eq!(
        says["week"],
        json!({ "day": day, "week": right, "month": month })
    );
    let kept = site.ask::<String>("SELECT body FROM weeks ORDER BY day DESC");
    assert_eq!(
        serde_json::from_str::<Value>(&kept).unwrap(),
        json!({ "week": right, "month": month })
    );
}
