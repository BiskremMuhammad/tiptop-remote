//! Versions, tests and whether everything answers: only what is public anyway. Each value is taken by name, so nothing else can get onto the page.
//! It only looks. Nothing here can release, stop or change anything.
use crate::{
    App,
    fail::{Fail, Result},
    job::Platform,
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
/// After a new release it asks what went where, up to seven more. When that fails, it tries again after an hour.
const LOOK_AGAIN: Duration = Duration::from_secs(5 * 60);
const ASK_STORES_AGAIN: Duration = Duration::from_secs(60 * 60);
const LARGEST_ANSWER: u64 = 4 * 1024 * 1024;
/// How `get` says that there is no such file.
const NOT_THERE: &str = "status 404";
pub const REPO: &str = "BiskremMuhammad/tiptop-remote";
pub const SIGNER: &str = "tiptop-signer-biskremer[bot]";

/// Where it looks. Fixed: only a test has others.
#[derive(Clone)]
pub struct Places {
    pub everybody: String,
    /// What everybody gets on Windows, in our own form. None: nothing for Windows is released from here.
    pub windows: Option<String>,
    pub testers: String,
    pub new: String,
    pub runs: String,
    /// The runs that shipped, the newest first.
    pub releases: String,
    /// What a run or a commit is asked at, with its number behind it.
    pub run: String,
    pub commit: String,
    pub text: String,
    pub signer: String,
    /// For `insights`: more of the runs that shipped, what the signer published, and the releases that everybody loads.
    pub ships: String,
    pub macs: String,
    pub downloads: String,
    pub server: String,
    pub website: String,
    /// The hashes that decide which Macs get test versions.
    pub list: String,
}

impl Default for Places {
    fn default() -> Self {
        let github = "https://api.github.com/repos/BiskremMuhammad";
        Places {
            everybody: "https://updates.tiptop.biskremer.com/mac.xml".into(),
            windows: Some("https://updates.tiptop.biskremer.com/windows.txt".into()),
            testers: "https://updates.tiptop.biskremer.com/early.xml".into(),
            new: format!("https://raw.githubusercontent.com/{REPO}/main/WHATS_NEW.md"),
            runs: format!("{github}/tiptop-remote/actions/runs?per_page=50"),
            releases: format!(
                "{github}/tiptop-remote/actions/workflows/release.yml/runs?branch=main&event=push&status=completed&per_page=4"
            ),
            run: format!("{github}/tiptop-remote/actions/runs"),
            commit: format!("{github}/tiptop-remote/commits?per_page=1&sha="),
            text: format!("https://raw.githubusercontent.com/{REPO}"),
            signer: format!(
                "{github}/tiptop-updates/issues?creator=tiptop-signer-biskremer%5Bbot%5D&state=all&sort=updated&per_page=20"
            ),
            ships: format!(
                "{github}/tiptop-remote/actions/workflows/release.yml/runs?branch=main&event=push&status=completed&per_page=10"
            ),
            macs: format!("{github}/tiptop-updates/releases?per_page=30"),
            downloads: format!("{github}/tiptop-remote/releases?per_page=30"),
            server: "https://api.tiptop.biskremer.com/v1/health".into(),
            website: "https://tiptop.biskremer.com/".into(),
            list: "https://tiptop.biskremer.com/testers.json".into(),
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
    /// What our own release handed to the stores' testers. None in it: none of the last ones.
    stores: Option<Stores>,
    new: Vec<News>,
    runs: Vec<Run>,
    signer: Option<Signer>,
    server: Option<Server>,
    website: Option<bool>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Version {
    pub name: String,
    pub build: u32,
    /// As the list says it. Only the page reads it.
    pub made: Option<String>,
}

#[derive(Clone, Default, Serialize)]
struct Stores {
    iphone: Option<Sent>,
    android: Option<Sent>,
    runs: Vec<Shipped>,
}

/// GitHub calls a run failed when one of three tries never got a Mac. What counts is which apps didn't go out.
#[derive(Clone, Debug, PartialEq, Serialize)]
struct Shipped {
    id: u64,
    missing: Vec<&'static str>,
}

/// One version that a release run handed to a store for the testers.
#[derive(Clone, Serialize)]
struct Sent {
    /// As in WHATS_NEW.md, so a second one of the same day is "1.26.1231 (2)".
    version: String,
    build: u32,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct News {
    pub version: String,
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
    /// The newest build that it asked the owner about. It waits as long as no build as new as that is out.
    asked: Option<Version>,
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
    /// The finished release runs that "stores" already knows.
    known: Mutex<Vec<Finished>>,
    /// When asking for them failed.
    failed: Mutex<Option<Instant>>,
}

/// A finished run: its number, and when it ended. Started again, it ends again.
type Finished = (u64, String);

fn open<T>(one: &Mutex<T>) -> MutexGuard<'_, T> {
    one.lock().unwrap_or_else(PoisonError::into_inner)
}

impl Board {
    pub fn new(places: Places) -> Self {
        let http = ureq::Agent::config_builder()
            .https_only(
                [&places.runs, &places.list]
                    .iter()
                    .all(|one| one.starts_with("https://")),
            )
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
            known: Mutex::default(),
            failed: Mutex::default(),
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

    pub async fn get(&self, address: &str) -> Result<String, String> {
        Ok(self.get_all(address).await?.0)
    }

    pub async fn testers_online(&self) -> Result<String, String> {
        self.get(&self.places.list).await
    }

    /// What everybody gets, asked anew. None in it: nobody gets anything yet.
    pub async fn everybody(&self, of: Platform) -> Option<Option<Version>> {
        let answer = self.get(self.list_for(of)?).await;
        match (of, answer) {
            (Platform::Mac, answer) => version(&answer.ok()?).map(Some),
            // There is no list before the first version, and again when that one is taken back.
            (Platform::Windows, Err(why)) if why == NOT_THERE => Some(None),
            (Platform::Windows, answer) => windows_version(&answer.ok()?).map(Some),
        }
    }

    pub fn list_for(&self, of: Platform) -> Option<&str> {
        match of {
            Platform::Mac => Some(&self.places.everybody),
            Platform::Windows => self.places.windows.as_deref(),
        }
    }

    /// The answer, and the header that says where more of it is.
    pub async fn get_all(&self, address: &str) -> Result<(String, String), String> {
        let (http, address) = (self.http.clone(), address.to_owned());
        let get = move || {
            let mut answer = http.get(&address).call().map_err(|error| match error {
                ureq::Error::StatusCode(404) => NOT_THERE.into(),
                error => error.to_string(),
            })?;
            if answer.status() != 200 {
                return Err(format!("status {}", answer.status()));
            }
            let link = answer.headers().get("link");
            let link = link.and_then(|link| link.to_str().ok()).unwrap_or_default();
            let link = link.to_owned();
            let body = answer.body_mut().with_config().limit(LARGEST_ANSWER);
            let text = body.read_to_string().map_err(|error| error.to_string())?;
            Ok((text, link))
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

    /// What went to the stores' testers, by the jobs of the last release runs. A job that ended well has sent it.
    async fn stores(&self) -> Result<Stores, String> {
        let bad = || "not as expected".to_owned();
        let places = &self.places;
        let list = self.get(&places.releases).await?;
        let mut stores = Stores::default();
        for (id, commit) in releases(&list).ok_or_else(bad)? {
            let jobs = format!("{}/{id}/jobs?per_page=100", places.run);
            let (went, missing) = went(&self.get(&jobs).await?).ok_or_else(bad)?;
            let iphone = went.contains(&"iPhone") && stores.iphone.is_none();
            let android = went.contains(&"Android") && stores.android.is_none();
            if iphone || android {
                let text = format!("{}/{commit}/WHATS_NEW.md", places.text);
                let version = news(&self.get(&text).await?).ok_or_else(bad)?;
                // The build number is the number of commits, so with one on each page it is the last page.
                let commits = format!("{}{commit}", places.commit);
                let build = last_page(&self.get_all(&commits).await?.1).ok_or_else(bad)?;
                let one = Sent {
                    version: version[0].version.clone(),
                    build,
                };
                stores.iphone = stores.iphone.or(iphone.then(|| one.clone()));
                stores.android = stores.android.or(android.then_some(one));
            }
            stores.runs.push(Shipped { id, missing });
        }
        Ok(stores)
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
        // Only when a release has ended since, and as long as nothing is known.
        let ended = ended(runs.as_deref().unwrap_or_default());
        let is_known = {
            let (seen, known) = (open(&self.seen), open(&self.known));
            seen.stores.is_some() && ended.iter().all(|run| known.contains(run))
        };
        let failed = *open(&self.failed);
        let stores = if is_known {
            None
        } else if failed.is_some_and(|failed| failed.elapsed() < ASK_STORES_AGAIN) {
            Some(Err("stores"))
        } else {
            let stores = self.stores().await;
            *open(&self.failed) = stores.is_err().then(Instant::now);
            Some(stores.map_err(|error| {
                tracing::warn!(what = "stores", error, "can't look");
                "stores"
            }))
        };
        let mut seen = open(&self.seen);
        let mut missing = vec![];
        if let Some(stores) = stores {
            if stores.is_ok() {
                *open(&self.known) = ended;
            }
            keep(&mut seen.stores, stores.map(Some), &mut missing);
        }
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

pub fn short(text: &str, most: usize) -> String {
    text.trim().chars().take(most).collect()
}

/// The newest one in a list for the Mac. This only shows it: a Mac itself checks the signature.
pub fn version(list: &str) -> Option<Version> {
    let value = |name: &str| {
        let (_, rest) = list.split_once(&format!("<sparkle:{name}>"))?;
        Some(rest.split_once('<')?.0.trim())
    };
    Some(Version {
        name: name(value("shortVersionString")?)?,
        build: value("version")?.parse().ok()?,
        made: list
            .split_once("<pubDate>")
            .and_then(|(_, rest)| rest.split_once('<'))
            .map(|(made, _)| short(made, 40)),
    })
}

fn name(text: &str) -> Option<String> {
    let is_name =
        (1..=20).contains(&text.len()) && text.bytes().all(|b| b.is_ascii_digit() || b == b'.');
    is_name.then(|| text.to_owned())
}

/// What the list for Windows says: a signature, a first line, and then a word and its value on each line. There may be more of them later.
/// This only shows it: a PC itself checks the signature.
pub fn windows_version(list: &str) -> Option<Version> {
    let mut lines = list.lines().skip(1);
    if lines.next()? != "tiptop windows update v1" {
        return None;
    }
    let all: Vec<_> = lines.filter_map(|line| line.split_once(' ')).collect();
    let value = |word: &str| Some(all.iter().find(|(one, _)| *one == word)?.1);
    Some(Version {
        name: name(value("version")?)?,
        build: value("build")?.parse().ok()?,
        made: value("date").map(|date| short(date, 40)),
    })
}

pub fn news(text: &str) -> Option<Vec<News>> {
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

fn ended(runs: &[Run]) -> Vec<Finished> {
    let is_ended = |run: &&Run| run.kind == "Release" && run.merged && run.status == "completed";
    let ended = runs.iter().filter(is_ended);
    ended.map(|run| (run.id, run.end.clone())).collect()
}

/// The numbers and commits of our own release runs.
fn releases(text: &str) -> Option<Vec<(u64, String)>> {
    let page: Value = serde_json::from_str(text).ok()?;
    let runs = page["workflow_runs"].as_array()?;
    let ours = runs.iter().filter_map(|run| {
        let commit = run["head_sha"].as_str()?;
        let is_ours = run["head_repository"]["full_name"] == REPO
            && commit.len() == 40
            && commit.bytes().all(|byte| byte.is_ascii_hexdigit());
        is_ours.then_some((run["id"].as_u64()?, commit.to_owned()))
    });
    Some(ours.take(4).collect())
}

/// Which apps a finished run sent on, and which it should have but didn't. GitHub has few Macs, so the iPhone has three tries, and one good one is enough.
/// Without its proof none may leave. With it the Mac's signer takes the Mac app. Earlier one proof was for all.
/// What a run wasn't told to send is in neither: Windows, and earlier the others too, go out by hand.
fn went(text: &str) -> Option<(Vec<&'static str>, Vec<&'static str>)> {
    let page: Value = serde_json::from_str(text).ok()?;
    let jobs = page["jobs"].as_array()?;
    let ended = |names: &[&str]| -> Vec<&str> {
        let ours = jobs
            .iter()
            .filter(|job| names.iter().any(|name| job["name"] == *name));
        ours.filter_map(|job| job["conclusion"].as_str()).collect()
    };
    let of_others = if has_two_proofs(jobs) {
        "proof-others"
    } else {
        "proof"
    };
    let (mut went, mut missing) = (vec![], vec![]);
    for (app, proof, names) in [
        ("Mac", "proof", &["proof"][..]),
        (
            "iPhone",
            of_others,
            &["testflight", "testflight-2", "testflight-3"],
        ),
        ("Android", of_others, &["google-play"]),
    ] {
        let proof = ended(&[proof]).contains(&"success");
        let ended = ended(names);
        if proof && ended.contains(&"success") {
            went.push(app);
        } else if !proof || ended.iter().any(|how| *how != "skipped") {
            missing.push(app);
        }
    }
    Some((went, missing))
}

/// Since 2027 the Mac has a proof of its own, and the other three have one together.
pub fn has_two_proofs(jobs: &[Value]) -> bool {
    jobs.iter().any(|job| job["name"] == "proof-others")
}

/// The number of the last page: `<https://…&page=1723>; rel="last"`.
pub fn last_page(link: &str) -> Option<u32> {
    let last = link.split(',').find(|one| one.contains("rel=\"last\""))?;
    let (_, number) = last.split_once("&page=")?;
    let end = number.find(|sign: char| !sign.is_ascii_digit())?;
    number[..end].parse().ok()
}

/// The signer's sign of life, and what it asked last. Which stop it is stays with the signer: the page needs only whether there is one.
/// All of it stands in the signer's own issues, and anybody else's count for nothing.
fn signer(text: &str) -> Option<Signer> {
    #[derive(Deserialize)]
    struct Issue {
        user: Writer,
        title: String,
        body: Option<String>,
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
    let mut issues: Vec<Issue> = serde_json::from_str(text).ok()?;
    issues.retain(|one| one.user.login == SIGNER);
    let life = issues
        .iter()
        .find(|one| one.title == "The signer is awake")?;
    let life: Life = serde_json::from_str(life.body.as_deref()?).ok()?;
    let asked = issues.iter().filter_map(|one| asked(&one.title));
    Some(Signer {
        time: short(&life.time, 30),
        stopped: life.stops.iter().any(|stop| !life.lifted.contains(stop)),
        asked: asked.max_by_key(|one| one.build),
    })
}

/// "May 1.27.0105 (1800) be signed?": that build changes how releases are made, and only the owner's yes on the Mac lets it on.
fn asked(title: &str) -> Option<Version> {
    let (text, build) = title
        .strip_prefix("May ")?
        .strip_suffix(") be signed?")?
        .split_once(" (")?;
    Some(Version {
        name: name(text)?,
        build: build.parse().ok()?,
        made: None,
    })
}

pub fn build(text: &str) -> Option<String> {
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

        let text = "sign\ntiptop windows update v1\nversion 1.27.0105\nbuild 1800\nsize 9\nsha256 a\ndate 2027-01-05T10:00:00Z\nlater more\n";
        let good = windows_version(text).unwrap();
        assert_eq!((&*good.name, good.build), ("1.27.0105", 1800));
        assert_eq!(good.made.as_deref(), Some("2027-01-05T10:00:00Z"));
        for (old, new) in [
            ("windows update", "mac update"),
            ("version 1.27.0105", "version new!"),
            ("build 1800", "build x"),
            ("build 1800\n", ""),
        ] {
            assert_eq!(windows_version(&text.replace(old, new)), None);
        }
        assert_eq!(windows_version(""), None);
    }

    #[test]
    fn the_real_text_can_be_read() {
        let all = news(include_str!("../../WHATS_NEW.md")).unwrap();
        assert!(all[0].version.starts_with("1."));
        assert!(all[0].groups.iter().all(|group| !group.points.is_empty()));
        assert_eq!(news("Not found"), None);
    }

    #[test]
    fn a_release_says_what_went_where() {
        let says = |jobs: &[(&str, &str)]| {
            let jobs = jobs
                .iter()
                .map(|(name, conclusion)| json!({ "name": name, "conclusion": conclusion }));
            went(&json!({ "jobs": jobs.collect::<Vec<_>>() }).to_string())
                .unwrap()
                .1
        };
        // The run of 31 December 2026: red at GitHub, because the first try never got a Mac. Everything went out.
        let real = [
            ("number", "success"),
            ("windows", "success"),
            ("tested", "success"),
            ("android", "success"),
            ("apple", "cancelled"),
            ("apple-2", "success"),
            ("together", "success"),
            ("apple-3", "skipped"),
            ("proof", "success"),
            ("google-play", "success"),
            ("testflight", "success"),
            ("sent", "success"),
            ("testflight-2", "skipped"),
            ("testflight-3", "skipped"),
        ];
        assert!(says(&real).is_empty());
        let with = |name: &str, conclusion: &'static str| {
            real.map(|(one, was)| (one, if one == name { conclusion } else { was }))
        };
        assert_eq!(says(&with("google-play", "failure")), ["Android"]);
        assert_eq!(says(&with("testflight", "failure")), ["iPhone"]);
        assert_eq!(
            says(&with("proof", "failure")),
            ["Mac", "iPhone", "Android"]
        );
        // The first Mac never came, the second one sent it.
        let mut second = with("testflight", "cancelled");
        second[12].1 = "success";
        assert!(says(&second).is_empty());
        // Before the stores had their jobs, and while one is switched off, it goes by hand.
        let by_hand = [("proof", "success"), ("testflight", "skipped")];
        assert!(says(&by_hand).is_empty());

        // Two proofs: the Mac went out, and the others stayed because one of them wasn't built.
        let alone = [
            ("proof", "success"),
            ("together", "skipped"),
            ("proof-others", "skipped"),
            ("testflight", "skipped"),
            ("google-play", "skipped"),
        ];
        assert_eq!(says(&alone), ["iPhone", "Android"]);
        let all = [
            ("proof", "success"),
            ("proof-others", "success"),
            ("testflight", "success"),
            ("google-play", "success"),
        ];
        assert!(says(&all).is_empty());

        let run = |from: &str, commit: &str| json!({ "id": 1, "head_sha": commit, "head_repository": { "full_name": from } });
        let sha = "a".repeat(40);
        let list = json!({ "workflow_runs": [run("stranger/tiptop-remote", &sha), run(REPO, "../x"), run(REPO, &sha)] });
        assert_eq!(releases(&list.to_string()), Some(vec![(1, sha)]));
    }

    #[test]
    fn the_last_page_is_the_number_of_commits() {
        let link = r#"<https://api.github.com/repositories/1/commits?per_page=1&sha=ab&page=2>; rel="next", <https://api.github.com/repositories/1/commits?per_page=1&sha=ab&page=1723>; rel="last""#;
        assert_eq!(last_page(link), Some(1723));
        assert_eq!(last_page(""), None);
    }

    #[test]
    fn only_the_signers_own_word_counts() {
        let says = |who: &str, stops: &str, lifted: &str| {
            let body = format!(
                r#"{{"time":"2026-12-31T13:00:19Z","stops":[{stops}],"lifted":[{lifted}]}}"#
            );
            let life =
                json!({ "user": { "login": who }, "title": "The signer is awake", "body": body });
            signer(&json!([life]).to_string()).map(|one| one.stopped)
        };
        assert_eq!(says(SIGNER, r#""a#1""#, ""), Some(true));
        assert_eq!(says(SIGNER, r#""a#1""#, r#""a#1""#), Some(false));
        assert_eq!(says("somebody", "", ""), None);

        let one = |who: &str, title: &str| json!({ "user": { "login": who }, "title": title, "body": r#"{"time":"","stops":[],"lifted":[]}"# });
        let list = json!([
            one("somebody", "May 9.9.9 (9999) be signed?"),
            one(SIGNER, "May 1.27.0101 (1700) be signed?"),
            one(SIGNER, "May 1.27.0105 (1800) be signed?"),
            one(SIGNER, "May everybody have 1.27.0106 (1900)?"),
            one(SIGNER, "May <b> (2000) be signed?"),
            one(SIGNER, "The signer is awake"),
        ]);
        let asked = signer(&list.to_string()).unwrap().asked.unwrap();
        assert_eq!((&*asked.name, asked.build), ("1.27.0105", 1800));
    }
}
