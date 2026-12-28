use crate::address::AddressKey;
use base64::{Engine, prelude::BASE64_STANDARD};
use jsonwebtoken::{Algorithm, EncodingKey, Header};
use std::{env, net::IpAddr, path::PathBuf, time::Duration};

const GB: u64 = 1_000_000_000;

pub struct Config {
    /// The names apps know this server by. Signatures must name one of them.
    pub hosts: Vec<String>,
    pub database: PathBuf,
    pub providers: Vec<ProviderConfig>,
    /// Apple's sign-in in a browser, for devices without Apple's own button. Its one audience is our Services ID.
    pub apple_web: Option<ProviderConfig>,
    /// SHA-256 fingerprints of the certificates that sign our Android app, so that Android gives it the links meant for it.
    pub android_fingerprints: Vec<String>,
    /// Lets anyone sign in as anyone. For development, on a private address only.
    pub test_provider: bool,
    /// Fifty times the usual rate limits. Only together with the test provider.
    pub loose_limits: bool,
    /// Whether someone who has no account here yet can start one.
    pub new_accounts: bool,
    /// For the fingerprints of confirmed addresses, by which Apple and Google open the same account. Without it they don't.
    pub address_key: Option<AddressKey>,
    /// For notifications through Apple and Google. Without a key there are none.
    pub push: PushServices,
    /// Take the caller's address from the proxy's `X-Forwarded-For`.
    pub behind_proxy: bool,
    /// How often sockets are pinged. One that stays silent for three of these is closed.
    pub heartbeat: Duration,
    /// How long a request may take.
    pub answer_within: Duration,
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

/// Who delivers notifications: Apple's two services and Google's. An address is only good at the one it was made for.
#[derive(Clone, Default)]
pub struct PushServices {
    /// For apps from the App Store and TestFlight, and with a Developer ID.
    pub production: Option<PushService>,
    /// For apps that Xcode installed.
    pub sandbox: Option<PushService>,
    /// For Android.
    pub google: Option<GooglePush>,
}

/// One of Apple's, and our key for it. Never log this.
#[derive(Clone)]
pub struct PushService {
    pub team_id: String,
    pub key_id: String,
    pub key: EncodingKey,
    pub host: String,
    pub port: u16,
    /// How long to wait for a connection, and then for each answer. No setting changes this either.
    pub patience: Duration,
    /// Only for tests, which have an Apple of their own: the one certificate to trust, in place of the usual ones. No setting changes
    /// this or the address.
    pub only_trust: Option<Vec<u8>>,
}

impl PushService {
    pub fn production(team_id: String, key_id: String, key: EncodingKey) -> Self {
        Self::at("api.push.apple.com", team_id, key_id, key)
    }

    pub fn sandbox(team_id: String, key_id: String, key: EncodingKey) -> Self {
        Self::at("api.sandbox.push.apple.com", team_id, key_id, key)
    }

    fn at(host: &str, team_id: String, key_id: String, key: EncodingKey) -> Self {
        PushService {
            team_id,
            key_id,
            key,
            host: host.into(),
            port: 443,
            patience: Duration::from_secs(10),
            only_trust: None,
        }
    }
}

/// Google's service, and our key for it: that of a service account which may only send messages. Never log this.
#[derive(Clone)]
pub struct GooglePush {
    pub project: String,
    pub account: String,
    pub key_id: String,
    pub key: EncodingKey,
    /// Gives a token for an hour in exchange for our signature.
    pub token_host: String,
    pub message_host: String,
    pub port: u16,
    /// As for Apple.
    pub patience: Duration,
    /// As for Apple, only for tests.
    pub only_trust: Option<Vec<u8>>,
}

impl GooglePush {
    pub fn new(project: String, account: String, key_id: String, key: EncodingKey) -> Self {
        GooglePush {
            project,
            account,
            key_id,
            key,
            token_host: "oauth2.googleapis.com".into(),
            message_host: "fcm.googleapis.com".into(),
            port: 443,
            patience: Duration::from_secs(10),
            only_trust: None,
        }
    }
}

impl Config {
    pub fn new(hosts: Vec<String>, database: PathBuf) -> Self {
        Config {
            hosts,
            database,
            providers: vec![],
            apple_web: None,
            android_fingerprints: vec![],
            test_provider: false,
            loose_limits: false,
            new_accounts: true,
            address_key: None,
            push: PushServices::default(),
            behind_proxy: false,
            heartbeat: Duration::from_secs(25),
            answer_within: Duration::from_secs(20),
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
        config.address_key = address_key(
            &env::var("TIPTOP_ADDRESS_KEY").unwrap_or_default(),
            config.new_accounts,
        );
        config.push = push_services();
        if test_provider && cfg!(debug_assertions) {
            // Everybody there is made up, so this protects nobody. It is refused below next to Google, Apple or a proxy.
            config.address_key = Some(AddressKey([0; 32]));
        }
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
        let services_id = env::var("TIPTOP_APPLE_SERVICES_ID").unwrap_or_default();
        let services_id = services_id.trim();
        if services_id.contains(|character: char| character == ',' || character.is_whitespace()) {
            return Err("TIPTOP_APPLE_SERVICES_ID is one id, such as com.example.app.web.".into());
        }
        if !services_id.is_empty() {
            config.apple_web = Some(ProviderConfig::apple(vec![services_id.into()]));
        }
        config.android_fingerprints = (list("TIPTOP_ANDROID_FINGERPRINTS").iter())
            .map(|text| fingerprint(text))
            .collect::<Option<_>>()
            .ok_or("TIPTOP_ANDROID_FINGERPRINTS are SHA-256 fingerprints, such as 14:6D:E9:..., 32 pairs each.")?;
        if test_provider && (config.behind_proxy || !config.sign_in_providers().is_empty()) {
            return Err(
                "The test provider lets anyone sign in as anyone. Never run it behind a proxy or together with Google or Apple."
                    .into(),
            );
        }
        if config.sign_in_providers().is_empty() && !test_provider {
            return Err(
                "Nobody could sign in. Set TIPTOP_GOOGLE_CLIENT_IDS or TIPTOP_APPLE_CLIENT_IDS."
                    .into(),
            );
        }
        Ok(config)
    }

    /// Whose tokens `/v1/signin` accepts: also those made in a browser for our Services ID.
    pub(crate) fn sign_in_providers(&self) -> Vec<ProviderConfig> {
        let mut providers = self.providers.clone();
        if let Some(web) = &self.apple_web {
            match providers.iter_mut().find(|known| known.name == web.name) {
                Some(apple) => apple.audiences.extend(web.audiences.iter().cloned()),
                None => providers.push(web.clone()),
            }
        }
        providers
    }
}

/// 32 bytes as base64. A wrong one must not keep everybody from signing in, so the server runs without it.
///
/// Also without it while anybody can start an account. A stranger who once had somebody's mailbox could make the first account
/// with that address, and the sign-in of the person it belongs to would then be kept there, even after they say no.
/// See "Someone who has your Google or Apple account" in `THREATS.md`.
fn address_key(text: &str, new_accounts: bool) -> Option<AddressKey> {
    if new_accounts && !text.trim().is_empty() {
        tracing::warn!(
            "TIPTOP_ADDRESS_KEY is ignored, because it only works together with TIPTOP_NO_NEW_ACCOUNTS=1"
        );
        return None;
    }
    let bytes = BASE64_STANDARD.decode(text.trim()).ok();
    let key = bytes
        .and_then(|bytes| bytes.try_into().ok())
        .map(AddressKey);
    if key.is_none() && !text.trim().is_empty() {
        tracing::error!("TIPTOP_ADDRESS_KEY isn't 32 bytes in base64, so it is ignored");
    }
    key
}

fn push_services() -> PushServices {
    let team_id = env::var("TIPTOP_PUSH_TEAM_ID").unwrap_or_default();
    let service = |id_name: &str, key_name: &str, make: fn(_, _, _) -> PushService| {
        let [key_id, text] = [id_name, key_name].map(|name| env::var(name).unwrap_or_default());
        let (team_id, key_id, text) = (team_id.trim(), key_id.trim(), text.trim());
        if key_id.is_empty() && text.is_empty() {
            return None;
        }
        let key = push_key(text).filter(|_| is_apple_id(team_id) && is_apple_id(key_id));
        if key.is_none() {
            tracing::error!(
                "TIPTOP_PUSH_TEAM_ID, {id_name} and {key_name} aren't two ids of Apple's and a key, so nobody is notified with them"
            );
        }
        Some(make(team_id.into(), key_id.into(), key?))
    };
    PushServices {
        production: service(
            "TIPTOP_PUSH_KEY_ID",
            "TIPTOP_PUSH_KEY",
            PushService::production,
        ),
        sandbox: service(
            "TIPTOP_PUSH_SANDBOX_KEY_ID",
            "TIPTOP_PUSH_SANDBOX_KEY",
            PushService::sandbox,
        ),
        google: google_push(),
    }
}

fn google_push() -> Option<GooglePush> {
    let names = ["PROJECT", "ACCOUNT", "KEY_ID", "KEY"];
    let values = names.map(|name| env::var(format!("TIPTOP_GOOGLE_PUSH_{name}")));
    let values = values.map(|value| value.unwrap_or_default().trim().to_owned());
    if values.iter().all(String::is_empty) {
        return None;
    }
    let [project, account, key_id, text] = values;
    let is_word = |text: &str| {
        let good = |byte: u8| byte.is_ascii_alphanumeric() || byte == b'-';
        !text.is_empty() && text.bytes().all(good)
    };
    // The account has to be one of this project. With another project's, every address would seem to be wrong.
    let name = account.strip_suffix(&format!("@{project}.iam.gserviceaccount.com"));
    let fits = is_word(&project) && is_word(&key_id) && name.is_some_and(is_word);
    let key = google_key(&text).filter(|_| fits);
    if key.is_none() {
        tracing::error!(
            "TIPTOP_GOOGLE_PUSH_PROJECT, _ACCOUNT, _KEY_ID and _KEY aren't a project, its service account and a key, so nobody is notified with them"
        );
    }
    Some(GooglePush::new(project, account, key_id, key?))
}

/// The `private_key` of Google's file in one line, without its first and last one. Tried at once, like Apple's.
fn google_key(text: &str) -> Option<EncodingKey> {
    // Around the key itself is only that it is one for RSA (RFC 5208), which `jsonwebtoken` doesn't want to see.
    const RSA: [u8; 15] = [
        0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00,
    ];
    let around = BASE64_STANDARD.decode(text).ok()?;
    let [0x30, 0x82, _, _, 0x02, 0x01, 0x00, rest @ ..] = around.as_slice() else {
        return None;
    };
    let [0x04, 0x82, _, _, key @ ..] = rest.strip_prefix(&RSA)? else {
        return None;
    };
    let key = EncodingKey::from_rsa_der(key);
    let works = jsonwebtoken::encode(&Header::new(Algorithm::RS256), &(), &key).is_ok();
    works.then_some(key)
}

/// Ten letters and digits, for a team as for a key.
fn is_apple_id(text: &str) -> bool {
    text.len() == 10 && text.bytes().all(|byte| byte.is_ascii_alphanumeric())
}

/// Apple's .p8 file in one line, without its first and last one. Tried at once, so that a broken one shows when the server starts.
fn push_key(text: &str) -> Option<EncodingKey> {
    let key = EncodingKey::from_ec_der(&BASE64_STANDARD.decode(text).ok()?);
    let works = jsonwebtoken::encode(&Header::new(Algorithm::ES256), &(), &key).is_ok();
    works.then_some(key)
}

pub fn database() -> PathBuf {
    env::var_os("TIPTOP_DATABASE").map_or_else(|| "tiptop.db".into(), PathBuf::from)
}

/// Written the way Android and Google want one: 32 pairs in capitals with colons in between. `keytool` prints that, `apksigner` small letters without colons.
fn fingerprint(text: &str) -> Option<String> {
    let text = text.to_ascii_uppercase();
    let pairs: Vec<&str> = if text.contains(':') {
        text.split(':').collect()
    } else {
        (text.as_bytes().chunks(2))
            .map(|pair| std::str::from_utf8(pair).ok())
            .collect::<Option<_>>()?
    };
    let is_pair = |pair: &&str| pair.len() == 2 && pair.bytes().all(|b| b.is_ascii_hexdigit());
    (pairs.len() == 32 && pairs.iter().all(is_pair)).then(|| pairs.join(":"))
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_address_key_needs_32_bytes_and_no_new_accounts() {
        let right = BASE64_STANDARD.encode([7; 32]);
        let key = |text: &str, new_accounts| address_key(text, new_accounts).map(|key| key.0);
        assert_eq!(key(&right, false), Some([7; 32]));
        assert_eq!(key(&format!(" {right}\n"), false), Some([7; 32]));
        assert_eq!(key(&right, true), None);
        for odd in [
            "",
            " ",
            "odd",
            &right[1..],
            &BASE64_STANDARD.encode([7; 31]),
        ] {
            for new_accounts in [false, true] {
                assert_eq!(key(odd, new_accounts), None, "{odd}");
            }
        }
    }

    /// Apple's files name the curve twice, and other programs leave out the public key.
    #[test]
    fn a_push_key_may_be_written_in_each_usual_way() {
        use aws_lc_rs::signature::{ECDSA_P256_SHA256_FIXED_SIGNING, EcdsaKeyPair};
        let random = aws_lc_rs::rand::SystemRandom::new();
        let key = EcdsaKeyPair::generate_pkcs8(&ECDSA_P256_SHA256_FIXED_SIGNING, &random).unwrap();
        let key = key.as_ref();
        assert_eq!(key.len(), 138);
        let (kind, private, public) = (&key[6..27], &key[36..68], &key[73..]);
        let curve = &kind[11..];
        let whole = |inner: &[u8]| {
            let inner = [&[0x30, inner.len() as u8], inner].concat();
            let body = [&[2, 1, 0], kind, &[4, inner.len() as u8], &inner].concat();
            let length: &[u8] = &[0x81, body.len() as u8];
            let length = if body.len() < 128 {
                &length[1..]
            } else {
                length
            };
            BASE64_STANDARD.encode([&[0x30], length, &body].concat())
        };
        let start = [&[2, 1, 1, 4, 32], private].concat();
        let end = [&[0xA1, 68, 3, 66, 0], public].concat();
        let apples = whole(&[&start[..], &[0xA0, 10], curve, &end].concat());
        assert!(apples.starts_with("MIGTAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBHkwdwIBAQQg"));
        assert_eq!(apples.len(), 200);
        let usual = whole(&[&start[..], &end].concat());
        assert_eq!(usual, BASE64_STANDARD.encode(key));
        for text in [apples, usual, whole(&start)] {
            assert!(push_key(&text).is_some(), "{} bytes", text.len());
        }
        assert!(push_key(&BASE64_STANDARD.encode(private)).is_none());
    }

    #[test]
    fn a_fingerprint_has_32_pairs() {
        let right = ["AB"; 32].join(":");
        let bare = right.replace(':', "");
        for same in [&right, &right.to_lowercase(), &bare, &bare.to_lowercase()] {
            assert_eq!(fingerprint(same).as_ref(), Some(&right), "{same}");
        }
        for wrong in [
            "",
            "AB",
            &right[3..],
            &bare[1..],
            &bare[2..],
            &format!("{bare}AB"),
            &format!("é{}", &bare[2..]),
            &format!("aé{}", &bare[3..]),
            &format!("{right}:AB"),
            &right.replacen("AB", "+A", 1),
        ] {
            assert_eq!(fingerprint(wrong), None, "{wrong}");
        }
    }
}
