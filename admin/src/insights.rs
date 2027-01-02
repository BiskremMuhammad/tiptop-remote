//! What the page "Insights" shows: how often the server answered, how long each version took to the testers, and how often the Mac app was loaded.
//! Only what we saw ourselves or what is public. There are no people in it: a download is a download, also by our own tests and by robots.
use crate::{
    App,
    board::{REPO, SIGNER, has_two_proofs, last_page, news, short},
    fail::{Fail, Result},
    secret::Cookie,
    store::{self, now},
    totals,
};
use axum::{
    Json,
    extract::{Query, State},
    http::HeaderMap,
};
use rusqlite::params;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::BTreeMap,
    sync::{Arc, Mutex, PoisonError},
    time::{Duration, Instant},
};

const LOOK_AGAIN: Duration = Duration::from_secs(5 * 60);
/// One lost packet isn't an outage.
const TRY_AGAIN: Duration = Duration::from_secs(15);
/// GitHub answers 60 questions an hour without a login, and `board` needs up to 31 of them. These are 3, and 2 for each release that has ended since: 13 at most.
const ASK_GITHUB_AGAIN: Duration = Duration::from_secs(60 * 60);
const NEW_AT_ONCE: usize = 5;

const MINUTE: i64 = 60 * 1000;
const DAY: i64 = 24 * 60 * MINUTE;
/// How many days are shown, and as many before them to compare with.
const DAYS: i64 = 30;
const KEPT: i64 = 90 * DAY;
/// Longer than this between two looks, and we don't know what was.
const GAP: i64 = 12 * MINUTE;
const RELEASES_SHOWN: usize = 6;

/// One look: when, and how many milliseconds the answer took. None: no answer.
type Look = (i64, Option<i64>);

/// What GitHub said last. It is asked again after a restart, so it isn't kept.
#[derive(Default)]
pub struct Said {
    at: Option<i64>,
    /// The Mac versions that are out, by commit, and when the testers got each.
    macs: BTreeMap<String, String>,
    downloads: Vec<Download>,
    is_silent: bool,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
struct Download {
    version: String,
    build: u32,
    made: String,
    /// The .dmg is what a person loads. The .zip is what an update loads.
    dmg: u64,
    zip: u64,
    /// Both together a week ago, once we have looked for that long.
    before: Option<u64>,
}

/// How one version went to the testers of one platform.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct Way {
    how: How,
    at: Option<String>,
}
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
enum How {
    Sent,
    Failed,
    /// Nobody told the run to send it.
    ByHand,
}

/// A run that shipped. It is asked for once, when it has ended.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct Ship {
    commit: String,
    version: String,
    build: u32,
    start: String,
    /// Whether everything was built and tested. Without that nothing goes out.
    built: bool,
    iphone: Way,
    android: Way,
}

// MARK: Looking

/// Looks for as long as the program runs, also when nobody has the page open.
pub fn start(app: &Arc<App>) {
    let app = app.clone();
    tokio::spawn(async move {
        let mut asked: Option<Instant> = None;
        loop {
            look(&app).await;
            totals::look(&app);
            if asked.is_none_or(|asked| asked.elapsed() >= ASK_GITHUB_AGAIN) {
                asked = Some(Instant::now());
                let is_silent = match ask_github(&app).await {
                    Ok(()) => false,
                    Err(error) => {
                        tracing::warn!(what = "insights", error, "can't look");
                        true
                    }
                };
                said(&app).is_silent = is_silent;
            }
            tokio::time::sleep(LOOK_AGAIN).await;
        }
    });
}

fn said(app: &App) -> std::sync::MutexGuard<'_, Said> {
    let said: &Mutex<Said> = &app.said;
    said.lock().unwrap_or_else(PoisonError::into_inner)
}

async fn look(app: &App) {
    let places = &app.config.places;
    let server = async || {
        let began = Instant::now();
        let answer = app.board.get(&places.server).await.ok();
        let is_ours = answer.is_some_and(|text| crate::board::build(&text).is_some());
        is_ours.then(|| began.elapsed().as_millis() as i64)
    };
    let mut ms = server().await;
    if ms.is_none() {
        tokio::time::sleep(app.config.try_again.min(TRY_AGAIN)).await;
        ms = server().await;
        // The website is somewhere else. When it doesn't answer either, it may well be our own line, and we saw nothing.
        if ms.is_none() && app.board.get(&places.website).await.is_err() {
            return tracing::warn!("neither the server nor the website answers: that may be us");
        }
    }
    let kept = app.store.with(|db| {
        db.execute("DELETE FROM looks WHERE at < ?1", [now() - KEPT])?;
        db.execute(
            "INSERT OR REPLACE INTO looks (at, ms) VALUES (?1, ?2)",
            params![now(), ms],
        )?;
        Ok(())
    });
    if kept.is_err() {
        tracing::error!("a look couldn't be kept");
    }
}

async fn ask_github(app: &App) -> Result<(), String> {
    let bad = || "not as expected".to_owned();
    let broken = |_| "the database".to_owned();
    let (places, board) = (&app.config.places, &app.board);

    let macs = outs(&board.get(&places.macs).await?).ok_or_else(bad)?;
    let mut downloads = loaded(&board.get(&places.downloads).await?).ok_or_else(bad)?;
    let from_signer = macs.iter().map(|(_, _, one)| one.clone());
    downloads.extend(from_signer);
    downloads.sort_by_key(|one| std::cmp::Reverse(one.build));
    downloads.dedup_by_key(|one| one.build);
    downloads.truncate(RELEASES_SHOWN);
    app.store
        .with(|db| {
            let today = now() / DAY;
            db.execute("DELETE FROM downloads WHERE day < ?1", [today - KEPT / DAY])?;
            for one in &mut downloads {
                let all = one.dmg + one.zip;
                db.execute(
                    "INSERT OR REPLACE INTO downloads (day, build, loaded) VALUES (?1, ?2, ?3)",
                    params![today, one.build, all as i64],
                )?;
                // Exactly that day, or nothing: another one would be another comparison.
                let find = "SELECT max(loaded) FROM downloads WHERE build = ?1 AND day = ?2";
                let before: Option<i64> =
                    db.query_row(find, params![one.build, today - 7], |row| row.get(0))?;
                one.before = before.map(|loaded| loaded as u64);
            }
            Ok(())
        })
        .map_err(broken)?;
    let names: BTreeMap<String, String> = macs
        .iter()
        .map(|(commit, _, one)| (commit.clone(), one.version.clone()))
        .collect();
    {
        let mut said = said(app);
        said.macs = macs
            .into_iter()
            .map(|(commit, made, _)| (commit, made))
            .collect();
        said.downloads = downloads;
    }

    let runs = ended(&board.get(&places.ships).await?).ok_or_else(bad)?;
    let mut fresh = 0;
    for (id, end, commit, start) in runs {
        let find = "SELECT count(*) FROM ships WHERE run = ?1 AND ended = ?2";
        let is_known = app
            .store
            .with(|db| Ok(db.query_row(find, params![id as i64, end], |row| row.get::<_, i64>(0))?))
            .map_err(broken)?
            > 0;
        if is_known || fresh == NEW_AT_ONCE {
            continue;
        }
        fresh += 1;
        let ship = match ship(app, id, commit, start, &names).await {
            Ok(ship) => ship,
            // One that can't be read doesn't keep us from the others. It is asked for again in an hour.
            Err(error) => {
                tracing::warn!(run = id, error, "can't read a release");
                continue;
            }
        };
        let body = serde_json::to_string(&ship).map_err(|error| error.to_string())?;
        let add = "INSERT OR REPLACE INTO ships (run, ended, body) VALUES (?1, ?2, ?3)";
        app.store
            .with(|db| Ok(db.execute(add, params![id as i64, end, body])?))
            .map_err(broken)?;
    }
    said(app).at = Some(now());
    Ok(())
}

/// $names: the version that the signer gave a commit. "What's new" has it for the others.
async fn ship(
    app: &App,
    run: u64,
    commit: String,
    start: String,
    names: &BTreeMap<String, String>,
) -> Result<Ship, String> {
    let bad = || "not as expected".to_owned();
    let (places, board) = (&app.config.places, &app.board);
    let jobs = format!("{}/{run}/jobs?per_page=100", places.run);
    let (built, iphone, android) = ways(&board.get(&jobs).await?).ok_or_else(bad)?;
    let version = match names.get(&commit) {
        Some(version) => version.clone(),
        None => {
            let text = format!("{}/{commit}/WHATS_NEW.md", places.text);
            let all = news(&board.get(&text).await?).ok_or_else(bad)?;
            all[0].version.clone()
        }
    };
    // The build number is the number of commits, so with one on each page it is the last page.
    let commits = format!("{}{commit}", places.commit);
    let build = last_page(&board.get_all(&commits).await?.1).ok_or_else(bad)?;
    Ok(Ship {
        commit,
        version,
        build,
        start,
        built,
        iphone,
        android,
    })
}

// MARK: Reading GitHub

/// The version and the build in "mac/v1.26.1231+1756".
fn tag(name: &str) -> Option<(String, u32)> {
    let (version, build) = name.strip_prefix("mac/v")?.split_once('+')?;
    let is_name = version.len() <= 20 && version.bytes().all(|b| b.is_ascii_digit() || b == b'.');
    Some((is_name.then(|| version.to_owned())?, build.parse().ok()?))
}

fn download(one: &Value) -> Option<Download> {
    let (version, build) = tag(one["tag_name"].as_str()?)?;
    let count = |end: &str| -> u64 {
        let ours = one["assets"].as_array().into_iter().flatten();
        let ours = ours.filter(|file| {
            file["name"]
                .as_str()
                .is_some_and(|name| name.ends_with(end))
        });
        ours.filter_map(|file| file["download_count"].as_u64())
            .sum()
    };
    Some(Download {
        version,
        build,
        made: short(one["published_at"].as_str()?, 30),
        dmg: count(".dmg"),
        zip: count(".zip"),
        before: None,
    })
}

/// The releases in our own repository.
fn loaded(text: &str) -> Option<Vec<Download>> {
    let all: Value = serde_json::from_str(text).ok()?;
    Some(all.as_array()?.iter().filter_map(download).collect())
}

/// What the signer published: the commit, when, and how often it was loaded. The signer writes the commit into the first line.
fn outs(text: &str) -> Option<Vec<(String, String, Download)>> {
    let all: Value = serde_json::from_str(text).ok()?;
    let ours = all.as_array()?.iter().filter_map(|one| {
        if one["author"]["login"] != SIGNER || one["draft"] == true {
            return None;
        }
        let commit = one["body"]
            .as_str()?
            .strip_prefix("From commit ")?
            .get(..40)?;
        let download = download(one)?;
        Some((commit.to_owned(), download.made.clone(), download))
    });
    Some(ours.collect())
}

/// Our own shipping runs that have ended: number, end, commit and start. The start is the merge.
fn ended(text: &str) -> Option<Vec<(u64, String, String, String)>> {
    let page: Value = serde_json::from_str(text).ok()?;
    let ours = page["workflow_runs"].as_array()?.iter().filter_map(|run| {
        let commit = run["head_sha"].as_str()?;
        let is_ours = run["head_repository"]["full_name"] == REPO
            && run["status"] == "completed"
            && commit.len() == 40
            && commit.bytes().all(|byte| byte.is_ascii_hexdigit());
        is_ours.then_some((
            run["id"].as_u64()?,
            short(run["updated_at"].as_str()?, 30),
            commit.to_owned(),
            short(run["created_at"].as_str()?, 30),
        ))
    });
    Some(ours.collect())
}

/// Whether the Mac app was built, and how the two stores' testers got it. GitHub has few Macs, so the iPhone has three tries, and one good one is enough.
fn ways(text: &str) -> Option<(bool, Way, Way)> {
    let page: Value = serde_json::from_str(text).ok()?;
    let jobs = page["jobs"].as_array()?;
    let is_proved = |name: &str| {
        jobs.iter()
            .any(|job| job["name"] == name && job["conclusion"] == "success")
    };
    let built = is_proved("proof");
    let others = if has_two_proofs(jobs) {
        is_proved("proof-others")
    } else {
        built
    };
    let way = |names: &[&str]| {
        let ours = || {
            jobs.iter()
                .filter(|job| names.iter().any(|name| job["name"] == *name))
        };
        let good = ours().find(|job| job["conclusion"] == "success");
        let at = good.and_then(|job| job["completed_at"].as_str());
        let how = if good.is_some() {
            How::Sent
        } else if !others || ours().any(|job| job["conclusion"] != "skipped") {
            How::Failed
        } else {
            How::ByHand
        };
        Way {
            how,
            at: at.map(|at| short(at, 30)),
        }
    };
    let iphone = way(&["testflight", "testflight-2", "testflight-3"]);
    Some((built, iphone, way(&["google-play"])))
}

// MARK: Counting

/// The middle one: one slow answer in a day shouldn't look like a slow day.
fn middle(mut all: Vec<i64>) -> Option<i64> {
    all.sort_unstable();
    all.get(all.len() / 2).copied()
}

fn total<'a>(looks: impl Iterator<Item = &'a Look>) -> Value {
    let looks: Vec<_> = looks.collect();
    let good: Vec<i64> = looks.iter().filter_map(|look| look.1).collect();
    json!({ "looks": looks.len(), "good": good.len(), "ms": middle(good) })
}

/// Each time without an answer: from the first look that got none to the first that got one again. "to" is null while it goes on.
/// When we stopped looking in the middle, it ends with the last bad look, and "atLeast" says that it may have been longer.
fn outages(looks: &[Look], now: i64) -> Vec<Value> {
    let mut all = vec![];
    let mut open: Option<(i64, i64)> = None;
    let one = |from: i64, to: Option<i64>, at_least: bool| json!({ "from": from, "to": to, "atLeast": at_least });
    for &(at, ms) in looks {
        if let Some((from, last)) = open
            && (ms.is_some() || at - last > GAP)
        {
            let is_unclear = at - last > GAP;
            all.push(one(
                from,
                Some(if is_unclear { last } else { at }),
                is_unclear,
            ));
            open = None;
        }
        if ms.is_none() {
            open = Some((open.map_or(at, |(from, _)| from), at));
        }
    }
    if let Some((from, last)) = open {
        let is_unclear = now - last > GAP;
        all.push(one(from, is_unclear.then_some(last), is_unclear));
    }
    all.reverse();
    all
}

/// How long we didn't look, since the first look.
fn unseen(looks: &[Look], now: i64) -> i64 {
    let ends = looks.iter().skip(1).map(|look| look.0).chain([now]);
    let between = looks.iter().zip(ends).map(|(look, next)| next - look.0);
    between.filter(|gap| *gap > GAP).sum()
}

/// $east: how many minutes the clock of whoever looks is ahead, so that a day is their day.
fn server(looks: &[Look], now: i64, east: i64) -> Value {
    let today = (now + east * MINUTE).div_euclid(DAY);
    // The beginning of the first day that is shown.
    let from = (today - DAYS + 1) * DAY - east * MINUTE;
    let first = looks.partition_point(|look| look.0 < from);
    let (old, new) = looks.split_at(first);
    let mut days = vec![];
    for day in new.chunk_by(|a, b| {
        (a.0 + east * MINUTE).div_euclid(DAY) == (b.0 + east * MINUTE).div_euclid(DAY)
    }) {
        let mut one = total(day.iter());
        // The day itself, whatever the clock of the browser: its number since 1970.
        one["day"] = json!((day[0].0 + east * MINUTE).div_euclid(DAY));
        days.push(one);
    }
    let before = from - DAYS * DAY;
    let has_before = looks.first().is_some_and(|look| look.0 <= before + DAY);
    json!({
        "since": looks.first().map(|look| look.0), "at": looks.last().map(|look| look.0), "works": looks.last().map(|look| look.1.is_some()),
        "today": today, "days": days, "now": total(new.iter()), "unseen": unseen(new, now), "outages": outages(new, now),
        // Only when there is a whole month before.
        "before": has_before.then(|| total(old.iter().filter(|look| look.0 >= before))),
    })
}

// MARK: Showing

#[derive(Deserialize)]
pub struct Asked {
    #[serde(default)]
    east: i64,
}

/// Everybody who is signed in may see it. Asking for it doesn't count as using the page, so it doesn't keep a session alive.
pub async fn insights(
    State(app): State<Arc<App>>,
    headers: HeaderMap,
    Query(asked): Query<Asked>,
) -> Result<Json<Value>> {
    let cookie = Cookie::Session.read(&headers).ok_or(Fail::OUT)?;
    let (looks, ships, days) = app.store.with(|db| {
        store::is_session(db, &cookie)?
            .then_some(())
            .ok_or(Fail::OUT)?;
        let looks: Vec<Look> = db
            .prepare("SELECT at, ms FROM looks ORDER BY at")?
            .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?
            .collect::<rusqlite::Result<_>>()?;
        let ships: Vec<String> = db
            .prepare("SELECT body FROM ships ORDER BY run DESC LIMIT ?1")?
            .query_map([RELEASES_SHOWN as i64], |row| row.get(0))?
            .collect::<rusqlite::Result<_>>()?;
        Ok((looks, ships, totals::shown(&app, db)?))
    })?;
    let said = said(&app);
    let ships = ships
        .iter()
        .filter_map(|body| serde_json::from_str::<Ship>(body).ok());
    let ships: Vec<Value> = ships
        .map(|ship| {
            let mac = said.macs.get(&ship.commit);
            let mut one = json!(ship);
            one["mac"] = json!(mac);
            one
        })
        .collect();
    // No clock on earth is further away.
    let east = asked.east.clamp(-14 * 60, 14 * 60);
    Ok(Json(json!({
        "use": days,
        "server": server(&looks, now(), east),
        "github": { "at": said.at, "isSilent": said.is_silent, "ships": ships, "downloads": said.downloads },
    })))
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOW: i64 = 20_000 * DAY + 10 * 60 * MINUTE;
    /// Looks every five minutes that end now, from the first to the last: how many, and whether there was an answer.
    fn looks(all: &[(i64, bool)]) -> Vec<Look> {
        let count: i64 = all.iter().map(|one| one.0).sum();
        let each = all.iter().flat_map(|&(n, good)| (0..n).map(move |_| good));
        each.enumerate()
            .map(|(i, good)| {
                (
                    NOW - (count - 1 - i as i64) * 5 * MINUTE,
                    good.then_some(100 + i as i64 % 3),
                )
            })
            .collect()
    }

    #[test]
    fn an_outage_goes_from_the_first_silence_to_the_next_answer() {
        assert!(outages(&looks(&[(9, true)]), NOW).is_empty());
        let all = outages(
            &looks(&[(3, true), (2, false), (4, true), (1, false), (1, true)]),
            NOW,
        );
        let ago = |minutes: i64| NOW - minutes * MINUTE;
        assert_eq!(
            all,
            [
                json!({ "from": ago(5), "to": ago(0), "atLeast": false }),
                json!({ "from": ago(35), "to": ago(25), "atLeast": false })
            ]
        );
        // It goes on.
        let now = outages(&looks(&[(3, true), (2, false)]), NOW);
        assert_eq!(
            now,
            [json!({ "from": ago(5), "to": null, "atLeast": false })]
        );
    }

    #[test]
    fn what_we_did_not_see_is_neither_up_nor_down() {
        // Bad, then nobody looked for an hour, then good.
        let all = [
            (NOW - 70 * MINUTE, Some(9)),
            (NOW - 65 * MINUTE, None),
            (NOW - 5 * MINUTE, Some(9)),
            (NOW, Some(9)),
        ];
        assert_eq!(
            outages(&all, NOW),
            [json!({ "from": NOW - 65 * MINUTE, "to": NOW - 65 * MINUTE, "atLeast": true })]
        );
        let says = server(&all, NOW, 0);
        assert_eq!(
            (&says["now"]["looks"], &says["now"]["good"], &says["unseen"]),
            (&json!(4), &json!(3), &json!(60 * MINUTE))
        );
        // We stopped looking while it was down, and never began again.
        assert_eq!(outages(&all[..2], NOW)[0]["atLeast"], true);
        assert_eq!(server(&[], NOW, 0)["at"], Value::Null);
    }

    #[test]
    fn a_day_is_the_day_of_whoever_looks_and_a_month_is_only_compared_with_a_whole_one() {
        let two = [(20_000 * DAY - 30 * MINUTE, Some(1)), (NOW, Some(3))];
        assert_eq!(server(&two, NOW, 0)["days"].as_array().unwrap().len(), 2);
        // Two hours further east both are on the same day.
        let east = server(&two, NOW, 120);
        assert_eq!(
            east["days"],
            json!([{ "looks": 2, "good": 2, "ms": 3, "day": 20_000 }])
        );
        assert_eq!(east["before"], Value::Null);
        let long: Vec<Look> = (0..61)
            .map(|day| (NOW - (60 - day) * DAY, (day != 5).then_some(day)))
            .collect();
        let says = server(&long, NOW, 0);
        assert_eq!(
            (
                &says["now"]["looks"],
                &says["before"]["looks"],
                &says["before"]["good"]
            ),
            (&json!(30), &json!(30), &json!(29))
        );
        assert_eq!(server(&long[2..], NOW, 0)["before"], Value::Null);
    }

    #[test]
    fn a_run_says_when_each_store_got_it() {
        let jobs = |all: &[(&str, &str)]| {
            let all = all
                .iter()
                .map(|(name, end)| json!({ "name": name, "conclusion": end, "completed_at": "T" }));
            ways(&json!({ "jobs": all.collect::<Vec<_>>() }).to_string()).unwrap()
        };
        let way = |how, at: Option<&str>| Way {
            how,
            at: at.map(Into::into),
        };
        let good = jobs(&[
            ("proof", "success"),
            ("testflight", "cancelled"),
            ("testflight-2", "success"),
            ("google-play", "failure"),
        ]);
        assert_eq!(
            good,
            (true, way(How::Sent, Some("T")), way(How::Failed, None))
        );
        let by_hand = jobs(&[("proof", "success"), ("testflight", "skipped")]);
        assert_eq!(
            by_hand,
            (true, way(How::ByHand, None), way(How::ByHand, None))
        );
        // The Mac went out, and the others stayed because one of them wasn't built.
        let alone = jobs(&[
            ("proof", "success"),
            ("proof-others", "skipped"),
            ("testflight", "skipped"),
        ]);
        assert_eq!(
            alone,
            (true, way(How::Failed, None), way(How::Failed, None))
        );
        assert_eq!(
            jobs(&[("apple", "failure")]),
            (false, way(How::Failed, None), way(How::Failed, None))
        );
    }

    #[test]
    fn only_the_signers_releases_count_as_out() {
        let sha = "a".repeat(40);
        let one = |who: &str, tag: &str| {
            json!({ "tag_name": tag, "published_at": "T", "draft": false, "author": { "login": who }, "body": format!("From commit {sha}. More"),
            "assets": [{ "name": "a.zip", "download_count": 3 }, { "name": "a.dmg", "download_count": 20 }] })
        };
        let all = json!([
            one(SIGNER, "mac/v1.2.3+7"),
            one("somebody", "mac/v1.2.3+8"),
            one(SIGNER, "mac/v<b>+9")
        ])
        .to_string();
        let all = outs(&all).unwrap();
        assert_eq!(all.len(), 1);
        assert_eq!(
            (&all[0].0, all[0].2.build, all[0].2.dmg, all[0].2.zip),
            (&sha, 7, 20, 3)
        );
        assert_eq!(outs("{}"), None);
    }
}
