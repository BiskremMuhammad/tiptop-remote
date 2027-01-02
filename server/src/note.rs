//! The weekly note: how well Tiptop worked for somebody who said yes to telling us. `packages/protocol/NOTE.md` has its form.
//! A note is added to sums and dropped. It is never in a log, an error or the accounts' database, and neither is its address.
use crate::{
    App,
    api::{self, Json, Nothing},
    error::{Fail, Result},
    limits::{Rule, Who},
    store::now,
};
use axum::{
    Extension,
    extract::{FromRequest, Request, State},
    http::header::{AUTHORIZATION, COOKIE},
};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::{
    fs,
    io::{self, Write},
    path::{Path, PathBuf},
    sync::{Arc, Mutex, MutexGuard, PoisonError},
};

/// In bytes. A whole one has about 450.
pub const LARGEST: usize = 1024;
/// The app stops counting after this many openings in a week.
const MOST_OPENED: u8 = 100;
/// All sessions of a week together, rounded to 5.
const MOST_MINUTES: u16 = 3000;
/// For everyone together.
const MOST_IN_A_DAY: u32 = 5000;
/// A week with fewer notes is never kept. The running sums go to the disk only after so many more.
const ENOUGH: u32 = 5;
/// A group of kinds of device has at least so many notes.
const ENOUGH_FOR_A_GROUP: u32 = 10;
/// How many finished weeks wait for the night job.
const WEEKS_KEPT: i64 = 4;
const WEEK: i64 = 7;

macro_rules! choices {
    ($($name:ident { $($value:ident = $text:literal),+ })+) => {$(
        #[derive(Clone, Copy, PartialEq, Eq, Debug, Serialize, Deserialize)]
        enum $name { $(#[serde(rename = $text)] $value),+ }
    )+};
}

choices! {
    Kind { Mac = "mac", Windows = "windows", Ios = "ios", Android = "android" }
    Picture { Under1 = "under1", To2 = "1to2", To5 = "2to5", Over5 = "over5" }
    Line { Home = "home", Internet = "internet", Both = "both" }
    Version { Newest = "newest", Before = "before", Older = "older", Unknown = "unknown" }
    Rougher { Never = "never", Some = "some", Most = "most" }
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Failed {
    no_answer: u8,
    line: u8,
    not_allowed: u8,
    no_picture: u8,
    pin: u8,
    version: u8,
    other: u8,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Computers {
    mac: bool,
    windows: bool,
}

/// Only what the app can tell.
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Used {
    #[serde(skip_serializing_if = "Option::is_none")]
    clipboard: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    files: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    second_display: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    key_mapping: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    dictation: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    zoom: Option<bool>,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Form {
    /// Of this form: 1.
    note: u8,
    /// The Monday it began, in UTC.
    week: String,
    kind: Kind,
    app: Version,
    opened: u8,
    worked: u8,
    lost: u8,
    failed: Failed,
    #[serde(skip_serializing_if = "Option::is_none")]
    picture: Option<Picture>,
    /// Connected, all sessions together.
    minutes: u16,
    days: u8,
    #[serde(skip_serializing_if = "Option::is_none")]
    line: Option<Line>,
    #[serde(skip_serializing_if = "Option::is_none")]
    rougher: Option<Rougher>,
    computers: Computers,
    used: Used,
    first_note: bool,
    first_in_block: bool,
}

/// One that has the right form. All that is left of it is what it adds to the sums.
pub struct Note {
    week: String,
    kind: Kind,
    adds: Vec<(String, u32)>,
}

impl Note {
    fn read(bytes: &[u8]) -> Option<Note> {
        let form: Form = serde_json::from_slice(bytes).ok()?;
        // One form only: serde also takes a list in place of an object, and null for what is left out.
        let mut value = serde_json::to_value(&form).ok()?;
        if serde_json::from_slice::<Value>(bytes).ok()? != value || !form.makes_sense() {
            return None;
        }
        let mut adds = vec![("notes".into(), 1)];
        let fields = value.as_object_mut()?;
        for not_counted in ["note", "week", "kind"] {
            fields.remove(not_counted);
        }
        for (why, many) in fields["failed"].as_object()? {
            adds.push((format!("failedDevices_{why}"), u32::from(*many != 0)));
        }
        adds.push(("lostDevices".into(), u32::from(form.lost != 0)));
        adds.push((format!("days_{}", form.days_group()), 1));
        if let Some(session) = form.session_group() {
            adds.push((format!("session_{session}"), 1));
        }
        parts("", fields, &mut adds);
        Some(Note {
            week: form.week,
            kind: form.kind,
            adds,
        })
    }
}

/// Each field by itself: a number as it is, and a choice, yes or no as one more of that kind.
fn parts(before: &str, fields: &Map<String, Value>, adds: &mut Vec<(String, u32)>) {
    for (name, value) in fields {
        let name = format!("{before}{name}");
        match value {
            Value::Object(inner) => parts(&format!("{name}_"), inner, adds),
            Value::String(choice) => adds.push((format!("{name}_{choice}"), 1)),
            Value::Bool(true) => adds.push((format!("{name}_yes"), 1)),
            Value::Bool(false) => adds.push((format!("{name}_no"), 1)),
            value => adds.push((name, value.as_u64().unwrap_or(0) as u32)),
        }
    }
}

impl Form {
    fn days_group(&self) -> &'static str {
        match self.days {
            0 => "0",
            1..=2 => "1to2",
            3..=5 => "3to5",
            _ => "6to7",
        }
    }

    /// The usual length of a session, in minutes.
    fn session_group(&self) -> Option<&'static str> {
        let usual = self.minutes.checked_div(self.worked.into())?;
        Some(match usual {
            0..5 => "under5",
            5..15 => "5to15",
            15..60 => "15to60",
            _ => "longer",
        })
    }

    fn makes_sense(&self) -> bool {
        let f = &self.failed;
        let failed = [
            f.no_answer,
            f.line,
            f.not_allowed,
            f.no_picture,
            f.pin,
            f.version,
            f.other,
        ];
        let failed: u32 = failed.into_iter().map(u32::from).sum();
        let used = &self.used;
        let used = [
            used.clipboard,
            used.files,
            used.second_display,
            used.key_mapping,
            used.dictation,
            used.zoom,
        ];
        let says_it_worked = self.picture.is_some()
            || self.line.is_some()
            || self.rougher.is_some()
            || self.computers.mac
            || self.computers.windows
            || used.contains(&Some(true));
        self.note == 1
            && self.opened <= MOST_OPENED
            && u32::from(self.worked) + failed <= u32::from(self.opened)
            && self.lost <= self.worked
            && self.minutes <= MOST_MINUTES
            && self.minutes.is_multiple_of(5)
            && (self.worked > 0 || self.minutes == 0)
            && self.days <= self.worked.min(7)
            && (self.worked == 0 || self.days > 0)
            && (self.worked > 0 || !says_it_worked)
            && (self.opened > 0 || !self.first_in_block)
    }
}

impl FromRequest<Arc<App>> for Note {
    type Rejection = Fail;
    async fn from_request(request: Request, app: &Arc<App>) -> Result<Self> {
        // Whoever says who they are is refused, so that no app ever does by mistake.
        if [AUTHORIZATION, COOKIE]
            .iter()
            .any(|name| request.headers().contains_key(name))
        {
            return Err(Fail::MALFORMED);
        }
        Note::read(&api::body(request, app).await?).ok_or(Fail::MALFORMED)
    }
}

pub async fn take(
    State(app): State<Arc<App>>,
    Extension(who): Extension<Who>,
    note: Note,
) -> Result<Json<Nothing>> {
    if note.week != date(wanted(now())) {
        return Err(Fail::MALFORMED);
    }
    app.note_limits.check(Rule::Note, who)?;
    app.notes.add(note, now())?;
    Ok(Json(Nothing {}))
}

/// Every sum there is, in the order of the files. `tiptop-notes` has the same list, and takes nothing else.
const SUMS: [&str; 63] = [
    "notes",
    "opened",
    "worked",
    "failed_noAnswer",
    "failed_line",
    "failed_notAllowed",
    "failed_noPicture",
    "failed_pin",
    "failed_version",
    "failed_other",
    "failedDevices_noAnswer",
    "failedDevices_line",
    "failedDevices_notAllowed",
    "failedDevices_noPicture",
    "failedDevices_pin",
    "failedDevices_version",
    "failedDevices_other",
    "lost",
    "lostDevices",
    "picture_under1",
    "picture_1to2",
    "picture_2to5",
    "picture_over5",
    "minutes",
    "session_under5",
    "session_5to15",
    "session_15to60",
    "session_longer",
    "days",
    "days_0",
    "days_1to2",
    "days_3to5",
    "days_6to7",
    "line_home",
    "line_internet",
    "line_both",
    "rougher_never",
    "rougher_some",
    "rougher_most",
    "computers_mac_yes",
    "computers_mac_no",
    "computers_windows_yes",
    "computers_windows_no",
    "app_newest",
    "app_before",
    "app_older",
    "app_unknown",
    "used_clipboard_yes",
    "used_clipboard_no",
    "used_files_yes",
    "used_files_no",
    "used_secondDisplay_yes",
    "used_secondDisplay_no",
    "used_keyMapping_yes",
    "used_keyMapping_no",
    "used_dictation_yes",
    "used_dictation_no",
    "used_zoom_yes",
    "used_zoom_no",
    "firstNote_yes",
    "firstNote_no",
    "firstInBlock_yes",
    "firstInBlock_no",
];
/// The first ones are also added up for each kind of device. Nothing else is ever put together with anything.
const BY_KIND: usize = 3;
/// The kinds, and when a week is finished those that are too few for a group of their own.
const GROUPS: [&str; 5] = ["mac", "windows", "ios", "android", "others"];
const OTHERS: usize = 4;

type Group = [u32; BY_KIND];

/// The sums of one week, and the day its Monday is, counted from 1970.
#[derive(Clone, PartialEq, Debug)]
struct Week {
    monday: i64,
    all: [u32; SUMS.len()],
    groups: [Group; GROUPS.len()],
}

impl Week {
    fn new(monday: i64) -> Self {
        Week {
            monday,
            all: [0; SUMS.len()],
            groups: [[0; BY_KIND]; GROUPS.len()],
        }
    }

    fn notes(&self) -> u32 {
        self.all[0]
    }

    fn add(&mut self, note: &Note) {
        for (name, much) in &note.adds {
            if let Some(place) = SUMS.iter().position(|sum| sum == name) {
                self.all[place] += much;
                if let Some(sum) = self.groups[note.kind as usize].get_mut(place) {
                    *sum += much;
                }
            }
        }
    }

    /// What may be kept of a week that is over. Its groups add up to all, so nobody can work out what a small one said.
    fn finished(mut self) -> Option<Self> {
        if self.notes() < ENOUGH {
            return None;
        }
        for kind in 0..OTHERS {
            if self.groups[kind][0] < ENOUGH_FOR_A_GROUP {
                self.join_others(kind);
            }
        }
        while (1..ENOUGH_FOR_A_GROUP).contains(&self.groups[OTHERS][0]) {
            let own = (0..OTHERS).filter(|kind| self.groups[*kind][0] > 0);
            let Some(smallest) = own.min_by_key(|kind| self.groups[*kind][0]) else {
                break;
            };
            self.join_others(smallest);
        }
        if self.groups.iter().filter(|group| group[0] > 0).count() < 2 {
            self.groups = [[0; BY_KIND]; GROUPS.len()];
        }
        Some(self)
    }

    fn join_others(&mut self, kind: usize) {
        let joins = std::mem::replace(&mut self.groups[kind], [0; BY_KIND]);
        for (sum, much) in self.groups[OTHERS].iter_mut().zip(joins) {
            *sum += much;
        }
    }

    /// One line of JSON, always in the same order. A group without notes isn't in it.
    fn line(&self) -> String {
        let part = |name: &str, sums: &[u32]| {
            let sums = SUMS.iter().zip(sums);
            let sums: Vec<String> = sums
                .map(|(name, sum)| format!(r#""{name}":{sum}"#))
                .collect();
            format!(r#","{name}":{{{}}}"#, sums.join(","))
        };
        let mut line = format!(r#"{{"week":"{}""#, date(self.monday)) + &part("all", &self.all);
        for (name, sums) in GROUPS
            .iter()
            .zip(&self.groups)
            .filter(|(_, sums)| sums[0] > 0)
        {
            line += &part(name, sums);
        }
        line + "}\n"
    }

    /// Only what `line` writes.
    fn read(line: &str) -> Option<Self> {
        let value: Value = serde_json::from_str(line).ok()?;
        let fill = |from: &Value, sums: &mut [u32]| {
            for (name, sum) in SUMS.iter().zip(sums) {
                *sum = from.get(name)?.as_u64()?.try_into().ok()?;
            }
            Some(())
        };
        let mut week = Week::new(day(value["week"].as_str()?)?);
        fill(&value["all"], &mut week.all)?;
        for (name, sums) in GROUPS.iter().zip(&mut week.groups) {
            if let Some(found) = value.get(name) {
                fill(found, sums)?;
            }
        }
        (week.line().trim_end() == line.trim_end()).then_some(week)
    }
}

/// The sums of the week that notes come in for, and the last ones that are finished.
pub struct Notes {
    /// The sums so far, after every fifth note. Never in a copy of the database: see `tiptop-restore` and `tiptop-update`.
    running: PathBuf,
    /// For the night job.
    weeks: PathBuf,
    now: Mutex<Now>,
}

struct Now {
    week: Option<Week>,
    /// A day, and how many notes it brought.
    day: (i64, u32),
}

impl Notes {
    /// Beside the database. When the entrance is closed, the week that was running goes: it would never be a whole one.
    pub fn open(database: &Path, is_open: bool, now: i64) -> Self {
        let notes = Notes {
            running: database.with_extension("note.json"),
            weeks: database.with_extension("note-weeks.json"),
            now: Mutex::new(Now {
                week: None,
                day: (0, 0),
            }),
        };
        // Half written, when the power went.
        for file in [&notes.running, &notes.weeks] {
            if let Err(error) = gone(&file.with_extension("new")) {
                tracing::error!(%error, "can't delete half written sums");
            }
        }
        if is_open {
            let text = fs::read_to_string(&notes.running).unwrap_or_default();
            notes.lock().week = Week::read(&text);
        } else if let Err(error) = gone(&notes.running) {
            tracing::error!(%error, "can't delete the sums of the running week");
        }
        notes.tidy(now);
        notes
    }

    fn lock(&self) -> MutexGuard<'_, Now> {
        self.now.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn add(&self, note: Note, now: i64) -> Result<()> {
        let mut state = self.lock();
        self.tidy_up(&mut state, now);
        let today = now.div_euclid(DAY);
        if state.day.0 != today {
            state.day = (today, 0);
        }
        if state.day.1 >= MOST_IN_A_DAY {
            return Err(Fail::BUSY);
        }
        let wanted = wanted(now);
        let week = state.week.get_or_insert_with(|| Week::new(wanted));
        // The week can have turned over since it was compared, or the last one couldn't be put away yet.
        if week.monday != wanted || note.week != date(wanted) {
            return Err(Fail::BUSY);
        }
        week.add(&note);
        if week.notes().is_multiple_of(ENOUGH)
            && let Err(error) = replace(&self.running, &week.line())
        {
            tracing::error!(%error, "can't write the sums of the running week");
        }
        state.day.1 += 1;
        Ok(())
    }

    /// Finishes the week that takes no more notes. Once a minute, so that it happens without any.
    pub fn tidy(&self, now: i64) {
        self.tidy_up(&mut self.lock(), now);
    }

    fn tidy_up(&self, state: &mut Now, now: i64) {
        let Some(over) = state.week.take_if(|week| week.monday < wanted(now)) else {
            return;
        };
        if let Err(error) = self.finish(&over, now) {
            tracing::error!(%error, "can't write the sums of the week that is over");
            state.week = Some(over); // Again in a minute.
        }
    }

    fn finish(&self, over: &Week, now: i64) -> io::Result<()> {
        let text = fs::read_to_string(&self.weeks).unwrap_or_default();
        let mut weeks: Vec<Week> = text.lines().filter_map(Week::read).collect();
        let oldest = wanted(now) - WEEKS_KEPT * WEEK;
        // The same week is there already if the program ended between these two steps.
        weeks.retain(|week| week.monday >= oldest && week.monday != over.monday);
        weeks.extend(over.clone().finished());
        replace(
            &self.weeks,
            &weeks.iter().map(Week::line).collect::<String>(),
        )?;
        gone(&self.running)
    }
}

/// Never half a file, also when the power goes.
fn replace(file: &Path, text: &str) -> io::Result<()> {
    let new = file.with_extension("new");
    let mut options = fs::OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    let mut writing = options.open(&new)?;
    writing.write_all(text.as_bytes())?;
    writing.sync_all()?;
    fs::rename(&new, file)
}

fn gone(file: &Path) -> io::Result<()> {
    match fs::remove_file(file) {
        Err(error) if error.kind() != io::ErrorKind::NotFound => Err(error),
        _ => Ok(()),
    }
}

// MARK: Days, counted from 1970

const DAY: i64 = 24 * 60 * 60 * 1000;

/// The Monday of the week that notes come in for: the last whole one, in UTC.
fn wanted(now: i64) -> i64 {
    let today = now.div_euclid(DAY);
    // 1 January 1970 was a Thursday.
    today - (today + 3).rem_euclid(WEEK) - WEEK
}

/// As 2027-01-04. From "chrono-Compatible Low-Level Date Algorithms": years that begin in March, in groups of 400.
fn date(day: i64) -> String {
    let day = day + 719_468;
    let (era, day) = (day.div_euclid(146_097), day.rem_euclid(146_097));
    let year = (day - day / 1460 + day / 36_524 - day / 146_096) / 365;
    let day = day - (365 * year + year / 4 - year / 100);
    let month = (5 * day + 2) / 153;
    let day = day - (153 * month + 2) / 5 + 1;
    let month = if month < 10 { month + 3 } else { month - 9 };
    let year = year + era * 400 + i64::from(month <= 2);
    format!("{year:04}-{month:02}-{day:02}")
}

/// The other way, only for what `date` writes.
fn day(text: &str) -> Option<i64> {
    let mut parts = text.split('-').map(|part| part.parse::<i64>().ok());
    let (year, month, day) = (parts.next()??, parts.next()??, parts.next()??);
    if !(1970..3000).contains(&year) || !(1..=12).contains(&month) || !(1..=31).contains(&day) {
        return None;
    }
    let year = if month <= 2 { year - 1 } else { year };
    let (era, in_era) = (year.div_euclid(400), year.rem_euclid(400));
    let in_year = (153 * ((month + 9) % 12) + 2) / 5 + day - 1;
    let found = era * 146_097 + in_era * 365 + in_era / 4 - in_era / 100 + in_year - 719_468;
    (date(found) == text).then_some(found)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use std::collections::BTreeSet;

    /// In milliseconds.
    fn at(date: &str) -> i64 {
        day(date).unwrap() * DAY
    }

    fn full() -> Value {
        json!({"note": 1, "week": "2027-01-04", "kind": "ios", "app": "newest", "opened": 9, "worked": 7, "lost": 1,
            "failed": {"noAnswer": 1, "line": 0, "notAllowed": 0, "noPicture": 0, "pin": 1, "version": 0, "other": 0},
            "picture": "1to2", "minutes": 85, "days": 4, "line": "home", "rougher": "never", "computers": {"mac": true, "windows": false},
            "used": {"clipboard": true, "files": false, "secondDisplay": false, "keyMapping": false, "dictation": false, "zoom": true},
            "firstNote": false, "firstInBlock": true})
    }

    fn note(kind: &str, change: impl FnOnce(&mut Value)) -> Note {
        let mut value = full();
        value["kind"] = kind.into();
        change(&mut value);
        Note::read(value.to_string().as_bytes()).unwrap()
    }

    /// A folder of its own, deleted at the end.
    struct Folder(PathBuf);
    impl Folder {
        fn new(name: &str) -> Self {
            let path =
                std::env::temp_dir().join(format!("tiptop-note-{}-{name}", std::process::id()));
            let _ = fs::remove_dir_all(&path);
            fs::create_dir(&path).unwrap();
            Folder(path)
        }
        fn open(&self, now: i64) -> Notes {
            Notes::open(&self.0.join("tiptop.db"), true, now)
        }
        fn running(&self) -> Option<String> {
            fs::read_to_string(self.0.join("tiptop.note.json")).ok()
        }
        fn weeks(&self) -> Vec<Value> {
            let text =
                fs::read_to_string(self.0.join("tiptop.note-weeks.json")).unwrap_or_default();
            text.lines()
                .map(|line| serde_json::from_str(line).unwrap())
                .collect()
        }
    }
    impl Drop for Folder {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    /// The same examples that the apps are tested with.
    #[test]
    fn takes_and_refuses_what_the_protocol_says() {
        let file = include_str!("../../packages/protocol/vectors/note-v1.json");
        let file: Value = serde_json::from_str(file).unwrap();
        for good in file["taken"].as_array().unwrap() {
            let text = good["note"].as_str().unwrap();
            assert!(text.len() <= LARGEST);
            assert!(Note::read(text.as_bytes()).is_some(), "{}", good["what"]);
        }
        for bad in file["refused"].as_array().unwrap() {
            assert!(
                Note::read(bad["note"].as_str().unwrap().as_bytes()).is_none(),
                "{}",
                bad["what"]
            );
        }
        for when in file["weeks"].as_array().unwrap() {
            assert_eq!(
                date(wanted(when["at"].as_i64().unwrap() * 1000)),
                when["week"],
                "{}",
                when["what"]
            );
        }
    }

    #[test]
    fn every_field_is_counted_by_itself_and_in_one_place() {
        let mut found = BTreeSet::from(["notes".to_owned()]);
        let mut count = |value: &Value| {
            let note = Note::read(value.to_string().as_bytes()).unwrap();
            found.extend(note.adds.iter().map(|(name, _)| name.clone()));
        };
        count(&full());
        for (field, choices) in [
            ("app", &["newest", "before", "older", "unknown"][..]),
            ("picture", &["under1", "1to2", "2to5", "over5"]),
            ("line", &["home", "internet", "both"]),
            ("rougher", &["never", "some", "most"]),
        ] {
            for choice in choices {
                let mut value = full();
                value[field] = (*choice).into();
                count(&value);
            }
        }
        for (minutes, days) in [(0, 1), (105, 2), (420, 3), (3000, 7)] {
            let mut value = full();
            value["minutes"] = minutes.into();
            value["days"] = days.into();
            count(&value);
        }
        for yes in [true, false] {
            let mut value = full();
            value["firstNote"] = yes.into();
            value["firstInBlock"] = yes.into();
            value["computers"] = json!({"mac": yes, "windows": yes});
            for name in [
                "clipboard",
                "files",
                "secondDisplay",
                "keyMapping",
                "dictation",
                "zoom",
            ] {
                value["used"][name] = yes.into();
            }
            count(&value);
        }
        count(
            &json!({"note": 1, "week": "2027-01-04", "kind": "mac", "app": "older", "opened": 0, "worked": 0, "lost": 0,
            "failed": full()["failed"].as_object().unwrap().keys().map(|key| (key.clone(), 0.into())).collect::<Map<_, _>>(),
             "minutes": 0, "days": 0, "computers": {"mac": false, "windows": false}, "used": {}, "firstNote": true, "firstInBlock": false}),
        );
        assert_eq!(found, SUMS.iter().map(|sum| (*sum).to_owned()).collect());
    }

    #[test]
    fn the_night_job_knows_the_same_sums() {
        let script = fs::read_to_string("deploy/tiptop-notes").unwrap();
        let list = script
            .split_once("\nsums='")
            .unwrap()
            .1
            .split_once('\'')
            .unwrap()
            .0;
        assert_eq!(list.split_whitespace().collect::<Vec<_>>(), SUMS);
        assert!(script.contains(&format!("of_a_group=$(form {BY_KIND})\n")));
        assert!(script.contains(&format!(
            "few={ENOUGH} few_for_a_group={ENOUGH_FOR_A_GROUP}\n"
        )));
    }

    #[test]
    fn sums_go_to_the_disk_after_every_fifth_note_and_a_restart_goes_on_from_there() {
        let (folder, now) = (Folder::new("fifth"), at("2027-01-12"));
        let notes = folder.open(now);
        for many in 1..=9 {
            notes.add(note("ios", |_| {}), now).unwrap();
            let on_disk = folder
                .running()
                .map(|line| Week::read(&line).unwrap().notes());
            assert_eq!(on_disk, (many >= 5).then_some(5), "after {many}");
        }
        drop(notes);
        let notes = folder.open(now);
        for _ in 0..5 {
            notes.add(note("mac", |_| {}), now).unwrap();
        }
        let line = folder.running().unwrap();
        let sums: Value = serde_json::from_str(&line).unwrap();
        assert_eq!(sums["all"]["notes"], 10);
        assert_eq!(
            (&sums["ios"]["notes"], &sums["mac"]["opened"]),
            (&json!(5), &json!(45))
        );
        assert_eq!(
            (&sums["all"]["failed_pin"], &sums["all"]["picture_1to2"]),
            (&json!(10), &json!(10))
        );
        // Nothing finished while it runs.
        assert!(folder.weeks().is_empty());
        assert_eq!(fs::read_dir(&folder.0).unwrap().count(), 1);
    }

    #[test]
    fn a_week_is_finished_when_it_takes_no_more_notes() {
        let (folder, last) = (Folder::new("finished"), at("2027-01-18") - 1);
        let notes = folder.open(last);
        for _ in 0..6 {
            notes.add(note("ios", |_| {}), last).unwrap();
        }
        notes.tidy(last);
        assert!(folder.weeks().is_empty());
        assert_eq!(notes.add(note("ios", |_| {}), last + 1), Err(Fail::BUSY));
        let weeks = folder.weeks();
        assert_eq!(weeks.len(), 1);
        assert_eq!(
            (&weeks[0]["week"], &weeks[0]["all"]["notes"]),
            (&json!("2027-01-04"), &json!(6))
        );
        assert_eq!(folder.running(), None);
        // Also if nobody was there when it ended.
        for _ in 0..5 {
            notes
                .add(
                    note("mac", |note| note["week"] = "2027-01-11".into()),
                    last + 1,
                )
                .unwrap();
        }
        drop(notes);
        drop(folder.open(at("2027-02-15")));
        assert_eq!(
            folder.weeks().len(),
            1,
            "the one from 4 January is too old now"
        );
        assert_eq!(folder.weeks()[0]["week"], "2027-01-11");
        assert_eq!(folder.running(), None);
    }

    /// The rules and the examples that security wrote.
    #[test]
    fn small_kinds_are_joined_until_nothing_can_be_told_from_the_rest() {
        let kept = |many: [u32; 4]| {
            let mut week = Week::new(0);
            for (kind, many) in GROUPS.iter().zip(many) {
                (0..many).for_each(|_| week.add(&note(kind, |_| {})));
            }
            week.finished().map(|week| {
                let groups = || week.groups.iter().filter(|group| group[0] > 0);
                for place in (0..BY_KIND).filter(|_| groups().count() > 0) {
                    let sum: u32 = groups().map(|group| group[place]).sum();
                    assert_eq!(sum, week.all[place], "{}", SUMS[place]);
                }
                week.groups.map(|group| group[0])
            })
        };
        let nothing = Some([0; 5]);
        assert_eq!(kept([1, 1, 1, 1]), None);
        assert_eq!(kept([0, 0, 0, 5]), nothing);
        assert_eq!(kept([10, 10, 10, 1]), Some([0, 10, 10, 0, 11]));
        assert_eq!(kept([30, 9, 0, 0]), nothing);
        assert_eq!(kept([30, 0, 0, 0]), nothing);
        assert_eq!(kept([10, 5, 5, 0]), Some([10, 0, 0, 0, 10]));
        assert_eq!(kept([12, 12, 0, 0]), Some([12, 12, 0, 0, 0]));
        assert_eq!(kept([40, 3, 11, 12]), Some([40, 0, 0, 12, 14]));
        assert_eq!(kept([9, 9, 9, 9]), nothing);
    }

    #[test]
    fn minutes_days_and_reasons_are_added_up_as_the_dashboard_needs_them() {
        let note = note("ios", |note| {
            note["opened"] = 10.into();
            note["failed"]["pin"] = 2.into();
        });
        // Seven sessions in 85 minutes are about 12 each.
        for (name, much) in [
            ("minutes", 85),
            ("days", 4),
            ("days_3to5", 1),
            ("session_5to15", 1),
            ("worked", 7),
            ("failed_pin", 2),
            ("failedDevices_pin", 1),
            ("failed_line", 0),
            ("failedDevices_line", 0),
            ("lost", 1),
            ("lostDevices", 1),
        ] {
            assert_eq!(
                note.adds
                    .iter()
                    .filter(|add| add.0 == name)
                    .map(|add| add.1)
                    .collect::<Vec<_>>(),
                [much],
                "{name}"
            );
        }
    }

    #[test]
    fn a_day_takes_only_so_many() {
        let (folder, now) = (Folder::new("day"), at("2027-01-12"));
        let notes = folder.open(now);
        notes.lock().day = (now / DAY, MOST_IN_A_DAY - 1);
        assert_eq!(notes.add(note("ios", |_| {}), now), Ok(()));
        assert_eq!(notes.add(note("ios", |_| {}), now), Err(Fail::BUSY));
        assert_eq!(notes.add(note("ios", |_| {}), now + DAY), Ok(()));
    }

    #[test]
    fn a_damaged_file_begins_anew_and_closing_the_entrance_deletes_the_running_week() {
        let (folder, now) = (Folder::new("damaged"), at("2027-01-12"));
        let database = folder.0.join("tiptop.db");
        let mut week = Week::new(wanted(now));
        (0..5).for_each(|_| week.add(&note("ios", |_| {})));
        let line = week.line();
        assert_eq!(Week::read(&line), Some(week));
        for damaged in [
            "",
            "{}",
            &line[..line.len() / 2],
            &line.replace("\"opened\":45", "\"opened\":-1"),
            &line.replace("01-04", "01-32"),
        ] {
            fs::write(folder.0.join("tiptop.note.json"), damaged).unwrap();
            assert_eq!(folder.open(now).lock().week, None, "{damaged}");
        }
        fs::write(folder.0.join("tiptop.note.json"), &line).unwrap();
        fs::write(folder.0.join("tiptop.note-weeks.json"), &line).unwrap();
        fs::write(folder.0.join("tiptop.note.new"), "half").unwrap();
        fs::write(folder.0.join("tiptop.note-weeks.new"), "half").unwrap();
        Notes::open(&database, false, now);
        assert_eq!((folder.running(), folder.weeks().len()), (None, 1));
        assert_eq!(fs::read_dir(&folder.0).unwrap().count(), 1);
    }

    #[test]
    fn days_are_right() {
        for (text, number) in [
            ("1970-01-01", 0),
            ("2000-02-29", 11_016),
            ("2027-01-04", 20_822),
            ("2028-12-31", 21_549),
        ] {
            assert_eq!((date(number).as_str(), day(text)), (text, Some(number)));
        }
        for number in 0..60_000 {
            assert_eq!(day(&date(number)), Some(number));
        }
        for wrong in [
            "",
            "2027",
            "2027-02-29",
            "2027-1-4",
            "2027-13-01",
            "2027-01-04-01",
            "+2027-01-04",
        ] {
            assert_eq!(day(wrong), None, "{wrong}");
        }
    }
}
