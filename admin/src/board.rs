//! Versions, tests and whether everything answers: only what is public anyway. Each value is taken by name, so nothing else can get onto the page.
//! It only looks. Nothing here can release, stop or change anything.
use crate::{
    App,
    fail::{Fail, Result},
    secret::Cookie,
    store::{self, now},
};
use axum::{Json, extract::State, http::HeaderMap};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    time::{Duration, Instant},
};

/// GitHub answers 60 questions an hour without a login, and the whole machine shares them. A look asks it two, so 24 at most.
const LOOK_AGAIN: Duration = Duration::from_secs(5 * 60);
const LARGEST_ANSWER: u64 = 4 * 1024 * 1024;
const REPO: &str = "BiskremMuhammad/tiptop-remote";
const SIGNER: &str = "tiptop-signer-biskremer[bot]";

/// Where it looks. Fixed: only a test has others.
#[derive(Clone)]
pub struct Places {
    pub everybody: String,
    pub testers: String,
    pub new: String,
    pub runs: String,
    pub signer: String,
    pub server: String,
    pub website: String,
}

impl Default for Places {
    fn default() -> Self {
        let github = "https://api.github.com/repos/BiskremMuhammad";
        Places {
            everybody: "https://updates.tiptop.biskremer.com/mac.xml".into(),
            testers: "https://updates.tiptop.biskremer.com/early.xml".into(),
            new: format!("https://raw.githubusercontent.com/{REPO}/main/WHATS_NEW.md"),
            runs: format!("{github}/tiptop-remote/actions/runs?per_page=50"),
            signer: format!("{github}/tiptop-updates/issues/1"),
            server: "https://api.tiptop.biskremer.com/v1/health".into(),
            website: "https://tiptop.biskremer.com/".into(),
        }
    }
}

/// What the page gets. What can't be had stays as it was, and its name is in `missing`.
#[derive(Clone, Default, Serialize)]
struct Seen {
    /// When the last look ended. None before the first one.
    at: Option<i64>,
    missing: Vec<&'static str>,
    everybody: Option<Version>,
    testers: Option<Version>,
    new: Vec<News>,
    runs: Vec<Run>,
    signer: Option<Signer>,
    server: Option<Server>,
    website: Option<bool>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
struct Version {
    name: String,
    build: u32,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
struct News {
    version: String,
    groups: Vec<Group>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
struct Group {
    name: String,
    points: Vec<String>,
}

#[derive(Clone, Serialize)]
struct Run {
    id: u64,
    kind: &'static str,
    title: String,
    merged: bool,
    status: String,
    result: Option<String>,
    start: String,
    end: String,
}

#[derive(Clone, Serialize)]
struct Signer {
    time: String,
    stopped: bool,
}

#[derive(Clone, Serialize)]
struct Server {
    works: bool,
    build: String,
    ms: u64,
}

pub struct Board {
    places: Places,
    http: ureq::Agent,
    seen: Mutex<Seen>,
    /// When the last look began.
    began: Mutex<Option<Instant>>,
}

fn open<T>(one: &Mutex<T>) -> MutexGuard<'_, T> {
    one.lock().unwrap_or_else(PoisonError::into_inner)
}

impl Board {
    pub fn new(places: Places) -> Self {
        let http = ureq::Agent::config_builder()
            .https_only(places.runs.starts_with("https://"))
            .max_redirects(0)
            .timeout_global(Some(Duration::from_secs(10)))
            .user_agent("status-page")
            .build()
            .new_agent();
        Board {
            places,
            http,
            seen: Mutex::default(),
            began: Mutex::default(),
        }
    }

    /// Whether it is time. Whoever gets a yes has to look.
    fn is_due(&self) -> bool {
        let mut began = open(&self.began);
        let is_due = began.is_none_or(|began| began.elapsed() >= LOOK_AGAIN);
        if is_due {
            *began = Some(Instant::now());
        }
        is_due
    }

    async fn get(&self, address: &str) -> Result<String, String> {
        let (http, address) = (self.http.clone(), address.to_owned());
        let get = move || {
            let mut answer = http
                .get(&address)
                .call()
                .map_err(|error| error.to_string())?;
            if answer.status() != 200 {
                return Err(format!("status {}", answer.status()));
            }
            let body = answer.body_mut().with_config().limit(LARGEST_ANSWER);
            body.read_to_string().map_err(|error| error.to_string())
        };
        tokio::task::spawn_blocking(get)
            .await
            .map_err(|error| error.to_string())?
    }

    async fn read<T>(
        &self,
        what: &'static str,
        address: &str,
        read: fn(&str) -> Option<T>,
    ) -> Result<T, &'static str> {
        let answer = self.get(address).await;
        answer
            .and_then(|text| read(&text).ok_or("not as expected".into()))
            .map_err(|error| {
                tracing::warn!(what, error, "can't look");
                what
            })
    }

    async fn look(&self) {
        let places = &self.places;
        let server = async {
            let began = Instant::now();
            let answer = self.get(&places.server).await;
            let build = answer.ok().and_then(|text| build(&text));
            Server {
                works: build.is_some(),
                build: build.unwrap_or_default(),
                ms: began.elapsed().as_millis() as u64,
            }
        };
        let (everybody, testers, new, runs, signer, server, website) = tokio::join!(
            self.read("everybody", &places.everybody, version),
            self.read("testers", &places.testers, version),
            self.read("new", &places.new, news),
            self.read("runs", &places.runs, runs),
            self.read("signer", &places.signer, signer),
            server,
            self.get(&places.website),
        );
        let mut seen = open(&self.seen);
        let mut missing = vec![];
        keep(&mut seen.everybody, everybody.map(Some), &mut missing);
        keep(&mut seen.testers, testers.map(Some), &mut missing);
        keep(&mut seen.new, new, &mut missing);
        keep(&mut seen.runs, runs, &mut missing);
        keep(&mut seen.signer, signer.map(Some), &mut missing);
        seen.server = Some(server);
        seen.website = Some(website.is_ok());
        seen.missing = missing;
        seen.at = Some(now());
    }
}

fn keep<T>(old: &mut T, new: Result<T, &'static str>, missing: &mut Vec<&'static str>) {
    match new {
        Ok(new) => *old = new,
        Err(what) => missing.push(what),
    }
}

/// Everybody who is signed in may see it. Asking for it doesn't count as using the page, so it doesn't keep a session alive.
pub async fn board(State(app): State<Arc<App>>, headers: HeaderMap) -> Result<Json<Value>> {
    let cookie = Cookie::Session.read(&headers).ok_or(Fail::OUT)?;
    app.store
        .with(|db| store::is_session(db, &cookie))?
        .then_some(())
        .ok_or(Fail::OUT)?;
    if app.board.is_due() {
        let app = app.clone();
        tokio::spawn(async move { app.board.look().await });
    }
    Ok(Json(json!(*open(&app.board.seen))))
}

fn short(text: &str, most: usize) -> String {
    text.trim().chars().take(most).collect()
}

/// The newest one in a list for the Mac. This only shows it: a Mac itself checks the signature.
fn version(list: &str) -> Option<Version> {
    let value = |name: &str| {
        let (_, rest) = list.split_once(&format!("<sparkle:{name}>"))?;
        Some(rest.split_once('<')?.0.trim())
    };
    let name = value("shortVersionString")?;
    let is_name = name.len() <= 20 && name.bytes().all(|b| b.is_ascii_digit() || b == b'.');
    Some(Version {
        name: is_name.then(|| name.to_owned())?,
        build: value("version")?.parse().ok()?,
    })
}

fn news(text: &str) -> Option<Vec<News>> {
    let first_line = |part: &str| short(part.lines().next().unwrap_or_default(), 60);
    let group = |part: &str| Group {
        name: first_line(part),
        points: part
            .lines()
            .filter_map(|line| line.strip_prefix("- "))
            .map(|point| short(point, 200))
            .collect(),
    };
    let all: Vec<_> = text
        .split("\n## ")
        .skip(1)
        .take(6)
        .map(|part| News {
            version: first_line(part),
            groups: part.split("\n### ").skip(1).map(group).collect(),
        })
        .collect();
    (!all.is_empty()).then_some(all)
}

fn runs(text: &str) -> Option<Vec<Run>> {
    #[derive(Deserialize)]
    struct Page {
        workflow_runs: Vec<Raw>,
    }
    #[derive(Deserialize)]
    struct Raw {
        id: u64,
        name: Option<String>,
        event: String,
        display_title: String,
        status: Option<String>,
        conclusion: Option<String>,
        run_started_at: String,
        updated_at: String,
        head_commit: Option<Commit>,
        head_repository: Option<Repository>,
    }
    #[derive(Deserialize)]
    struct Commit {
        message: String,
    }
    #[derive(Deserialize)]
    struct Repository {
        full_name: String,
    }
    let page: Page = serde_json::from_str(text).ok()?;
    let ours = page.workflow_runs.into_iter().filter_map(|run| {
        // A stranger's copy of the repository doesn't get its words onto this page.
        if run.head_repository?.full_name != REPO {
            return None;
        }
        let kind = ["CI", "Windows", "Release"]
            .into_iter()
            .find(|kind| run.name.as_deref() == Some(kind))?;
        // A merge's own title only says "Merge pull request". What it was stands at the end.
        let title = match &run.head_commit {
            Some(commit) if run.display_title.starts_with("Merge pull") => {
                let last = commit.message.rsplit("\n\n").next().unwrap_or_default();
                last.lines().next().unwrap_or_default().to_owned()
            }
            _ => run.display_title,
        };
        Some(Run {
            id: run.id,
            kind,
            title: short(&title, 110),
            merged: run.event == "push",
            status: short(&run.status.unwrap_or_default(), 20),
            result: run.conclusion.map(|result| short(&result, 20)),
            start: short(&run.run_started_at, 30),
            end: short(&run.updated_at, 30),
        })
    });
    Some(ours.collect())
}

/// The signer's sign of life. Which stop it is stays with the signer: the page needs only whether there is one.
fn signer(text: &str) -> Option<Signer> {
    #[derive(Deserialize)]
    struct Issue {
        user: Writer,
        body: String,
    }
    #[derive(Deserialize)]
    struct Writer {
        login: String,
    }
    #[derive(Deserialize)]
    struct Life {
        time: String,
        stops: Vec<String>,
        lifted: Vec<String>,
    }
    let issue: Issue = serde_json::from_str(text).ok()?;
    let life: Life = serde_json::from_str(&issue.body).ok()?;
    (issue.user.login == SIGNER).then(|| Signer {
        time: short(&life.time, 30),
        stopped: life.stops.iter().any(|stop| !life.lifted.contains(stop)),
    })
}

fn build(text: &str) -> Option<String> {
    let health: Value = serde_json::from_str(text).ok()?;
    let build = health["build"].as_str()?;
    build
        .bytes()
        .all(|byte| byte.is_ascii_alphanumeric())
        .then(|| short(build, 40))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_list_gives_its_newest_version_or_nothing() {
        let list = |name: &str, build: &str| {
            format!(
                "<item><sparkle:criticalUpdate sparkle:version=\"1\"></sparkle:criticalUpdate><sparkle:version>{build}</sparkle:version>\
                <sparkle:shortVersionString>{name}</sparkle:shortVersionString></item><item><sparkle:version>1</sparkle:version></item>"
            )
        };
        let good = version(&list("1.26.1229", "1303")).unwrap();
        assert_eq!((&*good.name, good.build), ("1.26.1229", 1303));
        assert_eq!(version(&list("new!", "1303")), None);
        assert_eq!(version(&list("1.2", "x")), None);
        assert_eq!(version("<rss></rss>"), None);
    }

    #[test]
    fn the_real_text_can_be_read() {
        let all = news(include_str!("../../WHATS_NEW.md")).unwrap();
        assert!(all[0].version.starts_with("1."));
        assert!(all[0].groups.iter().all(|group| !group.points.is_empty()));
        assert_eq!(news("Not found"), None);
    }

    #[test]
    fn only_the_signers_own_word_counts() {
        let says = |who: &str, stops: &str, lifted: &str| {
            let body = format!(
                r#"{{"time":"2026-12-31T13:00:19Z","stops":[{stops}],"lifted":[{lifted}]}}"#
            );
            signer(&json!({ "user": { "login": who }, "body": body }).to_string())
                .map(|one| one.stopped)
        };
        assert_eq!(says(SIGNER, r#""a#1""#, ""), Some(true));
        assert_eq!(says(SIGNER, r#""a#1""#, r#""a#1""#), Some(false));
        assert_eq!(says("somebody", "", ""), None);
    }
}
