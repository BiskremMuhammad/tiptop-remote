//! The program itself, with settings from the environment as on our machine.
mod common;
use common::{base64, new_database};
use std::{
    ops::Deref,
    path::{Path, PathBuf},
    process::{Command, Output, Stdio},
    time::Duration,
};

const NO_NEW: (&str, &str) = ("TIPTOP_NO_NEW_ACCOUNTS", "1");

/// Deleted at the end, also when the test fails.
struct Temporary(PathBuf);

impl Deref for Temporary {
    type Target = Path;
    fn deref(&self) -> &Path {
        &self.0
    }
}

impl Drop for Temporary {
    fn drop(&mut self) {
        for end in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{}{end}", self.0.display()));
        }
    }
}

fn program() -> Command {
    let mut program = Command::new(env!("CARGO_BIN_EXE_tiptop-server"));
    program
        .env_clear()
        .env("TIPTOP_HOST", "accounts.test")
        .env("TIPTOP_GOOGLE_CLIENT_IDS", "our-app");
    program
}

/// Runs it until it answers, and returns what it logged.
fn run(database: &Path, settings: &[(&str, &str)]) -> String {
    let free = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let address = free.local_addr().unwrap();
    drop(free);
    let mut server = program()
        .env("TIPTOP_LISTEN", address.to_string())
        .env("TIPTOP_DATABASE", database)
        .envs(settings.iter().copied())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let health = || {
        let answer = ureq::get(format!("http://{address}/v1/health")).call();
        answer.is_ok_and(|answer| answer.status() == 200)
    };
    let mut works = false;
    for _ in 0..6000 {
        works = health();
        if works || server.try_wait().unwrap().is_some() {
            break;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    let _ = server.kill();
    let Output { stdout, stderr, .. } = server.wait_with_output().unwrap();
    let logged = String::from_utf8([stdout, stderr].concat()).unwrap();
    assert!(works, "{logged}");
    logged
}

/// Whether the database was ever used with a key.
fn has_key(database: &Path) -> bool {
    let db = rusqlite::Connection::open(database).unwrap();
    let query = "SELECT EXISTS (SELECT 1 FROM address_key)";
    db.query_row(query, [], |row| row.get(0)).unwrap()
}

fn with<'a>(state: &[(&'a str, &'a str)], key: &'a str) -> Vec<(&'a str, &'a str)> {
    let mut settings = state.to_vec();
    settings.push(("TIPTOP_ADDRESS_KEY", key));
    settings
}

#[test]
fn the_address_key_counts_whether_anybody_can_start_an_account_or_not() {
    let text = base64([0xA7; 32]);
    let matches = "Apple and Google open the same account for the same address";
    let states = [
        &[][..],
        &[NO_NEW],
        &[("TIPTOP_NO_NEW_ACCOUNTS", "0")],
        &[("TIPTOP_NO_NEW_ACCOUNTS", "")],
    ];
    let database = Temporary(new_database());
    let odd = &text[1..];
    for state in states {
        let logged = run(&database, &with(state, odd));
        assert!(logged.contains("isn't 32 bytes in base64"), "{logged}");
        assert!(!logged.contains(matches), "{logged}");
        assert!(!logged.contains(odd), "the key is in the log");
        assert!(!has_key(&database));
    }
    // One after the other on the same database, as when accounts are opened and closed.
    for state in states {
        let logged = run(&database, &with(state, &text));
        assert!(logged.contains(matches), "{logged}");
        assert!(!logged.contains("ignored"), "{logged}");
        assert!(!logged.contains(&text), "the key is in the log");
        assert_eq!(
            logged.contains("no new accounts"),
            state.contains(&NO_NEW),
            "{logged}"
        );
        assert!(has_key(&database));
    }
}

/// A key that doesn't work must not keep the server from running.
#[test]
fn notifications_need_a_whole_key_from_apple() {
    let random = aws_lc_rs::rand::SystemRandom::new();
    let kind = &aws_lc_rs::signature::ECDSA_P256_SHA256_FIXED_SIGNING;
    let key = aws_lc_rs::signature::EcdsaKeyPair::generate_pkcs8(kind, &random).unwrap();
    let right = base64(&key);
    let set = |team, id, key| {
        [
            ("TIPTOP_PUSH_TEAM_ID", team),
            ("TIPTOP_PUSH_KEY_ID", id),
            ("TIPTOP_PUSH_KEY", key),
        ]
    };
    let (team, id) = ("TEAM000001", "KEY0000001");
    let (nobody, broken) = ("nobody is notified when", "TIPTOP_PUSH_KEY aren't");
    let odd = base64([7; 32]);
    let database = Temporary(new_database());
    let logged = run(&database, &[]);
    assert!(
        logged.contains(nobody) && !logged.contains(broken),
        "{logged}"
    );
    for wrong in [
        set(team, id, ""),
        set(team, "", &right),
        set("", id, &right),
        set("two\nlines", id, &right),
        set(team, id, "odd"),
        set(team, id, &right[..right.len() / 2]),
        set(team, id, &odd),
    ] {
        let logged = run(&database, &wrong);
        assert!(
            logged.contains(nobody) && logged.contains(broken),
            "{logged}"
        );
        assert!(!logged.contains(&right[..40]), "the key is in the log");
    }
    let logged = run(&database, &set(team, id, &right));
    assert!(
        !logged.contains(nobody) && !logged.contains(broken),
        "{logged}"
    );
    assert!(!logged.contains(&right[..40]), "the key is in the log");
}

#[test]
fn notifications_need_a_whole_key_from_google() {
    let right = base64(common::keys::google().1);
    let set = |project, account, id, key| {
        [
            ("TIPTOP_GOOGLE_PUSH_PROJECT", project),
            ("TIPTOP_GOOGLE_PUSH_ACCOUNT", account),
            ("TIPTOP_GOOGLE_PUSH_KEY_ID", id),
            ("TIPTOP_GOOGLE_PUSH_KEY", key),
        ]
    };
    let (project, id) = ("our-project", "0123abc");
    let account = "ringer@our-project.iam.gserviceaccount.com";
    let (nobody, broken) = ("nobody is notified when", "TIPTOP_GOOGLE_PUSH_PROJECT, ");
    let apples = base64(common::keys::ec_key().as_bytes());
    let database = Temporary(new_database());
    for wrong in [
        set(project, account, id, ""),
        set(project, account, "", &right),
        set(project, "", id, &right),
        set("", account, id, &right),
        // Another project's account, and something that would change where a message goes.
        set("other-project", account, id, &right),
        set(
            "our-project/x",
            "ringer@our-project/x.iam.gserviceaccount.com",
            id,
            &right,
        ),
        set(project, account, id, "odd"),
        set(project, account, id, &right[..right.len() / 2]),
        set(project, account, id, &apples),
    ] {
        let logged = run(&database, &wrong);
        assert!(
            logged.contains(nobody) && logged.contains(broken),
            "{logged}"
        );
        assert!(!logged.contains(&right[40..80]), "the key is in the log");
    }
    let logged = run(&database, &set(project, account, id, &right));
    assert!(
        !logged.contains(nobody) && !logged.contains(broken),
        "{logged}"
    );
    assert!(!logged.contains(&right[40..80]), "the key is in the log");
}

/// It lets anyone sign in as anyone, with any address.
#[test]
fn the_test_provider_never_runs_next_to_real_ones() {
    let database = new_database();
    let mut server = program();
    server
        .arg("--test-provider")
        .env("TIPTOP_LISTEN", "127.0.0.1:0")
        .env("TIPTOP_DATABASE", &database);
    let Output { status, stderr, .. } = server.output().unwrap();
    assert!(!status.success());
    assert!(String::from_utf8_lossy(&stderr).contains("Never run it"));
    assert!(!database.exists());
}
