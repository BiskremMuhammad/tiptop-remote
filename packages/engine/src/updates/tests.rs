use std::sync::{Arc, Mutex};

use aws_lc_rs::signature::{Ed25519KeyPair, KeyPair};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::TcpListener,
};

use super::*;

const SETUP: &[u8] = b"MZ, a pretend installer";

fn pair(seed: u8) -> Ed25519KeyPair {
    Ed25519KeyPair::from_seed_unchecked(&[seed; 32]).unwrap()
}
fn public(pair: &Ed25519KeyPair) -> [u8; 32] {
    pair.public_key().as_ref().try_into().unwrap()
}
fn sign(pair: &Ed25519KeyPair, signed: &str) -> Vec<u8> {
    let signature = STANDARD.encode(pair.sign(signed.as_bytes()));
    format!("{signature}\n{signed}").into_bytes()
}
fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}
fn list(build: u32, setup: &[u8]) -> String {
    let (size, sum) = (setup.len(), hex(&Sha256::digest(setup)));
    format!(
        "{PURPOSE}\nversion 1.27.105\nbuild {build}\nsize {size}\nsha256 {sum}\ndate 2027-01-05T10:00:00Z\n"
    )
}

/// A website with these pages, until it is dropped. Gives its address and what it was asked.
async fn website(pages: Vec<(&'static str, String, Vec<u8>)>) -> (Source, Arc<Mutex<Vec<String>>>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let home = format!("http://{}", listener.local_addr().unwrap());
    let asked = Arc::new(Mutex::new(Vec::new()));
    let seen = asked.clone();
    tokio::spawn(async move {
        while let Ok((mut app, _)) = listener.accept().await {
            let mut request = Vec::new();
            while !request.ends_with(b"\r\n\r\n") {
                if app.read_buf(&mut request).await.unwrap_or(0) == 0 {
                    break;
                }
            }
            let request = String::from_utf8(request).unwrap();
            let path = request.split(' ').nth(1).unwrap_or_default().to_string();
            seen.lock().unwrap().push(request);
            let none = (
                "",
                "HTTP/1.1 404 Not Found\r\ncontent-length: 0\r\n\r\n".into(),
                vec![],
            );
            let page = pages.iter().find(|page| page.0 == path).unwrap_or(&none);
            let _ = app.write_all(page.1.as_bytes()).await;
            let _ = app.write_all(&page.2).await;
        }
    });
    let source = Source {
        list: format!("{home}/windows.txt"),
        files: home,
        key: public(&pair(1)),
        only_https: false,
    };
    (source, asked)
}
fn good(body: &[u8]) -> String {
    format!("HTTP/1.1 200 OK\r\ncontent-length: {}\r\n\r\n", body.len())
}
const ADDRESS: &str = "/windows%2Fv1.27.105%2B1800/Tiptop-Setup.exe";

struct Place(PathBuf);
impl Place {
    fn new() -> Self {
        let mut random = [0; 8];
        getrandom::fill(&mut random).unwrap();
        Self(std::env::temp_dir().join(format!("tiptop updates {}", hex(&random))))
    }
    fn count(&self) -> usize {
        fs::read_dir(&self.0).map_or(0, Iterator::count)
    }
}
impl Drop for Place {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn a_release_knows_the_macs_key_and_our_address_only() {
    let mac = include_str!("../../../../apps/mac/Config/App.xcconfig");
    let key = mac
        .lines()
        .find_map(|line| line.strip_prefix("TIPTOP_UPDATE_KEY = "));
    let ours = Source::ours();
    assert_eq!(STANDARD.encode(ours.key), key.unwrap().trim());
    assert!(
        ours.only_https
            && ours
                .list
                .starts_with("https://updates.tiptop.biskremer.com/")
    );
    assert!(
        ours.files
            .starts_with("https://github.com/BiskremMuhammad/tiptop-updates/")
    );
}

#[test]
fn only_what_our_key_signed_for_windows_counts() {
    let (ours, key) = (pair(1), public(&pair(1)));
    let text = list(1800, SETUP);
    let version = read(&sign(&ours, &text), &key).unwrap();
    assert_eq!((version.name.as_str(), version.build), ("1.27.105", 1800));
    assert_eq!(version.size, SETUP.len() as u64);
    // Later lines are for later apps.
    assert!(read(&sign(&ours, &format!("{text}urgent 1700\n")), &key).is_ok());

    assert_eq!(
        read(&sign(&pair(2), &text), &key),
        Err(Unsafe),
        "another key"
    );
    let mut changed = sign(&ours, &text);
    let place = changed.len() - 30;
    changed[place] ^= 1;
    assert_eq!(read(&changed, &key), Err(Unsafe), "changed afterwards");
    let bare = text.as_bytes();
    assert_eq!(read(bare, &key), Err(Unsafe), "no signature");
    assert_eq!(read(b"", &key), Err(Unsafe));
    let large = format!("{text}{}", " ".repeat(LARGEST_LIST));
    assert_eq!(read(&sign(&ours, &large), &key), Err(Failed), "too large");

    // Signed by us, but not for this.
    for (old, new) in [
        (PURPOSE, "tiptop windows update v2"),
        (&format!("{PURPOSE}\n")[..], ""),
        (PURPOSE, "<?xml version=\"1.0\"?><rss><channel>"),
        ("1.27.105", "1.27"),
        ("1.27.105", "1.27.105/../.."),
        ("1.27.105", "1.27.0105"),
        ("build 1800", "build -1"),
        ("build 1800", "build 99999999999"),
        ("build 1800", "build 9999999999"),
        ("build 1800", "build"),
        ("size ", "size 0"),
        (&format!("size {}", SETUP.len())[..], "size 9999999999"),
        ("sha256 ", "sha256 0"),
        (
            "version 1.27.105\nbuild 1800",
            "build 1800\nversion 1.27.105",
        ),
        ("\n", "\r\n"),
    ] {
        let other = text.replace(old, new);
        assert_ne!(other, text, "{old}");
        assert_eq!(read(&sign(&ours, &other), &key), Err(Unsafe), "{new}");
    }
    let small = text.replace(&hex(&Sha256::digest(SETUP)), &"A".repeat(64));
    assert_eq!(read(&sign(&ours, &small), &key), Err(Unsafe));
}

#[tokio::test]
async fn never_an_older_one() {
    let list = sign(&pair(1), &list(1800, SETUP));
    let (source, asked) = website(vec![("/windows.txt", good(&list), list)]).await;
    for (own, highest, is_offered) in [
        (1799, 0, true),
        // Found before, and not in yet.
        (1799, 1800, true),
        (1800, 0, false),
        (1801, 0, false),
        (1700, 1801, false),
    ] {
        let found = look(&source, own, highest).await.unwrap();
        assert_eq!(found.is_some(), is_offered, "{own} {highest}");
    }
    let asked = asked.lock().unwrap();
    let lines: Vec<&str> = asked[0].trim_end().split("\r\n").collect();
    assert_eq!(lines.len(), 3, "it says more than it has to: {lines:?}");
    assert_eq!(lines[1], "user-agent: Tiptop");
}

#[tokio::test]
async fn a_missing_or_broken_list_offers_nothing() {
    let (source, _) = website(vec![]).await;
    assert_eq!(look(&source, 1, 0).await, Ok(None), "none is out yet");
    let wrong = b"<html>".to_vec();
    for (head, problem) in [
        (good(&wrong), Unsafe),
        (
            "HTTP/1.1 500 No\r\ncontent-length: 6\r\n\r\n".into(),
            Failed,
        ),
        (
            "HTTP/1.1 302 Found\r\nlocation: /x\r\ncontent-length: 6\r\n\r\n".into(),
            Failed,
        ),
        (
            "HTTP/1.1 200 OK\r\ncontent-length: 7\r\n\r\n".into(),
            Offline,
        ),
    ] {
        let (source, _) = website(vec![("/windows.txt", head, wrong.clone())]).await;
        assert_eq!(look(&source, 1, 0).await, Err(problem));
    }
    let nobody = Source {
        list: "http://127.0.0.1:9/windows.txt".into(),
        ..source
    };
    assert_eq!(look(&nobody, 1, 0).await, Err(Offline));
    let secure = Source {
        only_https: true,
        ..nobody
    };
    assert!(look(&secure, 1, 0).await.is_err(), "plain http");
}

async fn try_to_load(pages: Vec<(&'static str, String, Vec<u8>)>) -> Result<(), UpdateError> {
    let (source, _) = website(pages).await;
    let version = parse(list(1800, SETUP).as_bytes()).unwrap();
    let place = Place::new();
    let told = Mutex::new(vec![]);
    let loaded = load(&source, &version, &place.0, |percent| {
        told.lock().unwrap().push(percent);
    })
    .await;
    let result = loaded.as_ref().map(|_| ()).map_err(|problem| *problem);
    if let Ok(loaded) = &loaded {
        assert_eq!(told.lock().unwrap().last(), Some(&100));
        assert_eq!(fs::read(loaded.folder.0.join(FILE)).unwrap(), SETUP);
    }
    drop(loaded);
    assert_eq!(place.count(), 0, "something stays behind");
    result
}

#[tokio::test]
async fn only_exactly_the_signed_file_is_kept() {
    let setup = SETUP.to_vec();
    assert_eq!(
        try_to_load(vec![(ADDRESS, good(SETUP), setup.clone())]).await,
        Ok(())
    );
    let moved = "HTTP/1.1 302 Found\r\nlocation: ";
    // In tests the address is only a path when the website is the same, so the whole one is needed.
    let (elsewhere, _) = website(vec![("/there", good(SETUP), setup.clone())]).await;
    let there = format!(
        "{moved}{}/there\r\ncontent-length: 0\r\n\r\n",
        elsewhere.files
    );
    assert_eq!(
        try_to_load(vec![(ADDRESS, there, vec![])]).await,
        Ok(()),
        "as GitHub does"
    );

    let mut other = setup.clone();
    other[5] ^= 1;
    assert_eq!(
        try_to_load(vec![(ADDRESS, good(&other), other)]).await,
        Err(Unsafe),
        "changed"
    );
    let long = [SETUP, b"!"].concat();
    assert_eq!(
        try_to_load(vec![(ADDRESS, good(&long), long)]).await,
        Err(Unsafe),
        "too long"
    );
    let short = setup[1..].to_vec();
    assert_eq!(
        try_to_load(vec![(ADDRESS, good(&short), short)]).await,
        Err(Offline),
        "too short"
    );
    let half = setup[1..].to_vec();
    assert_eq!(
        try_to_load(vec![(ADDRESS, good(SETUP), half)]).await,
        Err(Offline),
        "broke off"
    );
    assert_eq!(try_to_load(vec![]).await, Err(Failed), "not there");
}

#[tokio::test]
async fn a_circle_ends() {
    let (source, _) = website(vec![]).await;
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let home = format!("http://{}", listener.local_addr().unwrap());
    let back = home.clone();
    tokio::spawn(async move {
        while let Ok((mut app, _)) = listener.accept().await {
            let mut request = [0; 2048];
            let _ = app.read(&mut request).await;
            let to = format!(
                "HTTP/1.1 302 Found\r\nlocation: {back}/x\r\ncontent-length: 0\r\nconnection: close\r\n\r\n"
            );
            let _ = app.write_all(to.as_bytes()).await;
        }
    });
    let version = parse(list(1800, SETUP).as_bytes()).unwrap();
    let source = Source {
        files: home,
        ..source
    };
    let place = Place::new();
    assert_eq!(
        load(&source, &version, &place.0, |_| ()).await.err(),
        Some(Failed)
    );
}

/// Between the check and the start.
#[tokio::test]
async fn nobody_can_swap_it_or_put_something_beside_it() {
    let (source, _) = website(vec![(ADDRESS, good(SETUP), SETUP.to_vec())]).await;
    let version = parse(list(1800, SETUP).as_bytes()).unwrap();
    let place = Place::new();
    let loaded = load(&source, &version, &place.0, |_| ())
        .await
        .ok()
        .unwrap();
    let file = loaded.folder.0.join(FILE);
    #[cfg(windows)]
    {
        assert!(fs::write(&file, b"other").is_err(), "it can be written");
        assert!(fs::remove_file(&file).is_err(), "it can be deleted");
        assert!(
            fs::rename(&file, place.0.join("x")).is_err(),
            "it can be renamed"
        );
        assert!(
            fs::rename(&loaded.folder.0, place.0.join("y")).is_err(),
            "its folder can be renamed"
        );
    }
    #[cfg(not(windows))]
    {
        fs::write(&file, b"other").unwrap();
        assert_eq!(loaded.check(), Err(Unsafe));
        fs::write(&file, SETUP).unwrap();
    }
    assert_eq!(loaded.check(), Ok(()));
    fs::write(loaded.folder.0.join("version.dll"), b"x").unwrap();
    assert_eq!(loaded.check(), Err(Unsafe), "a library beside it");
}
