//! How many people use Tiptop, as totals only. `tiptop-count` on the server's machine writes one small file each night, and this keeps each day for 400 days, as our privacy page says.
//! It reads nothing else of the server, and takes each value by name: a file with more in it would bring nothing more in here.
use crate::{App, fail::Result};
use rusqlite::{Transaction, params};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{fs::File, io::Read, path::Path};

const LARGEST: u64 = 4096;

/// One to four is only ever "under 5", and more is rounded down to 5, 10, 15. Anything else would say more than our privacy page allows.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Serialize)]
#[serde(try_from = "Value", into = "Value")]
enum Count {
    Few,
    AtLeast(u64),
}

impl TryFrom<Value> for Count {
    type Error = &'static str;

    fn try_from(value: Value) -> Result<Count, &'static str> {
        match value.as_u64() {
            Some(count) if count % 5 == 0 => Ok(Count::AtLeast(count)),
            None if value == "under 5" => Ok(Count::Few),
            _ => Err("not a total"),
        }
    }
}

impl From<Count> for Value {
    fn from(count: Count) -> Value {
        match count {
            Count::Few => "under 5".into(),
            Count::AtLeast(count) => count.into(),
        }
    }
}

/// What was counted in one night. "iphone" is every iPhone and iPad.
#[derive(Debug, Deserialize, PartialEq, Serialize)]
struct Totals {
    accounts: Count,
    /// Accounts that came within a week. None: nobody knows.
    new: Option<Count>,
    /// Accounts that were online within a day, and then devices, by kind.
    people: Count,
    mac: Count,
    #[serde(alias = "ios")]
    iphone: Count,
    android: Count,
    windows: Count,
}

fn read(path: &Path) -> Result<(String, Totals), String> {
    let mut text = String::new();
    let file = File::open(path).map_err(|error| error.to_string())?;
    file.take(LARGEST)
        .read_to_string(&mut text)
        .map_err(|error| error.to_string())?;
    understand(&text).ok_or_else(|| "not as expected".into())
}

fn understand(text: &str) -> Option<(String, Totals)> {
    let all: Value = serde_json::from_str(text).ok()?;
    Some((
        all["day"].as_str()?.to_owned(),
        serde_json::from_value(all).ok()?,
    ))
}

/// Without a right file the days from before stay, and the newest one shows how old it is.
pub fn look(app: &App) {
    let found = app.config.totals.as_deref().map(read);
    let kept = app.store.with(|db| {
        db.execute(
            "DELETE FROM totals WHERE day < date('now', '-400 days')",
            [],
        )?;
        if let Some(Ok((day, totals))) = &found {
            keep(db, day, totals)?;
        }
        Ok(())
    });
    if let Some(Err(error)) = found {
        tracing::warn!(what = "totals", error, "can't look");
    }
    if kept.is_err() {
        tracing::error!("the totals couldn't be kept");
    }
}

fn keep(db: &Transaction, day: &str, totals: &Totals) -> Result<()> {
    // Only a real day, written the one way, and none that is still to come: the two machines' clocks may be in different zones.
    db.execute(
        "INSERT OR REPLACE INTO totals (day, body) SELECT ?1, ?2 WHERE date(?1) = ?1 AND ?1 BETWEEN date('now', '-7 days') AND date('now', '+1 day')",
        params![day, json!(totals).to_string()],
    )?;
    Ok(())
}

/// Each night that was counted, the oldest first. None when counting isn't set up and never was.
pub fn shown(app: &App, db: &Transaction) -> Result<Option<Vec<Value>>> {
    let all = db
        .prepare("SELECT day, body FROM totals ORDER BY day")?
        .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?
        .collect::<rusqlite::Result<Vec<(String, String)>>>()?;
    let days: Vec<Value> = all
        .into_iter()
        .filter_map(|(day, body)| {
            let mut one = json!(serde_json::from_str::<Totals>(&body).ok()?);
            one["day"] = day.into();
            Some(one)
        })
        .collect();
    Ok((app.config.totals.is_some() || !days.is_empty()).then_some(days))
}

#[cfg(test)]
mod tests {
    use super::*;

    const FILE: &str = r#"{"day":"2027-01-02","accounts":20,"people":10,"mac":5,"ios":"under 5","android":0,"windows":0,"linux":0,"new":null}"#;

    #[test]
    fn it_takes_what_the_count_writes_and_nothing_more() {
        let (day, totals) = understand(FILE).unwrap();
        assert_eq!(day, "2027-01-02");
        assert_eq!(
            json!(totals),
            json!({ "accounts": 20, "new": null, "people": 10, "mac": 5, "iphone": "under 5", "android": 0, "windows": 0 })
        );
        // What is kept is read again the same way.
        let again: Totals = serde_json::from_value(json!(totals)).unwrap();
        assert_eq!(again, totals);
        let more = FILE.replace("\"linux\":0", "\"linux\":0,\"who\":[\"secret\"]");
        assert_eq!(understand(&more).unwrap().1, totals);
    }

    #[test]
    fn a_number_that_says_too_much_or_isnt_one_never_comes_in() {
        for wrong in ["3", "21", "-5", "5.5", "\"5\"", "\"under 4\"", "null", "[]"] {
            let text = FILE.replace("\"accounts\":20", &format!("\"accounts\":{wrong}"));
            assert!(understand(&text).is_none(), "{wrong}");
        }
        for wrong in ["", "{}", "[]", "null", &FILE[..50]] {
            assert!(understand(wrong).is_none(), "{wrong}");
        }
    }
}
