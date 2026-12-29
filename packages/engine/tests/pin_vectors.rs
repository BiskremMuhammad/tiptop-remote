//! Makes `packages/protocol/vectors/pin-v1.json` from fixed keys, and fails when the file differs. Swift reads the same file.

use p256::ecdsa::{Signature, SigningKey as SecretKey, signature::Signer};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use tiptop_engine::{message::Accepted, *};

struct Key(SecretKey);

impl Key {
    fn new(byte: u8) -> Self {
        Self(SecretKey::from_slice(&[byte; 32]).unwrap())
    }
    fn public(&self) -> Vec<u8> {
        let point = self.0.verifying_key().to_sec1_point(false);
        point.as_bytes().to_vec()
    }
    fn sign(&self, message: &[u8]) -> Vec<u8> {
        let signature: Signature = self.0.sign(message);
        signature.to_bytes().to_vec()
    }
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

const STARTED: f64 = 820_000_000.25;

/// All of it is signed, whatever is in it.
fn record(started: f64, changed: f64, rounds: i64, salt: usize) -> PinRecord {
    let (signer, once) = (Key::new(1), Key::new(2));
    let (key, change_key) = (signer.public(), once.public());
    let change_signature = signer.sign(&proof::pin_change(&key, &change_key, started));
    let mut record = PinRecord {
        salt: (0..salt as u8).collect(),
        rounds,
        // What 246810 gives with 1000 rounds.
        public_key: older()["publicKey"].as_str().map(from_base64).unwrap(),
        changed,
        go_ahead: PinGoAhead {
            signer: key,
            started,
            change_key,
            change_signature,
        },
        signature: Vec::new(),
    };
    record.signature = once.sign(&proof::pin_record(&record));
    record
}

fn older() -> Value {
    json!({ "salt": "AAECAwQFBgcICQoLDA0ODw==", "rounds": 1000, "publicKey": "BMQEdPWEpgH4TP10aqdnVD/CQzbhUJU3bfE47EvToC/yXXHra4cvOmV+LLfFys/jRBVHe+Ji1AgnZ5+u85XWvt8=", "changed": 820_000_000.25 })
}

fn from_base64(text: &str) -> Vec<u8> {
    use base64::{Engine, engine::general_purpose::STANDARD};
    STANDARD.decode(text).unwrap()
}

fn good() -> Vec<(&'static str, PinRecord)> {
    vec![
        ("at once", record(STARTED, STARTED, 1000, 16)),
        (
            "a minute later",
            record(STARTED, STARTED + 61.123_456_789, 600_000, 16),
        ),
        (
            "at the last moment",
            record(STARTED, STARTED + 300.0, 5_000_000, 16),
        ),
    ]
}

/// Records that count as none.
fn bad() -> Vec<(String, Value)> {
    let good = record(STARTED, STARTED + 60.0, 1000, 16);
    let whole = serde_json::to_value(&good).unwrap();
    let mut all: Vec<(String, Value)> = vec![("from before the signatures".into(), older())];
    let mut add = |name: String, value: Value| all.push((name, value));

    for field in whole.as_object().unwrap().keys() {
        let mut without = whole.clone();
        without.as_object_mut().unwrap().remove(field);
        add(format!("without {field}"), without);
    }
    // One thing changed after signing.
    let mut change = |name: &str, change: &dyn Fn(&mut PinRecord)| {
        let mut record = good.clone();
        change(&mut record);
        add(name.into(), serde_json::to_value(record).unwrap());
    };
    change("another salt", &|record| record.salt[0] ^= 1);
    change("other rounds", &|record| record.rounds += 1);
    change("another publicKey", &|record| {
        record.public_key = Key::new(3).public()
    });
    change("another changed", &|record| record.changed += 0.5);
    change("another signer", &|record| {
        record.go_ahead.signer = Key::new(3).public()
    });
    change("another started", &|record| record.go_ahead.started += 0.5);
    change("another changeKey", &|record| {
        record.go_ahead.change_key = Key::new(3).public()
    });
    change("a damaged changeSignature", &|record| {
        record.go_ahead.change_signature[40] ^= 1
    });
    change("a damaged signature", &|record| record.signature[40] ^= 1);
    change("the signatures swapped", &|record| {
        std::mem::swap(&mut record.signature, &mut record.go_ahead.change_signature)
    });
    change("the record signed by the signer itself", &|record| {
        record.signature = Key::new(1).sign(&proof::pin_record(record))
    });
    change("the change signed by its own key", &|record| {
        let go_ahead = &record.go_ahead;
        let message = proof::pin_change(&go_ahead.signer, &go_ahead.change_key, go_ahead.started);
        record.go_ahead.change_signature = Key::new(2).sign(&message)
    });
    // A yes to another change by the same device.
    change("the changeSignature of another change", &|record| {
        let message = proof::pin_change(&record.go_ahead.signer, &Key::new(3).public(), STARTED);
        record.go_ahead.change_signature = Key::new(1).sign(&message)
    });
    // Wrong lengths, with good signatures where that is possible.
    let sign = |record: &mut PinRecord| {
        let go_ahead = &record.go_ahead;
        let message = proof::pin_change(&go_ahead.signer, &go_ahead.change_key, go_ahead.started);
        record.go_ahead.change_signature = Key::new(1).sign(&message);
        record.signature = Key::new(2).sign(&proof::pin_record(record));
    };
    let short = |key: u8| {
        let point = Key::new(key).0.verifying_key().to_sec1_point(true);
        point.as_bytes().to_vec()
    };
    change("a short publicKey", &|record| {
        record.public_key = short(3);
        sign(record)
    });
    change("a short signer", &|record| {
        record.go_ahead.signer = short(1);
        sign(record)
    });
    change("a short changeKey", &|record| {
        record.go_ahead.change_key = short(2);
        sign(record)
    });
    change("a byte moved from the salt to the signature", &|record| {
        let byte = record.salt.pop().unwrap();
        record.signature.insert(0, byte)
    });
    change("a short changeSignature", &|record| {
        record.go_ahead.change_signature.pop();
    });
    change("a long signature", &|record| record.signature.push(0));
    change("no signature", &|record| record.signature.clear());

    let start = STARTED;
    for (name, record) in [
        ("a short salt", record(start, start, 1000, 15)),
        ("a long salt", record(start, start, 1000, 17)),
        ("too few rounds", record(start, start, 999, 16)),
        ("too many rounds", record(start, start, 5_000_001, 16)),
        ("one second too early", record(start, start - 1.0, 1000, 16)),
        (
            "one second too late",
            record(start, start + 301.0, 1000, 16),
        ),
        ("at 0", record(0.0, 0.0, 1000, 16)),
        ("before 0", record(-5.0, 5.0, 1000, 16)),
    ] {
        add(name.into(), serde_json::to_value(record).unwrap());
    }
    for (name, field, value) in [
        ("NaN as text", "changed", json!("NaN")),
        ("null as time", "started", json!(null)),
        ("text as rounds", "rounds", json!("1000")),
        ("no base64", "salt", json!("%%%%")),
    ] {
        let mut record = whole.clone();
        record[field] = value;
        add(name.into(), record);
    }
    add("null".into(), json!(null));
    add("a word".into(), json!("PIN"));
    all
}

/// The same ones every time.
fn doubles() -> Vec<f64> {
    let mut random = (0u32..).map(|count| {
        let hash = Sha256::digest(count.to_be_bytes());
        u64::from_be_bytes(hash[..8].try_into().unwrap())
    });
    let mut all = vec![0.1, 1.0, STARTED, 820_000_000.0, 5e-324, f64::MAX];
    // Times such as today's, and then anything at all.
    all.extend(
        (&mut random)
            .take(300)
            .map(|bits| 800_000_000.0 + (bits >> 11) as f64 / (1u64 << 53) as f64 * 100_000_000.0),
    );
    let any = random.map(|bits| f64::from_bits(bits).abs());
    all.extend(any.filter(|number| number.is_finite()).take(300));
    all
}

fn make() -> Value {
    let good = good().into_iter().map(|(name, record)| {
        let go_ahead = &record.go_ahead;
        let change =
            proof::pin_change(&go_ahead.signer, &go_ahead.change_key, go_ahead.started);
        json!({ "name": name, "record": record, "change": hex(&change), "signed": hex(&proof::pin_record(&record)) })
    });
    let bad = bad()
        .into_iter()
        .map(|(name, record)| json!({ "name": name, "record": record }));
    let doubles = doubles()
        .into_iter()
        .map(|number| json!({ "number": number, "bytes": hex(&number.to_be_bytes()) }));
    json!({
        "good": good.collect::<Vec<_>>(),
        "bad": bad.collect::<Vec<_>>(),
        "doubles": doubles.collect::<Vec<_>>(),
    })
}

#[test]
fn the_vector_file_is_up_to_date() {
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../protocol/vectors/pin-v1.json"
    );
    let made = make();
    if std::env::var_os("UPDATE_VECTORS").is_some() {
        std::fs::write(path, serde_json::to_string_pretty(&made).unwrap() + "\n").unwrap();
    }
    let file: Value = serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
    assert!(
        file == made,
        "pin-v1.json is out of date. If the contract changed on purpose, use UPDATE_VECTORS=1."
    );

    // As it arrives from another device.
    let read = |record: &Value| {
        let accepted: Accepted = serde_json::from_value(json!({ "pin": record })).unwrap();
        accepted.pin.filter(PinRecord::is_genuine)
    };
    for one in file["good"].as_array().unwrap() {
        let record = read(&one["record"]).unwrap();
        assert_eq!(one["signed"], hex(&proof::pin_record(&record)));
        assert_eq!(serde_json::to_value(&record).unwrap(), one["record"]);
    }
    for one in file["bad"].as_array().unwrap() {
        assert_eq!(read(&one["record"]), None, "{}", one["name"]);
    }
    for one in file["doubles"].as_array().unwrap() {
        let number = one["number"].as_f64().unwrap();
        assert_eq!(one["bytes"], hex(&number.to_be_bytes()));
        let text = serde_json::to_string(&number).unwrap();
        let again: f64 = serde_json::from_str(&text).unwrap();
        assert_eq!(again.to_bits(), number.to_bits());
    }
}

#[test]
fn what_isnt_a_number_never_counts() {
    for wrong in [f64::NAN, f64::INFINITY, f64::NEG_INFINITY, -1.0, 0.0] {
        assert!(!record(wrong, STARTED, 1000, 16).is_genuine());
        assert!(!record(STARTED, wrong, 1000, 16).is_genuine());
        assert!(!record(wrong, wrong, 1000, 16).is_genuine());
    }
    assert!(record(STARTED, STARTED, 1000, 16).is_genuine());
}

/// Nothing that is signed anywhere can be taken for a yes to a new PIN, or the other way round.
#[tokio::test]
async fn a_pins_signatures_are_good_for_nothing_else() {
    let (near, far) = tokio::io::duplex(1 << 16);
    let (channel, other) = tokio::join!(Channel::connect(near), Channel::accept(far));
    let (channel, _other) = (channel.unwrap(), other.unwrap());
    let (key, record) = (Key::new(1), record(STARTED, STARTED, 1000, 16));
    let host = Key::new(3).public();
    let go_ahead = &record.go_ahead;
    let change = proof::pin_change(&go_ahead.signer, &go_ahead.change_key, go_ahead.started);
    let messages = [
        change,
        proof::pin_record(&record),
        proof::host(&channel),
        proof::unlock(&channel, &host),
        proof::pair(&channel, &host),
        proof::pin_request(&channel, &host),
        proof::pin(&channel, &host),
        proof::wallpaper(&channel, &host),
    ];
    for (one, message) in messages.iter().enumerate() {
        let signature = key.sign(message);
        for (other, message) in messages.iter().enumerate() {
            let is_good = is_valid(&signature, message, &key.public());
            assert_eq!(is_good, one == other, "{one} for {other}");
        }
    }
}
