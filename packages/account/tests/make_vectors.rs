//! Makes `packages/protocol/vectors/account-v1.json` from fixed keys, and fails when the file differs.
//! After changing the contract: `UPDATE_VECTORS=1 cargo test -p tiptop-account`.
use base64::{Engine, prelude::BASE64_STANDARD};
use p256::ecdsa::{self, SigningKey, signature::Signer};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use tiptop_account::*;

const ABOUT: &str = "Bytes are standard base64, ids lowercase hex. ECDSA signatures differ from one library to the next, so check \
    them instead of comparing. Every log in `logs` must be accepted whole. In `refused`, every entry before `at` must be \
    accepted and the one at `at` refused; `needsUpdate` says whether to ask for an update instead of warning.";
const TIME: i64 = 1_798_000_000_000;

fn base64(bytes: impl AsRef<[u8]>) -> String {
    BASE64_STANDARD.encode(bytes)
}

struct Pair(SigningKey);

impl Pair {
    /// A private key of 32 equal bytes.
    fn new(byte: u8) -> Self {
        Pair(SigningKey::from_slice(&[byte; 32]).unwrap())
    }
    fn public(&self) -> Key {
        self.0
            .verifying_key()
            .to_sec1_point(false)
            .as_bytes()
            .try_into()
            .unwrap()
    }
    fn sign(&self, message: &[u8]) -> Signature {
        let signature: ecdsa::Signature = self.0.sign(message);
        signature.to_bytes().into()
    }
    fn entry(&self, body: Vec<u8>) -> Entry {
        Entry {
            signer: self.public(),
            signature: self.sign(&entry_message(&body)),
            body,
        }
    }
    fn private(&self) -> String {
        base64(self.0.to_bytes())
    }
}

/// The same signature with the other of its two valid `s` values. Apple's and Windows' libraries make either.
fn flipped(mut entry: Entry) -> Entry {
    let signature = ecdsa::Signature::from_slice(&entry.signature).unwrap();
    let (r, s) = signature.split_scalars();
    entry.signature = ecdsa::Signature::from_scalars(*r, -*s)
        .unwrap()
        .to_bytes()
        .into();
    entry
}

struct Dev {
    label: &'static str,
    viewer: Pair,
    device: Pair,
    record: Vec<u8>,
}

impl Dev {
    fn new(
        label: &'static str,
        seed: u8,
        name: &str,
        platform: Platform,
        look: Option<&str>,
    ) -> Self {
        let (viewer, device) = (Pair::new(seed), Pair::new(seed + 1));
        let record = Record {
            viewer_key: viewer.public(),
            device_key: device.public(),
            name: name.into(),
            platform,
            look: look.map(Into::into),
        };
        Dev {
            label,
            record: record.write().unwrap(),
            viewer,
            device,
        }
    }
    fn id(&self) -> Id {
        Id::of(&self.device.public())
    }
    fn json(&self) -> Value {
        json!({
            "label": self.label,
            "viewerPrivateKey": self.viewer.private(),
            "viewerKey": base64(self.viewer.public()),
            "devicePrivateKey": self.device.private(),
            "deviceKey": base64(self.device.public()),
            "record": base64(&self.record),
            "id": self.id(),
        })
    }
}

fn append(log: &mut AccountLog, signer: &Pair, change: Change) {
    let entry = signer.entry(log.write(&change, TIME + log.entries().len() as i64 * 1000));
    log.append(entry).unwrap();
}

/// The JSON with some fields changed. Null takes a field out. Sorted, so the bytes never depend on serde_json's features.
fn altered(json: Vec<u8>, changes: Value) -> Vec<u8> {
    let mut fields: BTreeMap<String, Value> = serde_json::from_slice(&json).unwrap();
    for (name, value) in changes.as_object().unwrap() {
        match value {
            Value::Null => fields.remove(name),
            _ => fields.insert(name.clone(), value.clone()),
        };
    }
    serde_json::to_vec(&fields).unwrap()
}

fn record_with(record: &[u8], changes: Value) -> Vec<u8> {
    altered(record.to_vec(), changes)
}

fn log_json(name: &str, log: &AccountLog) -> Value {
    json!({
        "name": name,
        "entries": log.entries(),
        "hashes": log.entries().iter().map(|entry| base64(entry.hash())).collect::<Vec<_>>(),
        "devices": log.devices().iter().map(|device| device.id).collect::<Vec<_>>(),
        "recoveryKey": base64(log.recovery_key().unwrap()),
        "head": base64(log.head()),
    })
}

fn make() -> Value {
    let account: Id = "000102030405060708090a0b0c0d0e0f".parse().unwrap();
    let mac = Dev::new(
        "mac",
        0x11,
        "Sam's MacBook Pro",
        Platform::Mac,
        Some("laptop-pro"),
    );
    let phone = Dev::new("phone", 0x21, "Téléphone 📱", Platform::Ios, None);
    let windows = Dev::new(
        "windows",
        0x31,
        "DESKTOP-7F3K",
        Platform::Windows,
        Some("tower"),
    );
    let android = Dev::new("android", 0x41, "", Platform::Android, None);
    // 48 scalars that each take two UTF-16 units and four bytes.
    let linux = Dev::new(
        "linux",
        0x51,
        &"🖥".repeat(48),
        Platform::Linux,
        Some("twenty-four-letters-long"),
    );
    let (stranger, second, third) = (Pair::new(0x61), Pair::new(0x62), Pair::new(0x63));

    let code = RecoveryCode::read("7K3QD-M0V9X-2BTRA-H4WZ8-E1NPC").unwrap();
    let recovery = code.key();
    let recovery_pair = |log: &AccountLog, change: Change| {
        let body = log.write(&change, TIME);
        Entry {
            signature: recovery.sign(&entry_message(&body)),
            signer: recovery.public(),
            body,
        }
    };

    // Logs that must be accepted.
    let started = {
        let mut log = AccountLog::new(account);
        append(
            &mut log,
            &mac.viewer,
            Change::Start {
                record: &mac.record,
                recovery_key: &recovery.public(),
            },
        );
        log
    };
    let two = {
        let mut log = started.clone();
        append(
            &mut log,
            &mac.viewer,
            Change::Add {
                record: &phone.record,
            },
        );
        log
    };
    let every_action = {
        let mut log = two.clone();
        append(
            &mut log,
            &phone.viewer,
            Change::Add {
                record: &windows.record,
            },
        );
        append(
            &mut log,
            &windows.viewer,
            Change::Remove { device: mac.id() },
        );
        append(
            &mut log,
            &phone.device,
            Change::Remove { device: phone.id() },
        ); // signs itself out
        append(
            &mut log,
            &windows.viewer,
            Change::Add {
                record: &mac.record,
            },
        ); // comes back
        append(
            &mut log,
            &mac.viewer,
            Change::Recovery {
                recovery_key: &second.public(),
            },
        );
        let recover = Change::Recover {
            record: &android.record,
            recovery_key: &third.public(),
        };
        append(&mut log, &second, recover);
        append(
            &mut log,
            &android.viewer,
            Change::Add {
                record: &phone.record,
            },
        );
        append(
            &mut log,
            &phone.viewer,
            Change::Add {
                record: &linux.record,
            },
        );
        log
    };
    let emptied = {
        let mut log = started.clone();
        append(&mut log, &mac.device, Change::Remove { device: mac.id() });
        let recover = Change::Recover {
            record: &mac.record,
            recovery_key: &second.public(),
        };
        log.append(recovery_pair(&log, recover)).unwrap();
        log
    };
    let odd_but_right = {
        let mut log = started.clone();
        let body = altered(
            log.write(
                &Change::Add {
                    record: &phone.record,
                },
                0,
            ),
            json!({ "later": "é \\ \u{1} 🖥", "other": -7, "third": true }),
        );
        let entry = mac.viewer.entry(body);
        log.append(entry).unwrap();
        for device in [&windows, &linux] {
            let entry = mac.viewer.entry(log.write(
                &Change::Add {
                    record: &device.record,
                },
                -1,
            ));
            // One of each kind, whichever the library made first.
            log.append(if device.label == "linux" {
                flipped(entry)
            } else {
                entry
            })
            .unwrap();
        }
        let look = record_with(&android.record, json!({ "look": "never-seen", "later": 1 }));
        append(&mut log, &mac.viewer, Change::Add { record: &look });
        log
    };
    let full = {
        let mut log = started.clone();
        for seed in 1..MAX_DEVICES as u8 {
            let mut key = [0xa0; 32];
            key[31] = seed;
            let viewer = Pair(SigningKey::from_slice(&key).unwrap());
            key[30] = 1;
            let device = Pair(SigningKey::from_slice(&key).unwrap());
            let record = Record {
                viewer_key: viewer.public(),
                device_key: device.public(),
                name: format!("{seed}"),
                platform: Platform::Mac,
                look: None,
            };
            append(
                &mut log,
                &mac.viewer,
                Change::Add {
                    record: &record.write().unwrap(),
                },
            );
        }
        log
    };

    // Logs that must be refused: a good one, then one bad entry.
    let mut refused: Vec<Value> = vec![];
    let mut refuse = |name: &str, log: &AccountLog, entry: Entry, reason: Refusal| {
        assert_eq!(log.clone().append(entry.clone()), Err(reason), "{name}");
        let mut entries = log.entries().to_vec();
        entries.push(entry);
        refused.push(json!({
            "name": name,
            "at": log.entries().len(),
            "reason": reason.code(),
            "needsUpdate": reason.needs_update(),
            "entries": entries,
        }));
    };
    let empty = AccountLog::new(account);
    let start = empty.write(
        &Change::Start {
            record: &mac.record,
            recovery_key: &recovery.public(),
        },
        TIME,
    );
    let add_to = |log: &AccountLog| {
        log.write(
            &Change::Add {
                record: &windows.record,
            },
            TIME,
        )
    };
    let add = add_to(&two);
    let add_record = |record: &[u8]| mac.viewer.entry(two.write(&Change::Add { record }, TIME));
    let remove_phone = two.write(&Change::Remove { device: phone.id() }, TIME);

    let alter = |changes: Value| mac.viewer.entry(altered(add.clone(), changes));
    refuse(
        "a newer version",
        &two,
        alter(json!({ "version": 2 })),
        Refusal::Version,
    );
    refuse(
        "a newer version with other fields",
        &two,
        mac.viewer.entry(br#"{"version":2,"kind":"add"}"#.to_vec()),
        Refusal::Version,
    );
    refuse(
        "an unknown action",
        &two,
        alter(json!({ "action": "rename" })),
        Refusal::Action,
    );
    refuse(
        "another account",
        &two,
        alter(json!({ "account": "ff0102030405060708090a0b0c0d0e0f" })),
        Refusal::Account,
    );
    refuse(
        "the account in capitals",
        &two,
        alter(json!({ "account": "000102030405060708090A0B0C0D0E0F" })),
        Refusal::Account,
    );
    refuse(
        "a skipped entry",
        &two,
        alter(json!({ "sequence": 3 })),
        Refusal::Sequence,
    );
    refuse(
        "a repeated entry",
        &two,
        two.entries()[1].clone(),
        Refusal::Sequence,
    );
    refuse(
        "a different history",
        &two,
        alter(json!({ "previous": base64(started.head()) })),
        Refusal::Previous,
    );
    refuse(
        "a history that starts elsewhere",
        &empty,
        mac.viewer.entry(altered(
            start.clone(),
            json!({ "previous": base64([1; 32]) }),
        )),
        Refusal::Previous,
    );
    refuse(
        "a second start",
        &two,
        mac.viewer.entry(two.write(
            &Change::Start {
                record: &windows.record,
                recovery_key: &second.public(),
            },
            TIME,
        )),
        Refusal::Start,
    );
    refuse(
        "no start",
        &empty,
        mac.viewer.entry(add_to(&empty)),
        Refusal::Start,
    );

    let mut changed = mac.viewer.entry(add.clone());
    changed.body = altered(changed.body, json!({ "time": 1 }));
    refuse(
        "a body changed after signing",
        &two,
        changed,
        Refusal::Signature,
    );
    let mut unlabelled = mac.viewer.entry(add.clone());
    unlabelled.signature = mac.viewer.sign(&add);
    refuse(
        "a signature without the label",
        &two,
        unlabelled,
        Refusal::Signature,
    );
    let mut borrowed = stranger.entry(add.clone());
    borrowed.signer = mac.viewer.public();
    refuse(
        "someone else's signature under a listed key",
        &two,
        borrowed,
        Refusal::Signature,
    );
    let mut zero = mac.viewer.entry(add.clone());
    zero.signature = [0; 64];
    refuse("a signature of zeros", &two, zero, Refusal::Signature);

    refuse(
        "add signed by a stranger",
        &two,
        stranger.entry(add.clone()),
        Refusal::Signer,
    );
    refuse(
        "add signed by the new device itself",
        &two,
        windows.viewer.entry(add.clone()),
        Refusal::Signer,
    );
    refuse(
        "add signed by a device key, which needs no person",
        &two,
        mac.device.entry(add.clone()),
        Refusal::Signer,
    );
    refuse(
        "add signed by the recovery key",
        &two,
        Entry {
            signer: recovery.public(),
            signature: recovery.sign(&entry_message(&add)),
            body: add.clone(),
        },
        Refusal::Signer,
    );
    let removed = {
        let mut log = two.clone();
        append(&mut log, &mac.viewer, Change::Remove { device: phone.id() });
        log
    };
    refuse(
        "add signed by a removed device",
        &removed,
        phone.viewer.entry(add_to(&removed)),
        Refusal::Signer,
    );
    refuse(
        "start signed by another key than the new device's",
        &empty,
        stranger.entry(start.clone()),
        Refusal::Signer,
    );
    refuse(
        "start signed by the new device's device key",
        &empty,
        mac.device.entry(start.clone()),
        Refusal::Signer,
    );
    refuse(
        "remove signed by another device's device key",
        &two,
        mac.device.entry(remove_phone.clone()),
        Refusal::Signer,
    );
    refuse(
        "remove signed by a stranger",
        &two,
        stranger.entry(remove_phone.clone()),
        Refusal::Signer,
    );
    let new_code = two.write(
        &Change::Recovery {
            recovery_key: &second.public(),
        },
        TIME,
    );
    refuse(
        "recovery signed by a device key",
        &two,
        mac.device.entry(new_code.clone()),
        Refusal::Signer,
    );
    refuse(
        "recovery signed by the recovery key",
        &two,
        Entry {
            signer: recovery.public(),
            signature: recovery.sign(&entry_message(&new_code)),
            body: new_code,
        },
        Refusal::Signer,
    );
    let recover = Change::Recover {
        record: &android.record,
        recovery_key: &second.public(),
    };
    refuse(
        "recover signed by a device",
        &two,
        mac.viewer.entry(two.write(&recover, TIME)),
        Refusal::Signer,
    );
    let replaced = {
        let mut log = two.clone();
        append(
            &mut log,
            &mac.viewer,
            Change::Recovery {
                recovery_key: &third.public(),
            },
        );
        log
    };
    refuse(
        "recover signed by an old recovery key",
        &replaced,
        recovery_pair(&replaced, recover),
        Refusal::Signer,
    );

    refuse(
        "a device that is on the list",
        &two,
        add_record(&phone.record),
        Refusal::KeyInUse,
    );
    let keys = |viewer: &Pair, device: &Pair| {
        record_with(
            &windows.record,
            json!({ "viewerKey": base64(viewer.public()), "deviceKey": base64(device.public()) }),
        )
    };
    refuse(
        "a listed viewer key with a new device key",
        &two,
        add_record(&keys(&phone.viewer, &windows.device)),
        Refusal::KeyInUse,
    );
    refuse(
        "a listed device key with a new viewer key",
        &two,
        add_record(&keys(&windows.viewer, &phone.device)),
        Refusal::KeyInUse,
    );
    refuse(
        "a listed device key as a viewer key",
        &two,
        add_record(&keys(&phone.device, &windows.device)),
        Refusal::KeyInUse,
    );
    refuse(
        "a listed viewer key as a device key",
        &two,
        add_record(&keys(&windows.viewer, &mac.viewer)),
        Refusal::KeyInUse,
    );
    refuse(
        "recover with a device that is on the list",
        &two,
        recovery_pair(
            &two,
            Change::Recover {
                record: &phone.record,
                recovery_key: &second.public(),
            },
        ),
        Refusal::KeyInUse,
    );

    refuse(
        "one key in both roles",
        &two,
        add_record(&keys(&windows.viewer, &windows.viewer)),
        Refusal::Record,
    );
    let bad = |changes: Value| add_record(&record_with(&windows.record, changes));
    refuse(
        "an unknown platform",
        &two,
        bad(json!({ "platform": "toaster" })),
        Refusal::Record,
    );
    refuse(
        "a name of 49 scalars",
        &two,
        bad(json!({ "name": "a".repeat(49) })),
        Refusal::Record,
    );
    // What people see as one letter can be many scalars.
    refuse(
        "a name of 48 letters but 96 scalars",
        &two,
        bad(json!({ "name": "e\u{301}".repeat(48) })),
        Refusal::Record,
    );
    refuse(
        "a look of 25 scalars",
        &two,
        bad(json!({ "look": "a".repeat(25) })),
        Refusal::Record,
    );
    refuse(
        "a record over 1 KiB",
        &two,
        bad(json!({ "later": "a".repeat(1024) })),
        Refusal::Record,
    );
    refuse(
        "a record without a name",
        &two,
        bad(json!({ "name": null })),
        Refusal::Record,
    );
    let mut off_curve = windows.viewer.public();
    off_curve[64] ^= 1;
    refuse(
        "a key that isn't on the curve",
        &two,
        bad(json!({ "viewerKey": base64(off_curve) })),
        Refusal::Record,
    );
    refuse(
        "a compressed key",
        &two,
        bad(json!({ "deviceKey": base64(windows.device.0.verifying_key().to_sec1_point(true)) })),
        Refusal::Record,
    );
    refuse(
        "a record that isn't JSON",
        &two,
        add_record(b"windows"),
        Refusal::Record,
    );

    refuse(
        "add without a device",
        &two,
        alter(json!({ "device": null })),
        Refusal::Malformed,
    );
    refuse(
        "remove without a device id",
        &two,
        mac.viewer
            .entry(altered(remove_phone.clone(), json!({ "deviceId": null }))),
        Refusal::Malformed,
    );
    refuse(
        "remove of a device that was never there",
        &two,
        mac.viewer.entry(two.write(
            &Change::Remove {
                device: windows.id(),
            },
            TIME,
        )),
        Refusal::UnknownDevice,
    );
    refuse(
        "remove of a removed device",
        &removed,
        mac.viewer
            .entry(removed.write(&Change::Remove { device: phone.id() }, TIME)),
        Refusal::UnknownDevice,
    );
    // Readers disagree about all of these, so the form is checked before any reader sees them.
    let with = |extra: &str| {
        let body = String::from_utf8(remove_phone.clone()).unwrap();
        mac.viewer
            .entry(format!("{},{extra}}}", &body[..body.len() - 1]).into_bytes())
    };
    let deep = format!(r#""later":{}{}"#, "[".repeat(600), "]".repeat(600));
    for (name, extra) in [
        ("a list in a body", r#""later":[1]"#),
        ("an object in a body", r#""later":{"a":1}"#),
        ("a list 600 deep", deep.as_str()),
        ("the same field twice", r#""deviceId":"""#),
        ("an unknown field twice", r#""later":1,"later":2"#),
        (
            "a field name with a letter that looks like a K",
            "\"recovery\u{212a}ey\":5",
        ),
        (
            "a field name written with an escape",
            r#""recover\u0079Key":5"#,
        ),
        ("half a character", r#""later":"\ud800""#),
        ("a number with a fraction", r#""later":1.5"#),
        ("a number with an exponent", r#""later":1e400"#),
        ("a number of 19 digits", r#""later":1000000000000000000"#),
        ("a space between fields", r#" "later":1"#),
    ] {
        refuse(name, &two, with(extra), Refusal::Malformed);
    }
    refuse(
        "a line break after a body",
        &two,
        mac.viewer.entry([&remove_phone[..], b"\n"].concat()),
        Refusal::Malformed,
    );
    refuse(
        "bytes that aren't UTF-8",
        &two,
        mac.viewer.entry(
            [
                &remove_phone[..remove_phone.len() - 1],
                b",\"later\":\"\xff\"}",
            ]
            .concat(),
        ),
        Refusal::Malformed,
    );
    refuse(
        "a list in a record",
        &two,
        bad(json!({ "later": [1] })),
        Refusal::Record,
    );
    refuse(
        "a record with a field twice",
        &two,
        add_record(&[&phone.record[..phone.record.len() - 1], b",\"name\":\"\"}"].concat()),
        Refusal::Record,
    );
    refuse(
        "a body that isn't JSON",
        &two,
        mac.viewer.entry(b"add".to_vec()),
        Refusal::Malformed,
    );
    refuse(
        "a body over 4 KiB",
        &two,
        alter(json!({ "later": "a".repeat(MAX_BODY) })),
        Refusal::TooLong,
    );
    refuse(
        "a 33rd device",
        &full,
        mac.viewer.entry(add_to(&full)),
        Refusal::TooManyDevices,
    );

    refuse(
        "start without a recovery key",
        &empty,
        mac.viewer
            .entry(altered(start.clone(), json!({ "recoveryKey": null }))),
        Refusal::RecoveryKey,
    );
    refuse(
        "a recovery key that isn't on the curve",
        &empty,
        mac.viewer
            .entry(altered(start, json!({ "recoveryKey": base64(off_curve) }))),
        Refusal::RecoveryKey,
    );
    refuse(
        "recovery with the current recovery key",
        &two,
        mac.viewer.entry(two.write(
            &Change::Recovery {
                recovery_key: &recovery.public(),
            },
            TIME,
        )),
        Refusal::RecoveryKey,
    );
    refuse(
        "recover with the current recovery key",
        &two,
        recovery_pair(
            &two,
            Change::Recover {
                record: &android.record,
                recovery_key: &recovery.public(),
            },
        ),
        Refusal::RecoveryKey,
    );

    // Joining: the phone asks, the Mac answers.
    let (nonce, answer) = ([0x71; 32], [0x72; 32]);
    let commit = join_commit(&nonce, &phone.record);
    let host = "api.example.com";
    let challenge = [0x73; 32];
    let signin = signin_message(host, &challenge, &phone.record);
    let token = token_message(host, &challenge);
    let delete = delete_message(host, &challenge, account);
    let take_off = take_off_message(host, &challenge, account, "google");

    json!({
        "about": ABOUT,
        "account": account,
        "devices": [mac.json(), phone.json(), windows.json(), android.json(), linux.json()],
        "logs": [
            log_json("every action", &every_action),
            log_json("the last device leaves, then recovers", &emptied),
            log_json("odd but right: unknown fields, space around the body, both forms of a signature", &odd_but_right),
        ],
        "refused": refused,
        "join": {
            "nonce": base64(nonce),
            "record": base64(&phone.record),
            "commit": base64(commit),
            "answer": base64(answer),
            "head": base64(started.head()),
            "code": join_code(account, &commit, &answer, &started.head(), &nonce, &phone.record),
        },
        "recovery": {
            "code": code.groups().concat(),
            "shown": code.groups().join("-"),
            "typed": ["7k3qd m0v9x 2btra h4wz8 e1npc", " 7K3QD-MOV9X-2BTRA-H4WZ8-EINPC\n", "7k3qdmov9x2btrah4wz8elnpc"],
            "notCodes": ["", "7K3QD-M0V9X-2BTRA-H4WZ8-E1NP", "7K3QD-M0V9X-2BTRA-H4WZ8-E1NPCC", "7K3QD-M0V9X-2BTRA-H4WZ8-E1NPU"],
            "privateKey": base64(recovery_private(&code)),
            "publicKey": base64(recovery.public()),
        },
        "messages": {
            "host": host,
            "nonce": base64(challenge),
            "record": base64(&phone.record),
            "signin": { "key": base64(phone.device.public()), "message": base64(&signin), "signature": base64(phone.device.sign(&signin)) },
            "token": { "key": base64(phone.device.public()), "message": base64(&token), "signature": base64(phone.device.sign(&token)) },
            "delete": { "key": base64(phone.viewer.public()), "message": base64(&delete), "signature": base64(phone.viewer.sign(&delete)) },
            "takeOffGoogle": { "key": base64(phone.viewer.public()), "message": base64(&take_off), "signature": base64(phone.viewer.sign(&take_off)) },
        },
    })
}

/// The crate never hands out the private key, so this derives it a second time, on its own.
fn recovery_private(code: &RecoveryCode) -> [u8; 32] {
    let mut bytes = [0; 32];
    let input = code.groups().concat();
    hkdf::Hkdf::<sha2::Sha256>::new(None, input.as_bytes())
        .expand(b"tiptop recovery key v1\0", &mut bytes)
        .unwrap();
    assert_eq!(
        Pair(SigningKey::from_slice(&bytes).unwrap()).public(),
        code.key().public()
    );
    bytes
}

#[test]
fn the_vector_file_is_up_to_date() {
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../protocol/vectors/account-v1.json"
    );
    let made = make();
    if std::env::var_os("UPDATE_VECTORS").is_some() {
        std::fs::write(path, serde_json::to_string_pretty(&made).unwrap() + "\n").unwrap();
    }
    let file: Value = serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
    assert!(
        file == made,
        "account-v1.json is out of date. If the contract changed on purpose, use UPDATE_VECTORS=1."
    );
}
