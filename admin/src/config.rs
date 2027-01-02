use crate::{board::Places, job::Settings};
use std::{env, path::PathBuf, time::Duration};

/// Google or Apple, asked in the browser. Their answer is a signed token that the browser posts to us, so there is no secret to keep.
#[derive(Clone)]
pub struct Provider {
    pub name: &'static str,
    /// Our id there. Public.
    pub client: String,
    pub issuers: Vec<String>,
    pub keys_url: String,
    pub page: String,
    /// What we ask for, besides the values of this one sign-in.
    pub asks: &'static [(&'static str, &'static str)],
}

impl Provider {
    pub fn google(client: String) -> Self {
        Provider {
            name: "google",
            client,
            issuers: vec![
                "https://accounts.google.com".into(),
                "accounts.google.com".into(),
            ],
            keys_url: "https://www.googleapis.com/oauth2/v3/certs".into(),
            page: "https://accounts.google.com/o/oauth2/v2/auth".into(),
            asks: &[
                ("response_type", "id_token"),
                ("scope", "openid email"),
                ("prompt", "select_account"),
            ],
        }
    }

    pub fn apple(client: String) -> Self {
        Provider {
            name: "apple",
            client,
            issuers: vec!["https://appleid.apple.com".into()],
            keys_url: "https://appleid.apple.com/auth/keys".into(),
            page: "https://appleid.apple.com/auth/authorize".into(),
            asks: &[("response_type", "code id_token"), ("scope", "email")],
        }
    }
}

#[derive(Clone)]
pub struct Config {
    /// The one name this page has. Passkeys belong to it.
    pub host: String,
    pub database: PathBuf,
    pub providers: Vec<Provider>,
    /// The addresses of the first super admins. Each counts once, and only when Google says it.
    pub first: Vec<String>,
    /// How long somebody may take at Google or Apple, and then for the second step.
    pub step_lives: Duration,
    /// Where the public things are that the page shows.
    pub places: Places,
    /// How long an answer about the testers' list counts.
    pub list_lives: Duration,
    /// Whether it looks by itself, every five minutes. Only the real one does.
    pub looks: bool,
    /// The file with the night's totals. None: nobody counts.
    pub totals: Option<PathBuf>,
    /// How long it waits before it asks a silent server once more.
    pub try_again: Duration,
    /// What it needs to release. Without it there is no button.
    pub release: Option<Settings>,
    /// Which build this is.
    pub build: String,
}

impl Config {
    pub fn new(host: String, database: PathBuf) -> Self {
        Config {
            host,
            database,
            providers: vec![],
            first: vec![],
            step_lives: Duration::from_secs(600),
            places: Places::default(),
            list_lives: Duration::from_secs(30),
            looks: false,
            totals: None,
            try_again: Duration::from_secs(15),
            release: None,
            build: String::new(),
        }
    }

    pub fn from_env() -> Result<Self, String> {
        let get = |name: &str| {
            let value = env::var(name).unwrap_or_default().trim().to_owned();
            (!value.is_empty()).then_some(value)
        };
        let host =
            get("ADMIN_HOST").ok_or("ADMIN_HOST is the page's name, such as admin.example.com.")?;
        let is_name =
            |byte: u8| byte.is_ascii_lowercase() || byte.is_ascii_digit() || b".-".contains(&byte);
        if !host.bytes().all(is_name) {
            return Err("ADMIN_HOST is only a name in small letters: no https://, no port.".into());
        }
        let mut config = Config::new(host, database());
        config
            .providers
            .extend(get("ADMIN_GOOGLE_CLIENT").map(Provider::google));
        config
            .providers
            .extend(get("ADMIN_APPLE_CLIENT").map(Provider::apple));
        if config.providers.is_empty() {
            return Err(
                "Nobody could sign in. Set ADMIN_GOOGLE_CLIENT or ADMIN_APPLE_CLIENT.".into(),
            );
        }
        let first = get("ADMIN_FIRST").unwrap_or_default();
        config.first = first
            .split(',')
            .map(mailbox)
            .filter(|one| !one.is_empty())
            .collect();
        if !config.first.iter().all(|one| one.ends_with("@gmail.com")) {
            return Err(
                "ADMIN_FIRST takes only addresses at gmail.com: Google can't vouch for others."
                    .into(),
            );
        }
        config.looks = true;
        config.totals = get("ADMIN_TOTALS").map(PathBuf::from);
        // Anything wrong here only takes the button away. It never keeps the page from starting.
        let release = [
            "ADMIN_RELEASE_APP",
            "ADMIN_RELEASE_KEY",
            "ADMIN_RELEASE_LOCK",
        ]
        .map(get);
        if let [Some(app), Some(key), Some(lock)] = &release {
            match Settings::read(app, key, lock) {
                Ok(release) => config.release = Some(release),
                Err(why) => tracing::error!(why, "no releasing"),
            }
        } else if release.iter().any(Option::is_some) {
            tracing::error!("no releasing: a setting is missing");
        }
        config.build = get("ADMIN_BUILD").unwrap_or_default();
        Ok(config)
    }

    pub fn origin(&self) -> String {
        format!("https://{}", self.host)
    }
}

pub fn database() -> PathBuf {
    env::var_os("ADMIN_DATABASE").map_or_else(|| "admin.db".into(), PathBuf::from)
}

/// One way to write an address. At Gmail all forms with dots are the same mailbox.
pub fn mailbox(address: &str) -> String {
    let address = address.trim().to_ascii_lowercase();
    match address.strip_suffix("@gmail.com") {
        Some(name) => format!("{}@gmail.com", name.replace('.', "")),
        None => address,
    }
}
