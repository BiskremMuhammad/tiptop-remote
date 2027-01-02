//! `POST /v1/note` on a real server. The form itself is tested in `src/note.rs`, with the examples of the protocol.
mod common;
use common::*;
use serde_json::{Value, json};
use std::{fs, path::Path};

/// The Monday of the last whole week, asked from SQLite, so that it isn't our own sum again.
fn week() -> String {
    monday(7)
}

/// The Monday of this week, less so many days.
fn monday(less: u32) -> String {
    let db = rusqlite::Connection::open_in_memory().unwrap();
    let query = format!("SELECT date('now', '-6 days', 'weekday 1', '-{less} days')");
    db.query_row(&query, [], |row| row.get(0)).unwrap()
}

fn note() -> Value {
    json!({"note": 1, "week": week(), "kind": "ios", "app": "newest", "opened": 3, "worked": 3, "lost": 0,
        "failed": {"noAnswer": 0, "line": 0, "notAllowed": 0, "noPicture": 0, "pin": 0, "version": 0, "other": 0},
        "minutes": 30, "days": 2, "computers": {"mac": true, "windows": false}, "used": {}, "firstNote": true, "firstInBlock": true})
}

async fn open() -> Server {
    // Each caller says an address of its own.
    Server::start_with(|config| {
        config.weekly_note = true;
        config.behind_proxy = true;
    })
    .await
}

async fn send(server: &Server, from: &str, note: impl ToString) -> (u16, Value) {
    server
        .send_raw(
            "POST",
            "note",
            &[("x-forwarded-for", from)],
            note.to_string(),
        )
        .await
}

fn running(database: &Path) -> Option<Value> {
    let text = fs::read_to_string(database.with_extension("note.json")).ok()?;
    Some(serde_json::from_str(&text).unwrap())
}

fn clear(database: &Path) {
    for end in ["note.json", "note-weeks.json", "db-wal", "db-shm", "db"] {
        let _ = fs::remove_file(database.with_extension(end));
    }
}

#[tokio::test]
async fn without_the_setting_there_is_no_entrance() {
    let server = Server::start().await;
    let nowhere = server
        .send_raw("POST", "nothing-here", &[], String::new())
        .await;
    assert_eq!(
        server
            .send_raw("POST", "note", &[], note().to_string())
            .await,
        nowhere
    );
    assert_eq!(nowhere.0, 404);
}

#[tokio::test]
async fn an_address_has_three_and_an_ipv6_customer_is_one_address() {
    let server = open().await;
    for _ in 0..3 {
        // A wrong one takes nothing from them.
        assert_eq!(send(&server, "192.0.2.1", "{}").await.0, 400);
        assert_eq!(send(&server, "192.0.2.1", note()).await, (OK, json!({})));
    }
    assert_eq!(send(&server, "192.0.2.1", note()).await.0, 429);
    assert_eq!(send(&server, "192.0.2.2", note()).await.0, OK);
    for end in 1..=3 {
        assert_eq!(
            send(&server, &format!("2001:db8:0:1::{end}"), note())
                .await
                .0,
            OK
        );
    }
    assert_eq!(send(&server, "2001:db8:0:1:9::", note()).await.0, 429);
    assert_eq!(send(&server, "2001:db8:0:2::1", note()).await.0, OK);
    clear(&server.stop().await);
}

#[tokio::test]
async fn refuses_who_says_who_they_are_what_is_too_long_and_another_week() {
    let server = open().await;
    let from = ("x-forwarded-for", "192.0.2.1");
    for header in [
        ("authorization", "Bearer x"),
        ("authorization", ""),
        ("cookie", "a=b"),
    ] {
        let answer = server
            .send_raw("POST", "note", &[from, header], note().to_string())
            .await;
        assert_eq!(answer, (400, json!({"error": "malformed"})), "{header:?}");
    }
    let long = format!("{}{}", note(), " ".repeat(1024));
    assert_eq!(send(&server, "192.0.2.1", long).await.0, 413);
    assert_eq!(
        server
            .send_raw("GET", "note", &[from], String::new())
            .await
            .0,
        405
    );
    for other in [&monday(0), &monday(14), &monday(6), "", "today"] {
        let mut note = note();
        note["week"] = other.into();
        assert_eq!(send(&server, "192.0.2.1", note).await.0, 400, "{other}");
    }
    // None of them counted.
    for _ in 0..3 {
        assert_eq!(send(&server, "192.0.2.1", note()).await.0, OK);
    }
    clear(&server.stop().await);
}

#[tokio::test]
async fn is_added_up_beside_the_database_and_in_no_copy_of_it() {
    let server = open().await;
    let database = server.database.clone();
    for caller in 1..=4 {
        assert_eq!(
            send(&server, &format!("192.0.2.{caller}"), note()).await.0,
            OK
        );
    }
    assert_eq!(running(&database), None);
    assert_eq!(send(&server, "192.0.2.5", note()).await.0, OK);
    assert_eq!(send(&server, "192.0.2.6", note()).await.0, OK);
    let sums = running(&database).unwrap();
    assert_eq!(
        (&sums["week"], &sums["all"]["notes"], &sums["ios"]["opened"]),
        (&json!(week()), &json!(5), &json!(15))
    );
    // Stopping writes nothing: the sixth would be seen by comparing.
    assert_eq!(server.stop().await, database);
    assert_eq!(running(&database).unwrap(), sums);

    let copies = std::env::temp_dir().join(format!("tiptop-note-copy-{}", std::process::id()));
    fs::create_dir(&copies).unwrap();
    tiptop_server::Store::backup(&database, &copies.join("copy.db")).unwrap();
    let names: Vec<_> = fs::read_dir(&copies)
        .unwrap()
        .map(|file| file.unwrap().file_name())
        .collect();
    assert_eq!(names, ["copy.db"]);
    for file in [&database, &copies.join("copy.db")] {
        let bytes = fs::read(file).unwrap();
        for word in ["firstInBlock", "192.0.2."] {
            assert!(
                !bytes
                    .windows(word.len())
                    .any(|part| part == word.as_bytes()),
                "{word} in {}",
                file.display()
            );
        }
    }
    fs::remove_dir_all(&copies).unwrap();
    clear(&database);
}

/// What is remembered of a note stays for hours. Whoever sends from very many addresses may only keep notes away by it, never people.
#[tokio::test]
async fn whoever_fills_the_notes_table_locks_nobody_out() {
    let server = Server::start_with(|config| {
        config.weekly_note = true;
        config.behind_proxy = true;
        config.note_callers = 3;
    })
    .await;
    for caller in 1..=3 {
        assert_eq!(
            send(&server, &format!("2001:db8:0:{caller}::1"), note())
                .await
                .0,
            OK
        );
    }
    assert_eq!(send(&server, "2001:db8:0:4::1", note()).await.0, 429);
    for new in ["2001:db8:0:4::1", "192.0.2.9"] {
        let from = [("x-forwarded-for", new)];
        assert_eq!(
            server
                .send_raw("POST", "challenge", &from, String::new())
                .await
                .0,
            OK
        );
    }
    clear(&server.stop().await);
}
