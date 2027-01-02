//! How often Tiptop's server answered, which the page "Server" shows, and with `totals` how many people use Tiptop, which "Insights" shows.
//! Nobody is in it: only what we saw ourselves, and totals.
use crate::{
    App,
    fail::{Fail, Result},
    notes,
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
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    sync::Arc,
    time::{Duration, Instant},
};

const LOOK_AGAIN: Duration = Duration::from_secs(5 * 60);
/// One lost packet isn't an outage.
const TRY_AGAIN: Duration = Duration::from_secs(15);
const MINUTE: i64 = 60 * 1000;
const DAY: i64 = 24 * 60 * MINUTE;
/// How many days are shown, and as many before them to compare with.
const DAYS: i64 = 30;
const KEPT: i64 = 90 * DAY;
/// Longer than this between two looks, and we don't know what was.
const GAP: i64 = 12 * MINUTE;

/// One look: when, and how many milliseconds the answer took. None: no answer.
type Look = (i64, Option<i64>);

// MARK: Looking

/// Looks for as long as the program runs, also when nobody has the page open.
pub fn start(app: &Arc<App>) {
    let app = app.clone();
    tokio::spawn(async move {
        loop {
            look(&app).await;
            totals::look(&app);
            tokio::time::sleep(LOOK_AGAIN).await;
        }
    });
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
    let (looks, days, good) = app.store.with(|db| {
        store::is_session(db, &cookie)?
            .then_some(())
            .ok_or(Fail::OUT)?;
        let looks: Vec<Look> = db
            .prepare("SELECT at, ms FROM looks ORDER BY at")?
            .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?
            .collect::<rusqlite::Result<_>>()?;
        let good = notes::shown(app.config.totals.as_deref(), now() / 1000, db)?;
        Ok((looks, totals::shown(&app, db)?, good))
    })?;
    // No clock on earth is further away.
    let east = asked.east.clamp(-14 * 60, 14 * 60);
    Ok(Json(json!({
        "use": days,
        "good": good,
        "server": server(&looks, now(), east),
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
}
