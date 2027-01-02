//! The job in the update repository that brings a version out to everybody. This server may only start it and look at it:
//! the job itself checks the owner's yes, with a public half that doesn't stand here, and signs nothing for us.
//! What goes there is locked for the job, because GitHub shows everybody what a job is started with.
use crate::{
    fail::{Fail, Result},
    releasers::P256,
    store::now,
};
use aws_lc_rs::{
    aead::{AES_256_GCM, Aad, LessSafeKey, Nonce, UnboundKey},
    rsa::{OAEP_SHA256_MGF1SHA256, OaepPublicEncryptingKey, PublicEncryptingKey},
};
use base64::{
    Engine,
    prelude::{BASE64_STANDARD, BASE64_URL_SAFE_NO_PAD as B64},
};
use jsonwebtoken::{Algorithm, EncodingKey, Header};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use serde_json::{Value, json};
use std::{
    sync::{Mutex, PoisonError},
    time::{Duration, Instant},
};

const REPO: &str = "tiptop-updates";
const LARGEST: u64 = 2 * 1024 * 1024;
/// GitHub lets a login live for an hour.
const LOGIN_LIVES: Duration = Duration::from_secs(50 * 60);

/// What the setup puts into admin.env. All of it or nothing: without it there is no button.
#[derive(Clone)]
pub struct Settings {
    /// The number of our GitHub app, which may start and stop jobs in the update repository and nothing else.
    pub app: String,
    pub key: EncodingKey,
    /// Only the job can open what is locked with this. The public half, as SPKI.
    pub lock: Vec<u8>,
    /// Where GitHub answers. Only a test has another.
    pub github: String,
}

impl Settings {
    /// From the three lines. What is wrong is said without its value.
    pub fn read(app: &str, key: &str, lock: &str) -> Result<Self, &'static str> {
        let decode = |text: &str| BASE64_STANDARD.decode(text).ok();
        let one = Settings {
            app: app.into(),
            key: decode(key)
                .map(|der| EncodingKey::from_rsa_der(&der))
                .ok_or("ADMIN_RELEASE_KEY can't be read.")?,
            lock: decode(lock).ok_or("ADMIN_RELEASE_LOCK can't be read.")?,
            github: "https://api.github.com".into(),
        };
        if app.is_empty() || !app.bytes().all(|byte| byte.is_ascii_alphanumeric()) {
            return Err("ADMIN_RELEASE_APP isn't an app's number.");
        }
        one.says_who()
            .ok_or("ADMIN_RELEASE_KEY isn't an RSA key.")?;
        lock_for(&one.lock, b"").ok_or("ADMIN_RELEASE_LOCK isn't an RSA key of 3072 bits.")?;
        Ok(one)
    }

    /// Ten minutes is the most that GitHub takes. A minute back, if its clock is behind ours.
    fn says_who(&self) -> Option<String> {
        let now = now() / 1000;
        let claims = json!({ "iat": now - 60, "exp": now + 480, "iss": self.app });
        jsonwebtoken::encode(&Header::new(Algorithm::RS256), &claims, &self.key).ok()
    }
}

/// What a release is for. Each has its own files in the update repository, and its name is one of the lines that are signed.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Platform {
    Mac,
    Windows,
}

impl Platform {
    pub const ALL: [Platform; 2] = [Platform::Mac, Platform::Windows];

    pub fn name(self) -> &'static str {
        match self {
            Platform::Mac => "mac",
            Platform::Windows => "windows",
        }
    }

    /// The file with what waits, and the one with what the job did.
    fn files(self) -> [&'static str; 2] {
        match self {
            Platform::Mac => ["held.json", "released.json"],
            Platform::Windows => ["held-windows.json", "released-windows.json"],
        }
    }
}

/// The version that waits for a yes, as the signer on the owner's Mac wrote it down.
#[derive(Clone, Debug, Deserialize, PartialEq)]
pub struct Held {
    #[serde(rename = "for")]
    pub platform: Platform,
    pub id: String,
    pub version: String,
    pub build: u32,
    /// The SHA-256 of the file, and of the list that leads to it.
    pub zip: String,
    pub list: String,
    pub time: i64,
}

/// What the job did last, and what it was told to hold.
#[derive(Clone, Debug, Default, Deserialize, PartialEq)]
pub struct Released {
    pub out: Option<Done>,
    pub held: Option<Done>,
    /// A stop by the owner or the agents. Only the Mac lifts it.
    #[serde(default)]
    pub stop: Value,
}

/// The passkeys whose yes the job takes: the public halves, as SPKI.
#[derive(Clone, Debug, PartialEq)]
pub struct Counted {
    pub keys: Vec<Vec<u8>>,
    /// Whether the job can know more than one. The one from before can't.
    pub is_list: bool,
}

impl Counted {
    /// From the job's own file. One line says it. None: it isn't as we know it, and then nobody guesses.
    fn read(file: &str) -> Option<Self> {
        let mut lines = file.lines().filter_map(|line| {
            let (name, keys) = line.trim().split_once(": ")?;
            let is_list = match name {
                "RELEASE_KEYS" => true,
                "RELEASE_KEY" => false,
                _ => return None,
            };
            Some((is_list, keys))
        });
        let ((is_list, keys), None) = (lines.next()?, lines.next()) else {
            return None;
        };
        let keys = keys.strip_prefix('"')?.strip_suffix('"')?;
        let key = |text: &str| {
            let key = BASE64_STANDARD.decode(text).ok()?;
            (key.len() == P256.len() + 64 && key.starts_with(&P256)).then_some(key)
        };
        let keys = keys.split(' ').map(key).collect::<Option<Vec<_>>>()?;
        let most = if is_list { 3 } else { 1 };
        (keys.len() <= most).then_some(Counted { keys, is_list })
    }
}

#[derive(Clone, Debug, Deserialize, PartialEq)]
pub struct Done {
    pub id: String,
    pub version: String,
    pub build: u32,
    /// In seconds.
    pub at: i64,
    /// Whether everybody is offered the version from before again.
    #[serde(default, rename = "isBack")]
    pub is_back: bool,
}

fn is_hex(text: &str, length: usize) -> bool {
    text.len() == length && text.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

fn is_version(text: &str) -> bool {
    (1..=20).contains(&text.len()) && text.bytes().all(|b| b.is_ascii_digit() || b == b'.')
}

impl Held {
    /// It becomes lines that are signed, so nothing in it may be able to add one.
    fn is_right(&self) -> bool {
        is_hex(&self.id, 32)
            && is_hex(&self.zip, 64)
            && is_hex(&self.list, 64)
            && is_version(&self.version)
    }
}

impl Released {
    pub fn is_stopped(&self) -> bool {
        !matches!(self.stop, Value::Null | Value::Bool(false))
    }

    fn is_right(&self) -> bool {
        let all = [&self.out, &self.held];
        all.into_iter()
            .flatten()
            .all(|one| is_hex(&one.id, 32) && is_version(&one.version))
    }
}

/// One time that the job was started.
#[derive(Clone, Debug, Deserialize, PartialEq)]
pub struct Run {
    pub status: String,
    pub conclusion: Option<String>,
    pub created_at: String,
}

pub struct Job {
    pub settings: Settings,
    http: ureq::Agent,
    /// Only in memory.
    login: Mutex<Option<(Instant, String)>>,
}

impl Job {
    pub fn new(settings: Settings) -> Self {
        let http = ureq::Agent::config_builder()
            .https_only(settings.github.starts_with("https://"))
            .max_redirects(0)
            .timeout_global(Some(Duration::from_secs(10)))
            .http_status_as_error(false)
            .user_agent("status-page")
            .build()
            .new_agent();
        Job {
            settings,
            http,
            login: Mutex::default(),
        }
    }

    /// The version that waits, asked anew. None: there is none.
    pub fn held(&self, of: Platform) -> Result<Option<Held>> {
        let held: Option<Held> = self.file(of.files()[0], Held::is_right)?;
        if held.as_ref().is_some_and(|held| held.platform != of) {
            return Err(wrong("held for another platform"));
        }
        Ok(held)
    }

    pub fn released(&self, of: Platform) -> Result<Released> {
        let file = self.file(of.files()[1], Released::is_right)?;
        Ok(file.unwrap_or_default())
    }

    fn file<T: DeserializeOwned>(
        &self,
        name: &'static str,
        is_right: fn(&T) -> bool,
    ) -> Result<Option<T>> {
        let (status, text) = self.ask(&format!("contents/{name}?ref=main"), None)?;
        match status {
            404 => Ok(None),
            200 => Some(read(&text)?)
                .filter(is_right)
                .map(Some)
                .ok_or_else(|| wrong(name)),
            _ => Err(said(name, status)),
        }
    }

    /// Which passkeys count. Only the setup on the owner's Mac changes that file, and the signer's login can't.
    pub fn counted(&self) -> Result<Counted> {
        let path = "contents/.github/workflows/release.yml?ref=main";
        match self.ask(path, None)? {
            (200, text) => Counted::read(&text).ok_or_else(|| wrong("the job's file")),
            (status, _) => Err(said("the job's file", status)),
        }
    }

    /// The last ones, whatever they were for: the job is one for all, and the setup tries it too.
    pub fn runs(&self) -> Result<Vec<Run>> {
        #[derive(Deserialize)]
        struct Page {
            workflow_runs: Vec<Run>,
        }
        let path =
            "actions/workflows/release.yml/runs?branch=main&event=workflow_dispatch&per_page=10";
        let (status, text) = self.ask(path, None)?;
        if status != 200 {
            return Err(said("runs", status));
        }
        Ok(read::<Page>(&text)?.workflow_runs)
    }

    /// $word: what the owner's passkey signed, or what to hold. A no from here means that GitHub surely didn't take it.
    pub fn start(&self, word: &Value) -> Result<()> {
        let locked = lock_for(&self.settings.lock, word.to_string().as_bytes());
        let body = json!({ "ref": "main", "inputs": { "signed": locked.ok_or(Fail::BROKEN)? } });
        // So that nothing after this can fail before GitHub heard it.
        self.login(false)?;
        match self.ask("actions/workflows/release.yml/dispatches", Some(body)) {
            Ok((200..300, _)) => Ok(()),
            Ok((status @ 400..500, _)) => Err(said("start", status)),
            // It may have begun all the same. The next looks tell.
            _ => {
                tracing::warn!("GitHub didn't say whether the release job began");
                Ok(())
            }
        }
    }

    /// A login that GitHub took back is asked for once more.
    fn ask(&self, path: &str, body: Option<Value>) -> Result<(u16, String)> {
        let path = format!("/repos/BiskremMuhammad/{REPO}/{path}");
        for is_again in [false, true] {
            let login = self.login(is_again)?;
            let answer = self.send(&path, &login, body.as_ref())?;
            if answer.0 != 401 {
                return Ok(answer);
            }
        }
        Err(wrong("login"))
    }

    fn login(&self, is_new: bool) -> Result<String> {
        #[derive(Deserialize)]
        struct Installed {
            id: u64,
        }
        #[derive(Deserialize)]
        struct Login {
            token: String,
        }
        let mut known = self.login.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some((since, login)) = &*known
            && !is_new
            && since.elapsed() < LOGIN_LIVES
        {
            return Ok(login.clone());
        }
        let us = self.settings.says_who().ok_or(Fail::BROKEN)?;
        let installed = format!("/repos/BiskremMuhammad/{REPO}/installation");
        let (status, text) = self.send(&installed, &us, None)?;
        if status != 200 {
            return Err(said("app", status));
        }
        let Installed { id } = read(&text)?;
        // Less than the app has, if it ever gets more.
        let wish = json!({ "repositories": [REPO], "permissions": { "actions": "write" } });
        let path = format!("/app/installations/{id}/access_tokens");
        let (status, text) = self.send(&path, &us, Some(&wish))?;
        if status != 201 {
            return Err(said("login", status));
        }
        let Login { token } = read(&text)?;
        *known = Some((Instant::now(), token.clone()));
        Ok(token)
    }

    fn send(&self, path: &str, login: &str, body: Option<&Value>) -> Result<(u16, String)> {
        let address = format!("{}{path}", self.settings.github);
        let (login, kind) = (format!("Bearer {login}"), "application/vnd.github.raw+json");
        let answer = match body {
            None => self
                .http
                .get(&address)
                .header("authorization", &login)
                .header("accept", kind)
                .call(),
            Some(body) => self
                .http
                .post(&address)
                .header("authorization", &login)
                .header("accept", "application/vnd.github+json")
                .header("content-type", "application/json")
                .send(body.to_string()),
        };
        // Only the kind of the error: an address or a login has no place in the log.
        let mut answer = answer.map_err(|_| wrong("no answer"))?;
        let body = answer.body_mut().with_config().limit(LARGEST);
        let text = body.read_to_string().map_err(|_| wrong("no answer"))?;
        Ok((answer.status().as_u16(), text))
    }
}

fn wrong(what: &'static str) -> Fail {
    tracing::warn!(what, "the release job can't be asked");
    Fail::GITHUB
}

/// Only the number: GitHub's words could repeat what we sent.
fn said(what: &'static str, status: u16) -> Fail {
    tracing::warn!(what, status, "GitHub didn't do that");
    Fail::GITHUB
}

fn read<T: DeserializeOwned>(text: &str) -> Result<T> {
    serde_json::from_str(text).map_err(|_| wrong("not as expected"))
}

/// A JWE (RFC 7516) in its short form: a new AES key for each, locked with RSA-OAEP-256, and the text with A256GCM.
fn lock_for(public: &[u8], text: &[u8]) -> Option<String> {
    let public = PublicEncryptingKey::from_der(public).ok()?;
    if public.key_size_bits() < 3072 {
        return None;
    }
    let public = OaepPublicEncryptingKey::new(public).ok()?;
    let (key, once) = (crate::secret::random::<32>(), crate::secret::random::<12>());
    let mut locked_key = vec![0; public.ciphertext_size()];
    let locked_key = public
        .encrypt(&OAEP_SHA256_MGF1SHA256, &key, &mut locked_key, None)
        .ok()?;
    let head = B64.encode(r#"{"alg":"RSA-OAEP-256","enc":"A256GCM"}"#);
    let mut body = text.to_vec();
    let tag = LessSafeKey::new(UnboundKey::new(&AES_256_GCM, &key).ok()?)
        .seal_in_place_separate_tag(
            Nonce::assume_unique_for_key(once),
            Aad::from(head.as_bytes()),
            &mut body,
        )
        .ok()?;
    let parts = [&*locked_key, &once, &body, tag.as_ref()].map(|part| B64.encode(part));
    Some(format!("{head}.{}", parts.join(".")))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn which_passkeys_count_is_read_or_not_known() {
        let key = |last: u8| BASE64_STANDARD.encode([&P256[..], &[last; 64]].concat());
        let file = |line: &str| {
            format!(
                "env:\n          # RELEASE_KEYS: one to three.\n          {line}\n          UPDATE_KEY: \"x\"\n"
            )
        };
        let read = |line: &str| Counted::read(&file(line)).map(|one| (one.keys.len(), one.is_list));
        let (a, b, c) = (key(1), key(2), key(3));
        assert_eq!(read(&format!("RELEASE_KEY: \"{a}\"")), Some((1, false)));
        assert_eq!(read(&format!("RELEASE_KEYS: \"{a}\"")), Some((1, true)));
        let all = format!("RELEASE_KEYS: \"{a} {b} {c}\"");
        assert_eq!(read(&all), Some((3, true)));
        for wrong in [
            format!("RELEASE_KEY: \"{a} {b}\""),
            format!("RELEASE_KEYS: \"{a} {b} {c} {a}\""),
            format!("RELEASE_KEYS: \"{a}  {b}\""),
            format!("RELEASE_KEYS: {a}"),
            format!("{all}\n{all}"),
            "RELEASE_KEYS: \"\"".into(),
            "RELEASE_KEYS: \"AAAA\"".into(),
            "RELEASE_KEYS: \"@RELEASE_KEYS@\"".into(),
            String::new(),
        ] {
            assert_eq!(read(&wrong), None, "{wrong}");
        }
    }
}
