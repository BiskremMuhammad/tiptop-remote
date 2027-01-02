//! Whether Tiptop is good, from the weekly note of devices whose owner said yes: `packages/protocol/NOTE.md`.
//! `tiptop-notes` on the server's machine writes one file of sums for each finished week, and deletes it after 400 days. They are only read here and never kept, so that no copy of ours has them for longer.
//! It takes each sum by name. A file that isn't right counts as none.
use crate::{fail::Result, totals::read};
use rusqlite::{Transaction, params};
use serde::Deserialize;
use serde_json::{Value, json};
use std::{collections::BTreeMap, path::Path};

/// How many weeks the page shows.
const WEEKS: usize = 12;
/// A finished week stands there from its second Monday on. So long after that the night's job has looked for it.
const LOOKED: i64 = 30 * 60 * 60;
/// The same rules as on the server's machine.
const FEW: u64 = 5;
const FEW_FOR_A_GROUP: u64 = 10;
const KINDS: [&str; 5] = ["mac", "windows", "ios", "android", "others"];
const REASONS: [&str; 7] = [
    "noAnswer",
    "line",
    "notAllowed",
    "noPicture",
    "pin",
    "version",
    "other",
];
const USED: [&str; 6] = [
    "clipboard",
    "files",
    "secondDisplay",
    "keyMapping",
    "dictation",
    "zoom",
];

type Sums = BTreeMap<String, u64>;

#[derive(Deserialize)]
struct File {
    week: String,
    /// More notes than devices that were online, so some are false. None: nobody could compare.
    doubt: Option<bool>,
    all: Sums,
    #[serde(flatten)]
    rest: BTreeMap<String, Value>,
}

/// One week for the page, and what is added up with other weeks.
struct Week {
    is_false: bool,
    /// Minutes, openings that worked, and days with one.
    time: [u64; 3],
    /// Devices that opened a computer for the first time in their four weeks.
    firsts: u64,
    shown: Value,
}

fn week(file: File, day: &str) -> Option<Week> {
    let of = |name: &str| file.all.get(name).copied();
    let all = |names: &[&str]| {
        names
            .iter()
            .map(|name| of(name))
            .collect::<Option<Vec<_>>>()
    };
    let (notes, opened, worked) = (of("notes")?, of("opened")?, of("worked")?);
    let groups = groups(&file.rest, [notes, opened, worked])?;
    if file.week != day || notes < FEW || worked > opened || of("lost")? > worked {
        return None;
    }
    let mut failed = serde_json::Map::new();
    for why in REASONS {
        let both = [
            of(&format!("failed_{why}"))?,
            of(&format!("failedDevices_{why}"))?,
        ];
        failed.insert(why.into(), json!(both));
    }
    let mut used = serde_json::Map::new();
    for what in USED {
        used.insert(what.into(), json!(of(&format!("used_{what}_yes"))?));
    }
    let time = [of("minutes")?, worked, of("days")?];
    Some(Week {
        is_false: file.doubt == Some(true),
        time,
        firsts: of("firstInBlock_yes")?,
        shown: json!({
            "isUnchecked": file.doubt.is_none(),
            "notes": notes,
            "first": of("firstNote_yes")?,
            "opened": opened,
            "worked": worked,
            "lost": [of("lost")?, of("lostDevices")?],
            "failed": failed,
            "groups": groups,
            "picture": all(&["picture_under1", "picture_1to2", "picture_2to5", "picture_over5"])?,
            "rougher": all(&["rougher_never", "rougher_some", "rougher_most"])?,
            "days": all(&["days_0", "days_1to2", "days_3to5", "days_6to7"])?,
            "session": all(&["session_under5", "session_5to15", "session_15to60", "session_longer"])?,
            "line": all(&["line_home", "line_internet", "line_both"])?,
            "computers": all(&["computers_mac_yes", "computers_windows_yes"])?,
            "app": all(&["app_newest", "app_before", "app_older", "app_unknown"])?,
            "used": used,
        }),
    })
}

/// How many notes each kind of device sent, how often it opened a computer and how often that worked. Nothing else exists by kind.
/// The groups add up to all, so nobody can work out what a small kind said. None: that isn't so.
fn groups(rest: &BTreeMap<String, Value>, all: [u64; 3]) -> Option<Vec<Value>> {
    let (mut found, mut left) = (vec![], all);
    for kind in KINDS {
        let Some(one) = rest.get(kind) else { continue };
        let three = [&one["notes"], &one["opened"], &one["worked"]].map(Value::as_u64);
        let [Some(notes), Some(opened), Some(worked)] = three else {
            return None;
        };
        if notes < FEW_FOR_A_GROUP || worked > opened {
            return None;
        }
        for (left, one) in left.iter_mut().zip([notes, opened, worked]) {
            *left = left.checked_sub(one)?;
        }
        found.push(json!({ "kind": kind, "notes": notes, "opened": opened, "worked": worked }));
    }
    (found.is_empty() || found.len() > 1 && left == [0; 3]).then_some(found)
}

/// None as long as no week is there, so that the page says nothing about it.
/// "last" is None when the newest week has no numbers: too few notes, none that came, or false ones. Which of the first two it was, nobody can tell from here.
pub fn shown(folder: Option<&Path>, now: i64, db: &Transaction) -> Result<Option<Value>> {
    let Some(folder) = folder else {
        return Ok(None);
    };
    // The newest Monday whose week takes no more notes, and those before it. Which week of ours each is, counted from the first one. And when it was over.
    let find = "WITH RECURSIVE ago (weeks) AS (SELECT 2 UNION ALL SELECT weeks + 1 FROM ago WHERE weeks < 2 + ?2),
        mondays (day) AS (SELECT date(?1, 'unixepoch', '-6 days', 'weekday 1', (-7 * weeks) || ' days') FROM ago)
        SELECT day, CAST(julianday(day) - julianday('2027-01-04') AS INTEGER) / 7, unixepoch(day, '+14 days') FROM mondays ORDER BY day DESC";
    let days: Vec<(String, i64, i64)> = db
        .prepare(find)?
        .query_map(params![now, WEEKS as i64], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?))
        })?
        .collect::<rusqlite::Result<_>>()?;
    let mut all: Vec<(String, i64, Option<Week>)> = days
        .iter()
        .map(|(day, number, _)| {
            let file = read::<File>(folder, &format!("note-{day}.json"));
            let week = file.and_then(|file| week(file, day));
            (day.clone(), *number, week)
        })
        .collect();
    // On its Monday it may just not be there yet.
    if all[0].2.is_none() && now < days[0].2 + LOOKED {
        all.remove(0);
    }
    all.truncate(WEEKS);
    while all.last().is_some_and(|one| one.2.is_none()) {
        all.pop();
    }
    let Some((day, newest, last)) = all.first() else {
        return Ok(None);
    };
    // Four weeks are a fixed block. Without one of them, or with false notes in it, nobody knows its sum.
    let end = (newest + 1).div_euclid(4) * 4;
    let month = (end - 4..end)
        .map(|number| {
            let one = all.iter().find(|one| one.1 == number)?.2.as_ref()?;
            (!one.is_false).then_some(one.firsts)
        })
        .sum::<Option<u64>>();
    let weeks: Vec<Value> = all
        .iter()
        .rev()
        .map(|(day, _, week)| {
            let time = week
                .as_ref()
                .filter(|one| !one.is_false)
                .map(|one| one.time);
            json!({ "day": day, "time": time })
        })
        .collect();
    let is_false = last.as_ref().is_some_and(|one| one.is_false);
    Ok(Some(json!({
        "day": day,
        "weeks": weeks,
        "month": month,
        "isFalse": is_false,
        "last": last.as_ref().filter(|_| !is_false).map(|one| &one.shown),
    })))
}

#[cfg(test)]
mod tests {
    use super::*;
    use rusqlite::Connection;
    use std::fs;

    /// A week in which each note adds one to every sum.
    fn note(day: &str, doubt: Option<bool>, notes: u64) -> Value {
        let mut all = json!({});
        let choices = "notes opened worked lost lostDevices minutes days picture_under1 picture_1to2 picture_2to5 picture_over5 session_under5 session_5to15
            session_15to60 session_longer days_0 days_1to2 days_3to5 days_6to7 line_home line_internet line_both rougher_never rougher_some rougher_most
            computers_mac_yes computers_windows_yes app_newest app_before app_older app_unknown firstNote_yes firstInBlock_yes";
        for name in choices.split_whitespace() {
            all[name] = notes.into();
        }
        for why in REASONS {
            all[format!("failed_{why}")] = notes.into();
            all[format!("failedDevices_{why}")] = notes.into();
        }
        for what in USED {
            all[format!("used_{what}_yes")] = notes.into();
        }
        json!({ "week": day, "doubt": doubt, "all": all })
    }
    fn group(notes: u64) -> Value {
        json!({ "notes": notes, "opened": notes, "worked": notes })
    }

    struct Folder(std::path::PathBuf);
    impl Folder {
        fn new(name: &str) -> Folder {
            let path = std::env::temp_dir().join(format!("tiptop-{name}-{}", std::process::id()));
            fs::create_dir_all(&path).unwrap();
            Folder(path)
        }
        fn put(&self, one: &Value) {
            let name = format!("note-{}.json", one["week"].as_str().unwrap());
            fs::write(self.0.join(name), one.to_string()).unwrap();
        }
        /// $now: as "2027-01-18 09:00".
        fn at(&self, now: &str) -> Value {
            let mut db = Connection::open_in_memory().unwrap();
            let db = db.transaction().unwrap();
            let now = db.query_row("SELECT unixepoch(?1)", [now], |row| row.get(0));
            json!(shown(Some(&self.0), now.unwrap(), &db).unwrap())
        }
    }
    impl Drop for Folder {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn a_week_is_there_once_it_takes_no_more_notes() {
        let folder = Folder::new("weeks");
        assert_eq!(folder.at("2027-01-18 09:00"), Value::Null, "no week yet");
        folder.put(&note("2027-01-04", Some(false), 6));
        assert_eq!(
            folder.at("2027-01-17 23:59"),
            Value::Null,
            "still takes notes"
        );
        let says = folder.at("2027-01-18 09:00");
        assert_eq!(
            (&says["day"], &says["month"], &says["isFalse"]),
            (&json!("2027-01-04"), &Value::Null, &json!(false))
        );
        assert_eq!(
            says["weeks"],
            json!([{ "day": "2027-01-04", "time": [6, 6, 6] }])
        );
        let last = &says["last"];
        assert_eq!(
            (
                &last["notes"],
                &last["lost"],
                &last["failed"]["pin"],
                &last["groups"]
            ),
            (&json!(6), &json!([6, 6]), &json!([6, 6]), &json!([]))
        );
        // On the next Monday the new one may not be there yet. A day later it is missing.
        assert_eq!(folder.at("2027-01-25 09:00"), says);
        let later = folder.at("2027-01-26 09:00");
        assert_eq!(
            (&later["day"], &later["last"], &later["weeks"][1]["time"]),
            (&json!("2027-01-11"), &Value::Null, &Value::Null)
        );
        // Long after the last one the page is quiet again.
        assert_eq!(folder.at("2027-06-26 09:00"), Value::Null);
    }

    #[test]
    fn four_weeks_are_known_only_together() {
        let folder = Folder::new("blocks");
        let days = ["2027-01-04", "2027-01-11", "2027-01-18", "2027-01-25"];
        for day in days {
            folder.put(&note(day, Some(false), 7));
        }
        assert_eq!(folder.at("2027-02-03 09:00")["month"], Value::Null, "three");
        assert_eq!(folder.at("2027-02-09 09:00")["month"], 28);
        folder.put(&note("2027-02-01", Some(false), 9));
        assert_eq!(
            folder.at("2027-02-16 09:00")["month"],
            28,
            "the block before"
        );
        folder.put(&note(days[1], Some(true), 7));
        assert_eq!(
            folder.at("2027-02-16 09:00")["month"],
            Value::Null,
            "a false one"
        );
    }

    #[test]
    fn false_notes_show_no_numbers() {
        let folder = Folder::new("false");
        folder.put(&note("2027-01-04", Some(true), 60));
        let says = folder.at("2027-01-20 09:00");
        assert_eq!(
            (&says["isFalse"], &says["last"], &says["weeks"][0]["time"]),
            (&json!(true), &Value::Null, &Value::Null)
        );
        folder.put(&note("2027-01-04", None, 60));
        assert_eq!(folder.at("2027-01-20 09:00")["last"]["isUnchecked"], true);
    }

    #[test]
    fn a_week_that_is_not_right_counts_as_none() {
        let folder = Folder::new("wrong");
        let good = || note("2027-01-04", Some(false), 30);
        let with = |change: &dyn Fn(&mut Value)| {
            let mut one = good();
            change(&mut one);
            one
        };
        let mut right = with(&|one| one["mac"] = group(18));
        right["others"] = group(12);
        folder.put(&right);
        let groups = folder.at("2027-01-20 09:00")["last"]["groups"].clone();
        assert_eq!(groups.as_array().unwrap().len(), 2);
        assert_eq!(groups[1]["kind"], "others");
        for (wrong, why) in [
            (note("2027-01-04", Some(false), 4), "four notes"),
            (with(&|one| one["all"]["worked"] = 31.into()), "more worked"),
            (with(&|one| one["all"]["lost"] = (-1).into()), "below 0"),
            (
                with(&|one| one["all"]["picture_1to2"] = "maya".into()),
                "a word",
            ),
            (
                with(&|one| drop(one["all"].as_object_mut().unwrap().remove("days_0"))),
                "one is missing",
            ),
            (with(&|one| one["ios"] = group(30)), "one group alone"),
            (
                with(&|one| (one["ios"], one["mac"]) = (group(21), group(9))),
                "a small group",
            ),
            (
                with(&|one| (one["ios"], one["mac"]) = (group(15), group(14))),
                "one can be told from the rest",
            ),
        ] {
            folder.put(&wrong);
            assert_eq!(folder.at("2027-01-20 09:00"), Value::Null, "{why}");
        }
        let mut moved = good();
        moved["week"] = "2027-01-11".into();
        fs::write(folder.0.join("note-2027-01-04.json"), moved.to_string()).unwrap();
        assert_eq!(folder.at("2027-01-20 09:00"), Value::Null, "another week");
    }

    /// Made by the real `tiptop-notes`, with another number in each sum.
    #[test]
    fn a_file_from_the_machine_is_read_right() {
        let folder = Folder::new("real");
        let file = include_bytes!("../tests/note-2026-12-14.json");
        fs::write(folder.0.join("note-2026-12-14.json"), file).unwrap();
        let says = folder.at("2026-12-29 09:00");
        assert_eq!(says["weeks"][0]["time"], json!([121, 290, 126]));
        assert_eq!(
            says["last"],
            json!({
                "isUnchecked": true, "notes": 41, "first": 157, "opened": 300, "worked": 290, "lost": [115, 116],
                "failed": { "noAnswer": [101, 108], "line": [102, 109], "notAllowed": [103, 110], "noPicture": [104, 111], "pin": [105, 112], "version": [106, 113], "other": [107, 114] },
                "groups": [
                    { "kind": "mac", "notes": 11, "opened": 100, "worked": 97 },
                    { "kind": "ios", "notes": 18, "opened": 120, "worked": 118 },
                    { "kind": "others", "notes": 12, "opened": 80, "worked": 75 }
                ],
                "picture": [117, 118, 119, 120], "rougher": [134, 135, 136], "days": [127, 128, 129, 130], "session": [122, 123, 124, 125],
                "line": [131, 132, 133], "computers": [137, 139], "app": [141, 142, 143, 144],
                "used": { "clipboard": 145, "files": 147, "secondDisplay": 149, "keyMapping": 151, "dictation": 153, "zoom": 155 }
            })
        );
    }
}
