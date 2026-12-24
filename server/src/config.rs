use std::{env, net::IpAddr, path::PathBuf, time::Duration};

const GB: u64 = 1_000_000_000;

pub struct Config {
    /// The names apps know this server by. Signatures must name one of them.
    pub hosts: Vec<String>,
    pub database: PathBuf,
    pub providers: Vec<ProviderConfig>,
    /// Lets anyone sign in as anyone. For development, on a private address only.
    pub test_provider: bool,
    /// Fifty times the usual rate limits. Only together with the test provider.
    pub loose_limits: bool,
    /// Whether someone who has no account here yet can start one.
    pub new_accounts: bool,
    /// Take the caller's address from the proxy's `X-Forwarded-For`.
    pub behind_proxy: bool,
    /// How often sockets are pinged. One that stays silent for three of these is closed.
    pub heartbeat: Duration,
    /// How long a viewer waits for the computer it called.
    pub call_wait: Duration,
    /// The fastest all relays of one account go together, each way, in bytes per second.
    pub relay_speed: u32,
    /// The most the relay passes on in a day, in bytes: for one account, and for everyone together.
    /// Someone who deletes the account and starts again goes on with the same share.
    pub relay_per_account: u64,
    pub relay_in_all: Option<u64>,
    /// The most relays at once. Messages that nobody takes wait in memory. With 300 of them stuck, the server stays within
    /// the 512 MB ours has.
    pub relays: u32,
    /// Which build this is, for `/v1/health`.
    pub build: String,
}

/// Someone who says who a person is, by OpenID Connect.
#[derive(Clone)]
pub struct ProviderConfig {
    pub name: &'static str,
    pub issuers: Vec<String>,
    /// Our client ids. A token made for another app is refused.
    pub audiences: Vec<String>,
    pub keys_url: String,
}

impl ProviderConfig {
    pub fn google(client_ids: Vec<String>) -> Self {
        ProviderConfig {
            name: "google",
            issuers: vec![
                "https://accounts.google.com".into(),
                "accounts.google.com".into(),
            ],
            audiences: client_ids,
            keys_url: "https://www.googleapis.com/oauth2/v3/certs".into(),
        }
    }

    pub fn apple(client_ids: Vec<String>) -> Self {
        ProviderConfig {
            name: "apple",
            issuers: vec!["https://appleid.apple.com".into()],
            audiences: client_ids,
            keys_url: "https://appleid.apple.com/auth/keys".into(),
        }
    }
}

impl Config {
    pub fn new(hosts: Vec<String>, database: PathBuf) -> Self {
        Config {
            hosts,
            database,
            providers: vec![],
            test_provider: false,
            loose_limits: false,
            new_accounts: true,
            behind_proxy: false,
            heartbeat: Duration::from_secs(25),
            call_wait: Duration::from_secs(20),
            relay_speed: 2_500_000,
            relay_per_account: 25 * GB,
            relay_in_all: None,
            relays: 300,
            build: String::new(),
        }
    }

    pub fn from_env(test_provider: bool) -> Result<Self, String> {
        let hosts = list("TIPTOP_HOST");
        if hosts.is_empty() {
            return Err(
                "Set TIPTOP_HOST to the name apps use for this server, such as api.example.com."
                    .into(),
            );
        }
        if hosts
            .iter()
            .any(|host| host.contains("/") || host.parse::<IpAddr>().is_err() && host.contains(':'))
        {
            return Err("TIPTOP_HOST is a name only, without https:// or a port.".into());
        }
        let mut config = Config::new(hosts, database());
        config.test_provider = test_provider;
        config.loose_limits =
            test_provider && env::var("TIPTOP_LOOSE_LIMITS").is_ok_and(|value| value == "1");
        config.new_accounts = !env::var("TIPTOP_NO_NEW_ACCOUNTS").is_ok_and(|value| value == "1");
        config.behind_proxy = env::var("TIPTOP_BEHIND_PROXY").is_ok_and(|value| value == "1");
        config.build = env::var("TIPTOP_BUILD").unwrap_or_default();
        if let Ok(most) = env::var("TIPTOP_RELAY_GB_PER_DAY") {
            let most: u32 = most
                .parse()
                .map_err(|_| "TIPTOP_RELAY_GB_PER_DAY is a whole number, such as 100.")?;
            config.relay_in_all = Some(u64::from(most) * GB);
        }
        for (name, provider) in [
            (
                "TIPTOP_GOOGLE_CLIENT_IDS",
                ProviderConfig::google as fn(_) -> _,
            ),
            ("TIPTOP_APPLE_CLIENT_IDS", ProviderConfig::apple),
        ] {
            let client_ids = list(name);
            if !client_ids.is_empty() {
                config.providers.push(provider(client_ids));
            }
        }
        if test_provider && (config.behind_proxy || !config.providers.is_empty()) {
            return Err(
                "The test provider lets anyone sign in as anyone. Never run it behind a proxy or together with Google or Apple."
                    .into(),
            );
        }
        if config.providers.is_empty() && !test_provider {
            return Err(
                "Nobody could sign in. Set TIPTOP_GOOGLE_CLIENT_IDS or TIPTOP_APPLE_CLIENT_IDS."
                    .into(),
            );
        }
        Ok(config)
    }
}

pub fn database() -> PathBuf {
    env::var_os("TIPTOP_DATABASE").map_or_else(|| "tiptop.db".into(), PathBuf::from)
}

fn list(name: &str) -> Vec<String> {
    let value = env::var(name).unwrap_or_default();
    value
        .split(',')
        .map(str::trim)
        .filter(|item| !item.is_empty())
        .map(Into::into)
        .collect()
}

/// Loopback, or an address that isn't reachable from the internet.
pub fn is_private(address: IpAddr) -> bool {
    match address.to_canonical() {
        IpAddr::V4(v4) => v4.is_loopback() || v4.is_private() || v4.is_link_local(),
        IpAddr::V6(v6) => v6.is_loopback() || v6.is_unique_local() || v6.is_unicast_link_local(),
    }
}
