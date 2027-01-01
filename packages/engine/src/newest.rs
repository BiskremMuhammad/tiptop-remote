//! Whether there is a newer version, from a small public file on our website, for apps that can't ask their store.
//!
//! ```json
//! {"public": {"name": "1.26.1229", "build": 1303}, "test": {"name": "1.26.1230", "build": 1617}}
//! ```
//!
//! Nobody signs the file, so it only ever leads to a sentence in the app, never to a download or an address. The website learns
//! nothing beyond which system's file was asked for: no version, no device, no account. Nothing here is shared with the
//! account's connection.

use std::time::Duration;

use bytes::Bytes;
use http_body_util::{BodyExt, Full, LengthLimitError, Limited};
use hyper::{Request, StatusCode};
use hyper_rustls::{HttpsConnector, HttpsConnectorBuilder};
use hyper_util::{
    client::legacy::{Client, connect::HttpConnector},
    rt::TokioExecutor,
};
use serde::Deserialize;
use serde_json::Value;
use tokio::time::timeout;

use crate::DevicePlatform;

const FOLDER: &str = "https://tiptop.biskremer.com/updates";
/// For everything together, from the first byte out to the last one in.
const PATIENCE: Duration = Duration::from_secs(10);
const LARGEST_FILE: usize = 1024;
const LONGEST_NAME: usize = 12;
/// The highest that Google Play takes.
const HIGHEST_BUILD: u32 = 2_100_000_000;

/// One version of the app.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct AppVersion {
    /// Such as `1.26.1229`: only digits and two dots.
    pub name: String,
    /// Compare this one, not the name.
    pub build: u32,
}

/// What the website says. Only `Known` may lead to "up to date".
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum Newest {
    Known {
        for_all: AppVersion,
        /// For the testers, if there is one.
        for_testers: Option<AppVersion>,
    },
    /// The website couldn't be reached, or not in time.
    Offline,
    /// It answered, but with nothing that can be used.
    Unclear,
}

/// Asks the website once.
pub async fn newest(platform: DevicePlatform) -> Newest {
    let system = match platform {
        DevicePlatform::Mac => "mac",
        DevicePlatform::Windows => "windows",
        DevicePlatform::Linux => "linux",
        DevicePlatform::Ios => "ios",
        DevicePlatform::Android => "android",
    };
    ask(&format!("{FOLDER}/{system}.json"), true, PATIENCE).await
}

/// `only_https` is off only in tests.
async fn ask(address: &str, only_https: bool, patience: Duration) -> Newest {
    timeout(patience, fetch(address, only_https))
        .await
        .unwrap_or(Err(Newest::Offline))
        .map_or_else(|failure| failure, |file| read(&file))
}

pub(crate) type Web = Client<HttpsConnector<HttpConnector>, Full<Bytes>>;

/// Follows no redirect, and says nothing about the app or the device. `only_https` is off only in tests.
pub(crate) fn client(only_https: bool) -> Option<Web> {
    let mut tcp = HttpConnector::new();
    tcp.enforce_http(false);
    let tls = HttpsConnectorBuilder::new()
        .with_provider_and_webpki_roots(rustls::crypto::aws_lc_rs::default_provider())
        .ok()?;
    let tls = if only_https {
        tls.https_only()
    } else {
        tls.https_or_http()
    };
    Some(Client::builder(TokioExecutor::new()).build(tls.enable_http1().wrap_connector(tcp)))
}

async fn fetch(address: &str, only_https: bool) -> Result<Bytes, Newest> {
    let client = client(only_https).ok_or(Newest::Unclear)?;
    let request = Request::get(address)
        .body(Full::<Bytes>::default())
        .map_err(|_| Newest::Unclear)?;
    let reply = client.request(request).await.map_err(|_| Newest::Offline)?;
    // The client follows no redirect, so one ends here too.
    if reply.status() != StatusCode::OK {
        return Err(Newest::Unclear);
    }
    match Limited::new(reply.into_body(), LARGEST_FILE)
        .collect()
        .await
    {
        Ok(file) => Ok(file.to_bytes()),
        Err(error) if error.is::<LengthLimitError>() => Err(Newest::Unclear),
        Err(_) => Err(Newest::Offline),
    }
}

fn read(file: &[u8]) -> Newest {
    #[derive(Deserialize)]
    struct File {
        public: Value,
        #[serde(default)]
        test: Value,
    }
    let Ok(File { public, test }) = serde_json::from_slice(file) else {
        return Newest::Unclear;
    };
    match version(&public) {
        Some(for_all) => Newest::Known {
            for_all,
            for_testers: version(&test),
        },
        None => Newest::Unclear,
    }
}

fn version(value: &Value) -> Option<AppVersion> {
    let name = value.get("name")?.as_str()?;
    let build = u32::try_from(value.get("build")?.as_u64()?).ok()?;
    let is_number = |part: &str| !part.is_empty() && part.bytes().all(|byte| byte.is_ascii_digit());
    let is_name = name.len() <= LONGEST_NAME
        && name.split('.').count() == 3
        && name.split('.').all(is_number);
    (is_name && (1..=HIGHEST_BUILD).contains(&build)).then(|| AppVersion {
        name: name.into(),
        build,
    })
}

#[cfg(test)]
mod tests {
    use tokio::{
        io::{AsyncReadExt, AsyncWriteExt},
        net::TcpListener,
        time::sleep,
    };

    use super::*;

    const GOOD: &str =
        r#"{"public":{"name":"1.26.1229","build":1303},"test":{"name":"1.26.1230","build":1617}}"#;

    fn made(name: &str, build: u32) -> AppVersion {
        AppVersion {
            name: name.into(),
            build,
        }
    }

    fn known(for_testers: Option<AppVersion>) -> Newest {
        Newest::Known {
            for_all: made("1.26.1229", 1303),
            for_testers,
        }
    }

    /// A website that sends these parts, half a second apart, and hangs up. Gives what the app made of it and what it had sent.
    async fn website(parts: Vec<String>, patience: Duration) -> (Newest, String) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = format!(
            "http://{}/updates/android.json",
            listener.local_addr().unwrap()
        );
        let site = tokio::spawn(async move {
            let (mut app, _) = listener.accept().await.unwrap();
            let mut asked = Vec::new();
            while !asked.ends_with(b"\r\n\r\n") {
                assert_ne!(app.read_buf(&mut asked).await.unwrap(), 0);
            }
            for (index, part) in parts.iter().enumerate() {
                if index > 0 {
                    sleep(Duration::from_millis(500)).await;
                }
                if app.write_all(part.as_bytes()).await.is_err() {
                    break;
                }
            }
            // A second request would come here: after a redirect, for example.
            let again = timeout(Duration::from_millis(200), listener.accept()).await;
            assert!(again.is_err(), "it asked twice");
            String::from_utf8(asked).unwrap()
        });
        let newest = ask(&address, false, patience).await;
        (newest, site.await.unwrap())
    }

    fn answer(status: &str, body: &str) -> String {
        let length = body.len();
        format!("HTTP/1.1 {status}\r\ncontent-length: {length}\r\n\r\n{body}")
    }

    #[tokio::test]
    async fn it_says_nothing_about_the_app_or_the_device() {
        let (newest, asked) = website(vec![answer("200 OK", GOOD)], PATIENCE).await;
        assert_eq!(newest, known(Some(made("1.26.1230", 1617))));
        let lines: Vec<&str> = asked.trim_end().split("\r\n").collect();
        assert_eq!(lines.len(), 2, "{asked}");
        assert_eq!(lines[0], "GET /updates/android.json HTTP/1.1");
        assert!(lines[1].starts_with("host: 127.0.0.1:"), "{asked}");
    }

    #[tokio::test]
    async fn only_a_plain_yes_counts() {
        let elsewhere = format!(
            "HTTP/1.1 302 Found\r\nlocation: /other.json\r\ncontent-length: {}\r\n\r\n{GOOD}",
            GOOD.len()
        );
        for reply in [
            elsewhere,
            answer("404 Not Found", GOOD),
            answer("500 Internal Server Error", GOOD),
            answer("200 OK", ""),
        ] {
            let (newest, _) = website(vec![reply.clone()], PATIENCE).await;
            assert_eq!(newest, Newest::Unclear, "{reply}");
        }
    }

    #[tokio::test]
    async fn a_large_file_is_refused() {
        let filled = |size: usize| format!("{GOOD}{}", " ".repeat(size - GOOD.len()));
        let (newest, _) = website(vec![answer("200 OK", &filled(1024))], PATIENCE).await;
        assert_eq!(newest, known(Some(made("1.26.1230", 1617))));
        let (newest, _) = website(vec![answer("200 OK", &filled(1025))], PATIENCE).await;
        assert_eq!(newest, Newest::Unclear);
        // The same without saying the size first.
        let silent = format!("HTTP/1.1 200 OK\r\n\r\n{}", filled(1025));
        let (newest, _) = website(vec![silent], PATIENCE).await;
        assert_eq!(newest, Newest::Unclear);
    }

    #[tokio::test]
    async fn a_slow_or_broken_answer_counts_as_no_network() {
        let whole = answer("200 OK", GOOD);
        // Never silent for long, but not finished in time either.
        let drops = whole.chars().take(4).map(String::from).collect();
        let (newest, _) = website(drops, Duration::from_millis(900)).await;
        assert_eq!(newest, Newest::Offline);
        let (newest, _) = website(vec![whole[..whole.len() - 1].into()], PATIENCE).await;
        assert_eq!(newest, Newest::Offline);
        let (newest, _) = website(vec![], PATIENCE).await;
        assert_eq!(newest, Newest::Offline);
    }

    #[tokio::test]
    async fn plain_http_is_never_used() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = format!("http://{}", listener.local_addr().unwrap());
        assert_eq!(ask(&address, true, PATIENCE).await, Newest::Offline);
        let came = timeout(Duration::from_millis(200), listener.accept()).await;
        assert!(came.is_err());
        assert!(FOLDER.starts_with("https://"));
    }

    #[test]
    fn anything_wrong_in_the_public_version_refuses_the_file() {
        for name in [
            "",
            "1.26",
            "1.26.1229.1",
            "1..1229",
            "1.26.",
            "1.26.12291229",
            "1.26.1229 beta",
            "Call 1.2.3",
            "1.26.-1",
            "1.26.١",
            "1.26.1\\n",
        ] {
            let file = format!(r#"{{"public":{{"name":"{name}","build":1303}}}}"#);
            assert_eq!(read(file.as_bytes()), Newest::Unclear, "{name}");
        }
        for build in [
            "0",
            "-1",
            "2100000001",
            "4294968599",
            "99999999999999999999999",
            "1e999",
            "1303.5",
            "\"1303\"",
            "null",
        ] {
            let file = format!(r#"{{"public":{{"name":"1.26.1229","build":{build}}}}}"#);
            assert_eq!(read(file.as_bytes()), Newest::Unclear, "{build}");
        }
        for file in [
            "",
            " ",
            "{}",
            "[]",
            "null",
            "<html></html>",
            r#"{"public":{"name":"1.26.1229"}}"#,
            r#"{"public":{"build":1303}}"#,
            r#"{"test":{"name":"1.26.1230","build":1617}}"#,
            &GOOD[..GOOD.len() - 1],
        ] {
            assert_eq!(read(file.as_bytes()), Newest::Unclear, "{file}");
        }
        assert_eq!(read(&[0xFF, 0xFE]), Newest::Unclear);
    }

    #[test]
    fn a_test_version_may_be_missing_or_wrong() {
        let public = r#""public":{"name":"1.26.1229","build":1303}"#;
        assert_eq!(read(format!("{{{public}}}").as_bytes()), known(None));
        for test in [
            "null",
            "{}",
            "7",
            r#"{"name":"new","build":1617}"#,
            r#"{"name":"1.26.1230","build":-1617}"#,
            r#"{"name":"1.26.1230","build":2100000001}"#,
        ] {
            let file = format!(r#"{{{public},"test":{test}}}"#);
            assert_eq!(read(file.as_bytes()), known(None), "{test}");
        }
        let highest = format!(r#"{{{public},"test":{{"name":"1.26.1230","build":2100000000}}}}"#);
        assert_eq!(
            read(highest.as_bytes()),
            known(Some(made("1.26.1230", HIGHEST_BUILD)))
        );
    }
}
