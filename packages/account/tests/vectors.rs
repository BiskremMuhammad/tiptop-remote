//! Checks the crate against `account-v1.json` alone, the way every other language does.
use base64::{Engine, prelude::BASE64_STANDARD};
use serde::Deserialize;
use serde_json::Value;
use tiptop_account::*;

fn file() -> Value {
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../protocol/vectors/account-v1.json"
    );
    serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap()
}

fn bytes(value: &Value) -> Vec<u8> {
    BASE64_STANDARD.decode(value.as_str().unwrap()).unwrap()
}

fn array<const N: usize>(value: &Value) -> [u8; N] {
    bytes(value).try_into().unwrap()
}

fn list(value: &Value) -> &Vec<Value> {
    value.as_array().unwrap()
}

fn account(file: &Value) -> Id {
    Id::deserialize(&file["account"]).unwrap()
}

#[test]
fn devices() {
    let file = file();
    for device in list(&file["devices"]) {
        let record = Record::read(&bytes(&device["record"])).unwrap();
        assert_eq!(record.viewer_key, array(&device["viewerKey"]));
        assert_eq!(record.device_key, array(&device["deviceKey"]));
        assert_eq!(record.id().to_string(), device["id"]);
    }
}

#[test]
fn logs_that_are_right() {
    let file = file();
    for case in list(&file["logs"]) {
        let entries = Vec::<Entry>::deserialize(&case["entries"]).unwrap();
        for (entry, hash) in entries.iter().zip(list(&case["hashes"])) {
            assert_eq!(entry.hash(), array(hash));
        }
        let log = AccountLog::read(account(&file), entries).unwrap();
        let devices: Vec<String> = log
            .devices()
            .iter()
            .map(|device| device.id.to_string())
            .collect();
        assert_eq!(
            serde_json::to_value(devices).unwrap(),
            case["devices"],
            "{}",
            case["name"]
        );
        assert_eq!(log.recovery_key(), Some(&array(&case["recoveryKey"])));
        assert_eq!(log.head(), array(&case["head"]));
    }
}

#[test]
fn logs_that_are_wrong() {
    let file = file();
    for case in list(&file["refused"]) {
        let mut entries = Vec::<Entry>::deserialize(&case["entries"]).unwrap();
        let bad = entries.pop().unwrap();
        assert_eq!(entries.len() as u64, case["at"]);
        let mut log = AccountLog::read(account(&file), entries).unwrap();
        let before = log.clone();
        let refusal = log.append(bad).unwrap_err();
        assert_eq!(refusal.code(), case["reason"], "{}", case["name"]);
        assert_eq!(refusal.needs_update(), case["needsUpdate"]);
        assert_eq!(log, before, "a refused entry changes nothing");
    }
}

#[test]
fn joining() {
    let file = file();
    let join = &file["join"];
    let (nonce, record) = (array(&join["nonce"]), bytes(&join["record"]));
    let commit = join_commit(&nonce, &record);
    assert_eq!(commit, array(&join["commit"]));
    let (answer, head) = (array(&join["answer"]), array(&join["head"]));
    assert_eq!(
        join_code(account(&file), &commit, &answer, &head, &nonce, &record),
        join["code"]
    );
}

#[test]
fn a_new_device_accepts_only_a_log_that_goes_on_from_the_head_it_was_shown() {
    let file = file();
    let entries = Vec::<Entry>::deserialize(&file["logs"][0]["entries"]).unwrap();
    let hashes: Vec<Hash> = entries.iter().map(Entry::hash).collect();
    let phone = bytes(&file["devices"][1]["record"]);
    let mac = bytes(&file["devices"][0]["record"]);
    let log = AccountLog::read(account(&file), entries[..2].to_vec()).unwrap();
    assert!(log.continues(&hashes[0], &phone));
    assert!(!log.continues(&hashes[1], &phone), "added before the head");
    assert!(!log.continues(&[9; 32], &phone), "a head that isn't in it");
    assert!(
        !log.continues(&hashes[0], &mac),
        "started it, but wasn't added"
    );
    let removed = AccountLog::read(account(&file), entries[..5].to_vec()).unwrap();
    assert!(
        !removed.continues(&hashes[0], &phone),
        "added, then removed"
    );
}

#[test]
fn recovery_codes() {
    let file = file();
    let recovery = &file["recovery"];
    let code = RecoveryCode::read(recovery["code"].as_str().unwrap()).unwrap();
    assert_eq!(code.groups().join("-"), recovery["shown"]);
    assert_eq!(code.key().public(), array(&recovery["publicKey"]));
    for typed in list(&recovery["typed"]) {
        assert!(
            RecoveryCode::read(typed.as_str().unwrap()) == Some(code.clone()),
            "{typed}"
        );
    }
    for typed in list(&recovery["notCodes"]) {
        assert!(
            RecoveryCode::read(typed.as_str().unwrap()).is_none(),
            "{typed}"
        );
    }
    let message = b"anything";
    assert!(verify(
        &code.key().public(),
        message,
        &code.key().sign(message)
    ));
    assert!(!format!("{code:?}").contains("7K3QD"));
}

#[test]
fn new_recovery_codes_use_the_whole_alphabet() {
    let code = RecoveryCode::new(&std::array::from_fn(|i| i as u8 * 9));
    assert!(RecoveryCode::read(&code.groups().join("-")) == Some(code));
}

#[test]
fn messages_for_the_server() {
    let file = file();
    let messages = &file["messages"];
    let (host, nonce) = (
        messages["host"].as_str().unwrap(),
        array(&messages["nonce"]),
    );
    for (name, message) in [
        (
            "signin",
            signin_message(host, &nonce, &bytes(&messages["record"])),
        ),
        ("token", token_message(host, &nonce)),
        ("delete", delete_message(host, &nonce, account(&file))),
        (
            "takeOffGoogle",
            take_off_message(host, &nonce, account(&file), "google"),
        ),
    ] {
        let expected = &messages[name];
        assert_eq!(message, bytes(&expected["message"]), "{name}");
        assert!(verify(
            &array(&expected["key"]),
            &message,
            &array(&expected["signature"])
        ));
    }
}
