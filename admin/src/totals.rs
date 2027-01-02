//! How many people use Tiptop, as totals only. `tiptop-count` on the server's machine writes three small files, and this reads nothing else of the server.
//! It takes each value by name, so a file with more in it would bring nothing more in here.
//! Our privacy page promises how: the exact numbers by kind of device are only shown, straight from the file, and never written down or logged.
//! What is kept of them, for 400 days, is [`Kept`]: there, anything below five is only "under 5".
use crate::{App, fail::Result, store::now};
use rusqlite::{OptionalExtension, Transaction, params};
use serde::{Deserialize, Deserializer, Serialize, Serializer, de::DeserializeOwned};
use serde_json::{Value, json};
use std::{fs::File, io::Read, path::Path};

const LARGEST: u64 = 4096;
const HOUR: i64 = 60 * 60;
/// The night's file is replaced each night. One that is older says nothing about now.
const OLD: i64 = 48 * HOUR;

/// Devices of each kind. "iphone" is every iPhone and iPad.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Serialize)]
struct Kinds<Count> {
    mac: Count,
    iphone: Count,
    android: Count,
    windows: Count,
}

/// What the night's copy says: about the 24 hours before it, and the 30 days before it.
#[derive(Debug, Deserialize, Serialize)]
struct Night {
    day: String,
    /// When the copy was made, in seconds.
    at: i64,
    accounts: u32,
    /// None: nobody knows.
    new: Option<u32>,
    /// Accounts that were online.
    people: u32,
    people30: u32,
    kinds: Kinds<u32>,
    kinds30: Kinds<u32>,
}

/// Today so far.
#[derive(Debug, Deserialize, Serialize)]
struct Today {
    at: i64,
    /// When this day ends where the server is.
    until: i64,
    accounts: u32,
    new: Option<u32>,
    people: u32,
    kinds: Kinds<u32>,
}

/// Once a week. A group is None when too few people joined. The file itself is already rough, so nothing exact about a few people ever comes here.
#[derive(Debug, Deserialize, Serialize)]
struct Week {
    #[serde(skip_serializing)]
    day: String,
    /// Who joined 7 to 13 days before.
    #[serde(deserialize_with = "given")]
    week: Option<Group>,
    /// Who joined 30 to 36 days before.
    #[serde(deserialize_with = "given")]
    month: Option<Group>,
}

#[derive(Debug, Deserialize, Serialize)]
struct Group {
    /// How many weeks of joining it took to have at least five people.
    weeks: u8,
    people: u32,
    /// Have a computer and a second device.
    two: Share,
    /// Had a device online in the last 7 days.
    online: Share,
    /// Had a phone or tablet online in the last 7 days.
    phone: Share,
}

#[derive(Debug, Deserialize, Serialize)]
#[serde(untagged)]
enum Share {
    Exact(u32),
    Rough(Word),
}

#[derive(Debug, Deserialize, Serialize)]
enum Word {
    #[serde(rename = "a few")]
    Few,
    #[serde(rename = "some")]
    Some,
    #[serde(rename = "all but a few")]
    Most,
}

impl Group {
    /// Never fewer than five people, nor an exact number that says something about a few of them.
    fn is_right(&self) -> bool {
        self.people >= 5
            && [&self.two, &self.online, &self.phone]
                .iter()
                .all(|share| match share {
                    Share::Rough(_) => true,
                    Share::Exact(count) => {
                        let rest = self.people.checked_sub(*count);
                        !(1..5).contains(count) && rest.is_some_and(|rest| !(1..5).contains(&rest))
                    }
                })
    }
}

/// It may be null, but it has to be there.
fn given<'de, D: Deserializer<'de>>(from: D) -> std::result::Result<Option<Group>, D::Error> {
    Option::deserialize(from)
}

/// A number of devices as it may be kept. This is the only place that decides it.
#[derive(Clone, Copy, Debug, PartialEq)]
struct Rough(Option<u32>);

impl From<u32> for Rough {
    fn from(count: u32) -> Rough {
        // 0 too: else the days on which the only one of its kind was online could be told.
        Rough((count >= 5).then_some(count))
    }
}

impl Serialize for Rough {
    fn serialize<S: Serializer>(&self, to: S) -> std::result::Result<S::Ok, S::Error> {
        match self.0 {
            Some(count) => to.serialize_u32(count),
            None => to.serialize_str("under 5"),
        }
    }
}

/// What stays of a night. Nothing by kind for the 30 days.
#[derive(Serialize)]
struct Kept {
    accounts: u32,
    new: Option<u32>,
    people: u32,
    people30: u32,
    kinds: Kinds<Rough>,
}

impl From<&Night> for Kept {
    fn from(night: &Night) -> Kept {
        let Kinds {
            mac,
            iphone,
            android,
            windows,
        } = night.kinds;
        Kept {
            accounts: night.accounts,
            new: night.new,
            people: night.people,
            people30: night.people30,
            kinds: Kinds {
                mac: mac.into(),
                iphone: iphone.into(),
                android: android.into(),
                windows: windows.into(),
            },
        }
    }
}

/// None: there is no such file, or it isn't right.
pub fn read<T: DeserializeOwned>(folder: &Path, name: &str) -> Option<T> {
    let mut text = String::new();
    let file = File::open(folder.join(name)).ok()?;
    file.take(LARGEST).read_to_string(&mut text).ok()?;
    let found = serde_json::from_str(&text).ok();
    if found.is_none() {
        // Without a word of what is in it.
        tracing::warn!(name, "not as expected");
    }
    found
}

/// Without a right file the nights from before stay, and the newest one shows how old it is.
pub fn look(app: &App) {
    let night = app
        .config
        .totals
        .as_deref()
        .and_then(|folder| read::<Night>(folder, "night.json"));
    let week = app
        .config
        .totals
        .as_deref()
        .and_then(|folder| read::<Week>(folder, "week.json"))
        .filter(|one| {
            [&one.week, &one.month]
                .into_iter()
                .flatten()
                .all(Group::is_right)
        });
    let kept = app.store.with(|db| {
        db.execute("DELETE FROM totals WHERE day < date('now', '-400 days')", [])?;
        db.execute("DELETE FROM weeks WHERE day < date('now', '-400 days')", [])?;
        if let Some(week) = &week {
            db.execute(
                "INSERT OR REPLACE INTO weeks (day, body) SELECT ?1, ?2 WHERE date(?1) = ?1 AND ?1 BETWEEN date('now', '-14 days') AND date('now', '+1 day')",
                params![week.day, json!(week).to_string()],
            )?;
        }
        if let Some(night) = &night {
            // Only a real day, written the one way, and none that is still to come: the two clocks may be in different zones.
            db.execute(
                "INSERT OR REPLACE INTO totals (day, body) SELECT ?1, ?2 WHERE date(?1) = ?1 AND ?1 BETWEEN date('now', '-7 days') AND date('now', '+1 day')",
                params![night.day, json!(Kept::from(night)).to_string()],
            )?;
        }
        Ok(())
    });
    if kept.is_err() {
        tracing::error!("the totals couldn't be kept");
    }
}

/// Each night that was counted, the oldest first, and the exact numbers of the last one and of today, as long as they are fresh.
/// None when counting isn't set up and never was.
pub fn shown(app: &App, db: &Transaction) -> Result<Option<Value>> {
    let all = db
        .prepare("SELECT day, body FROM totals ORDER BY day")?
        .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?
        .collect::<rusqlite::Result<Vec<(String, String)>>>()?;
    let nights: Vec<Value> = all
        .into_iter()
        .filter_map(|(day, body)| {
            let mut one: Value = serde_json::from_str(&body).ok()?;
            one["day"] = day.into();
            Some(one)
        })
        .collect();
    // The newest week as it is kept, however old: the page says its day.
    let week: Option<(String, String)> = db
        .query_row(
            "SELECT day, body FROM weeks ORDER BY day DESC LIMIT 1",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .optional()?;
    let week = week.and_then(|(day, body)| {
        let mut one: Value = serde_json::from_str(&body).ok()?;
        one["day"] = day.into();
        Some(one)
    });
    let folder = app.config.totals.as_deref();
    if folder.is_none() && nights.is_empty() {
        return Ok(None);
    }
    let now = now() / 1000;
    let night = folder.and_then(|folder| read::<Night>(folder, "night.json"));
    let today = folder.and_then(|folder| read::<Today>(folder, "now.json"));
    Ok(Some(json!({
        "nights": nights,
        "week": week,
        "night": night.filter(|one| is_fresh(one.at, one.at + OLD, now)),
        // Two days at most, whatever the file says about its end.
        "today": today.filter(|one| is_fresh(one.at, one.until.min(one.at + OLD), now)),
    })))
}

fn is_fresh(at: i64, until: i64, now: i64) -> bool {
    at <= now + HOUR && now < until
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_is_kept_by_kind_is_never_an_exact_small_number() {
        for (count, kept) in [
            (0, json!("under 5")),
            (1, json!("under 5")),
            (4, json!("under 5")),
            (5, json!(5)),
            (23, json!(23)),
        ] {
            assert_eq!(json!(Rough::from(count)), kept);
        }
    }

    #[test]
    fn a_file_counts_only_until_its_end() {
        for (now, is) in [(99, true), (100, true), (199, true), (200, false)] {
            assert_eq!(is_fresh(100, 200, now), is);
        }
        assert!(!is_fresh(100 + 2 * HOUR, 9 * HOUR, 100), "from the future");
    }
}
