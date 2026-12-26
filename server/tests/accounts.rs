//! Signing in, the list, joining, removing and recovering.
mod common;
use common::*;
use serde_json::{Value, json};
use tiptop_account::*;
use tokio_tungstenite::tungstenite::Message;

fn error(code: &str) -> Value {
    json!({ "error": code })
}

fn ids(answer: &Value) -> Vec<&str> {
    answer["devices"]
        .as_array()
        .unwrap()
        .iter()
        .map(|device| device["id"].as_str().unwrap())
        .collect()
}

#[tokio::test]
async fn two_devices_join_with_matching_codes_and_a_third_is_declined() {
    let server = Server::start().await;
    let (mut mac, mut phone) = (
        App::new("Mac", Platform::Mac),
        App::new("Phone", Platform::Ios),
    );
    mac.start(&server, "sam").await;
    let mut mac_live = mac.live(&server).await;

    phone.sign_in(&server, "sam").await;
    assert_eq!(phone.state, "pending");
    assert_eq!(phone.log.account(), mac.log.account());
    let mut phone_live = phone.live(&server).await;
    let (nonce, answer) = (random(), random());
    let id = phone.ask_to_join(&server, &nonce).await;

    // The Mac hears about it, and its person looks.
    mac_live.hint("joins").await;
    let seen = mac.join(&server, &id).await;
    let commit: Hash = bytes(&seen["commit"]);
    assert_eq!(seen["platform"], "ios");
    assert_eq!(
        (&seen["answer"], &seen["reveal"], &seen["declined"]),
        (&Value::Null, &Value::Null, &Value::Null)
    );
    assert_eq!(mac.answer(&server, &id, &answer).await, (OK, json!({})));

    // The phone shows its code and reveals itself.
    phone_live.hint("joins").await;
    let answered = phone.join(&server, &id).await["answer"].clone();
    assert_eq!(answered["by"], mac.id().to_string());
    let head: Hash = bytes(&answered["head"]);
    let account = phone.log.account();
    let phone_code = join_code(
        account,
        &commit,
        &bytes(&answered["nonce"]),
        &head,
        &nonce,
        &phone.record,
    );
    assert_eq!(phone.reveal(&server, &id, &nonce).await, (OK, json!({})));

    // The Mac checks it against the commitment and shows the same code.
    mac_live.hint("joins").await;
    let revealed = mac.join(&server, &id).await["reveal"].clone();
    let new_nonce: Nonce = bytes(&revealed["nonce"]);
    assert_eq!(revealed["device"], base64(&phone.record));
    assert_eq!(join_commit(&new_nonce, &phone.record), commit);
    let mac_code = join_code(
        account,
        &commit,
        &answer,
        &mac.log.head(),
        &new_nonce,
        &phone.record,
    );
    assert_eq!(phone_code, mac_code);

    let record = phone.record.clone();
    mac.change(&server, Change::Add { record: &record }).await;
    phone_live.hint("entries").await;
    phone.read(&server).await;
    assert!(phone.log.continues(&head, &phone.record));
    assert_eq!(phone.log, mac.log);
    // Its own join stays readable, so a phone whose person is slow to press yes still finds it.
    assert_eq!(phone.join(&server, &id).await["answer"], answered);
    for device in [&mac, &phone] {
        let (status, answer) = device.get(&server, "devices").await;
        assert_eq!(status, OK);
        assert_eq!(ids(&answer).len(), 2);
        assert!(
            answer["devices"]
                .as_array()
                .unwrap()
                .iter()
                .all(|device| device["online"] == true)
        );
    }

    let mut tablet = App::new("Tablet", Platform::Android);
    tablet.sign_in(&server, "sam").await;
    let mut tablet_live = tablet.live(&server).await;
    let id = tablet.ask_to_join(&server, &random()).await;
    assert_eq!(
        phone
            .post(&server, &format!("joins/{id}/decline"), json!({}))
            .await,
        (OK, json!({}))
    );
    tablet_live.hint("joins").await;
    assert_eq!(tablet.join(&server, &id).await["declined"], true);
    assert_eq!(
        mac.answer(&server, &id, &random()).await,
        (409, error("declined"))
    );
    assert_eq!(
        tablet.get(&server, "entries").await,
        (403, error("notOnList"))
    );
    assert_eq!(tablet.ask_token(&server).await.1["state"], "pending");
}

#[tokio::test]
async fn joining_goes_in_order_and_only_once() {
    let server = Server::start().await;
    let (mut mac, mut phone) = (
        App::new("Mac", Platform::Mac),
        App::new("Phone", Platform::Ios),
    );
    mac.start(&server, "sam").await;
    phone.sign_in(&server, "sam").await;
    let nonce = random();
    let id = phone.ask_to_join(&server, &nonce).await;
    assert_eq!(
        phone.reveal(&server, &id, &nonce).await,
        (409, error("notAnswered"))
    );
    assert_eq!(
        phone.answer(&server, &id, &random()).await,
        (403, error("notOnList"))
    );
    assert_eq!(mac.answer(&server, &id, &random()).await.0, OK);
    assert_eq!(
        mac.answer(&server, &id, &random()).await,
        (409, error("answered"))
    );
    assert_eq!(
        phone.reveal(&server, &id, &random()).await,
        (400, error("commit"))
    );
    assert_eq!(
        mac.reveal(&server, &id, &nonce).await,
        (403, error("notYours"))
    );
    assert_eq!(phone.reveal(&server, &id, &nonce).await.0, OK);
    assert_eq!(
        phone.reveal(&server, &id, &nonce).await,
        (409, error("revealed"))
    );

    // Asking again replaces the first request.
    let again = phone.ask_to_join(&server, &nonce).await;
    assert_eq!(
        mac.answer(&server, &id, &random()).await,
        (404, error("noJoin"))
    );
    // An expired one is gone, for both.
    assert_eq!(mac.answer(&server, &again, &random()).await.0, OK);
    server.sql("UPDATE joins SET expires = 1");
    assert_eq!(
        phone.reveal(&server, &again, &nonce).await,
        (404, error("noJoin"))
    );
    assert_eq!(phone.join(&server, &again).await, Value::Null);
    assert_eq!(
        mac.post(&server, "joins", json!({ "commit": base64([0; 32]) }))
            .await,
        (403, error("notPending"))
    );
    assert_eq!(
        mac.answer(&server, "nonsense", &random()).await,
        (404, error("noJoin"))
    );
}

#[tokio::test]
async fn a_sign_in_works_once_and_only_here() {
    let server = Server::start().await;
    let device = App::new("Mac", Platform::Mac);
    let send = async |request: Value| server.send("POST", "signin", "", Some(request)).await;

    let nonce = server.challenge().await;
    assert_eq!(
        send(device.sign_in_request("evil.test", "sam", &nonce)).await,
        (401, error("signIn"))
    );
    let mut unsigned = device.sign_in_request(HOST, "sam", &nonce);
    unsigned["signature"] = json!(base64(Pair::new().sign(&signin_message(
        HOST,
        &nonce,
        &device.record
    ))));
    assert_eq!(send(unsigned).await, (401, error("signIn")));
    let mut other_nonce = device.sign_in_request(HOST, "sam", &nonce);
    other_nonce["idToken"] = json!(json!({ "sub": "sam", "nonce": base64([0; 32]) }).to_string());
    assert_eq!(send(other_nonce).await, (401, error("signIn")));

    let request = device.sign_in_request(HOST, "sam", &nonce);
    assert_eq!(send(request.clone()).await.0, OK);
    assert_eq!(send(request).await, (400, error("nonce")));
    assert_eq!(
        send(device.sign_in_request(HOST, "sam", &random())).await,
        (400, error("nonce"))
    );
    // A server can have more than one name.
    let nonce = server.challenge().await;
    assert_eq!(
        send(device.sign_in_request("also.test", "sam", &nonce))
            .await
            .0,
        OK
    );

    let nonce = server.challenge().await;
    let ask = async |host: &str, key: &Pair, id: Id| {
        let signature = key.sign(&token_message(host, &nonce));
        let request =
            json!({ "deviceId": id, "nonce": base64(nonce), "signature": base64(signature) });
        server.send("POST", "token", "", Some(request)).await
    };
    assert_eq!(
        ask("evil.test", &device.key, device.id()).await,
        (401, error("signIn"))
    );
    assert_eq!(
        ask(HOST, &device.viewer, device.id()).await,
        (401, error("signIn"))
    );
    assert_eq!(
        ask(HOST, &device.key, Id([7; 16])).await,
        (401, error("signIn"))
    );
    assert_eq!(ask(HOST, &device.key, device.id()).await.1["state"], "new");
    assert_eq!(
        ask(HOST, &device.key, device.id()).await,
        (400, error("nonce"))
    );

    let mut request = device.sign_in_request(HOST, "sam", &server.challenge().await);
    request["provider"] = json!("facebook");
    assert_eq!(send(request).await, (400, error("provider")));
}

#[tokio::test]
async fn tokens_are_needed_expire_and_are_not_kept() {
    let server = Server::start().await;
    let mut mac = App::new("Mac", Platform::Mac);
    mac.start(&server, "sam").await;
    for path in ["head", "entries", "devices", "joins", "live", "relay?to=00"] {
        assert_eq!(
            server.send_raw("GET", path, &[], String::new()).await,
            (401, error("token")),
            "{path}"
        );
        assert_eq!(
            server.send("GET", path, "AAAA", None).await,
            (401, error("token")),
            "{path}"
        );
    }
    let file = std::fs::read(&server.database).unwrap();
    let wal = std::fs::read(format!("{}-wal", server.database.display())).unwrap();
    for kept in [file, wal] {
        assert!(
            !kept
                .windows(mac.token.len())
                .any(|part| part == mac.token.as_bytes())
        );
    }
    // A few tokens can be out at once, not many.
    let first = mac.token.clone();
    for _ in 0..3 {
        assert_eq!(mac.ask_token(&server).await.0, OK);
    }
    assert_eq!(server.send("GET", "head", &first, None).await.0, OK);
    let (_, last) = mac.ask_token(&server).await;
    assert_eq!(server.send("GET", "head", &first, None).await.0, 401);
    mac.token = last["token"].as_str().unwrap().into();
    assert_eq!(mac.get(&server, "head").await.0, OK);
    server.sql("UPDATE tokens SET expires = 1");
    assert_eq!(mac.get(&server, "head").await, (401, error("token")));
}

#[tokio::test]
async fn the_log_only_grows_by_the_next_right_entry() {
    let server = Server::start().await;
    let (mut mac, mut phone) = (
        App::new("Mac", Platform::Mac),
        App::new("Phone", Platform::Ios),
    );
    let (tablet, mut third) = (
        App::new("Tablet", Platform::Android),
        App::new("PC", Platform::Windows),
    );
    let code = mac.start(&server, "sam").await;
    mac.add(&server, &mut phone, "sam").await;

    // Two devices change the list at the same moment: one is told to fetch first.
    let from_mac = mac.entry(Change::Add {
        record: &tablet.record,
    });
    let from_phone = phone.entry(Change::Add {
        record: &third.record,
    });
    assert_eq!(
        phone.post(&server, "entries", json!(from_phone)).await.0,
        OK
    );
    assert_eq!(
        mac.post(&server, "entries", json!(from_mac)).await,
        (409, error("stale"))
    );
    assert_eq!(
        phone.post(&server, "entries", json!(from_phone)).await,
        (409, error("stale"))
    );

    // A fork: the right sequence on top of another history.
    let mut fork = phone.log.clone();
    fork.append(from_mac).unwrap();
    let body = fork.write(&Change::Remove { device: mac.id() }, 0);
    let entry = Entry {
        signature: phone.viewer.sign(&entry_message(&body)),
        signer: phone.viewer.public(),
        body,
    };
    assert_eq!(
        phone.post(&server, "entries", json!(entry)).await,
        (409, error("stale"))
    );

    phone.read(&server).await;
    let mut unsigned = phone.entry(Change::Remove { device: mac.id() });
    unsigned.signature = tablet.viewer.sign(&entry_message(&unsigned.body));
    assert_eq!(
        phone.post(&server, "entries", json!(unsigned)).await,
        (400, error("signature"))
    );
    let stranger = App {
        log: phone.log.clone(),
        ..App::new("X", Platform::Mac)
    };
    let entry = stranger.entry(Change::Add {
        record: &stranger.record,
    });
    assert_eq!(
        phone.post(&server, "entries", json!(entry)).await,
        (400, error("signer"))
    );
    let same = phone.entry(Change::Recovery {
        recovery_key: &code.key().public(),
    });
    assert_eq!(
        phone.post(&server, "entries", json!(same)).await,
        (400, error("recoveryKey"))
    );
    assert_eq!(
        phone.post(&server, "entries", json!({ "body": "" })).await,
        (400, error("malformed"))
    );

    // Someone who only has the sign-in can start nothing on an account that has a log.
    third.sign_in(&server, "sam").await;
    let mut lonely = App::new("X", Platform::Mac);
    lonely.sign_in(&server, "sam").await;
    let start = lonely.entry(Change::Start {
        record: &lonely.record,
        recovery_key: &Pair::new().public(),
    });
    assert_eq!(
        lonely.post(&server, "entries", json!(start)).await,
        (409, error("stale"))
    );
    // Not even with an entry that is right, when it isn't theirs to send.
    let entry = phone.entry(Change::Add {
        record: &lonely.record,
    });
    assert_eq!(
        lonely.post(&server, "entries", json!(entry)).await,
        (403, error("notOnList"))
    );

    let (_, all) = phone.get(&server, "entries").await;
    assert_eq!(all["entries"].as_array().unwrap().len(), 3);
    assert_eq!(phone.get(&server, "entries?after=-1").await.1, all);
    assert_eq!(
        phone.get(&server, "entries?after=1").await.1["entries"][0],
        all["entries"][2]
    );
    assert_eq!(
        phone.get(&server, "entries?after=2").await.1,
        json!({ "entries": [] })
    );
    assert_eq!(
        phone.get(&server, "entries?after=x").await,
        (400, error("malformed"))
    );
    let head = json!({ "sequence": 3, "previous": base64(phone.log.head()) });
    assert_eq!(phone.get(&server, "head").await, (OK, head));
}

#[tokio::test]
async fn starting_an_account_with_someone_elses_device_is_refused() {
    let server = Server::start().await;
    let (mut mac, mut other) = (
        App::new("Mac", Platform::Mac),
        App::new("Other", Platform::Mac),
    );
    mac.sign_in(&server, "sam").await;
    assert_eq!(
        mac.get(&server, "head").await,
        (OK, json!({ "sequence": 0, "previous": base64([0; 32]) }))
    );
    assert_eq!(mac.get(&server, "entries").await, (403, error("notOnList")));
    assert_eq!(
        mac.post(&server, "joins", json!({ "commit": base64([0; 32]) }))
            .await,
        (403, error("notPending"))
    );
    other.log = mac.log.clone();
    let start = other.entry(Change::Start {
        record: &other.record,
        recovery_key: &Pair::new().public(),
    });
    assert_eq!(
        mac.post(&server, "entries", json!(start)).await,
        (403, error("notOnList"))
    );
    let start = mac.entry(Change::Start {
        record: &mac.record,
        recovery_key: &Pair::new().public(),
    });
    assert_eq!(mac.post(&server, "entries", json!(start)).await.0, OK);
}

#[tokio::test]
async fn a_removed_device_loses_everything_at_once() {
    let server = Server::start().await;
    let (mut mac, mut phone) = (
        App::new("Mac", Platform::Mac),
        App::new("Phone", Platform::Ios),
    );
    let mut pc = App::new("PC", Platform::Windows);
    mac.start(&server, "sam").await;
    mac.add(&server, &mut phone, "sam").await;
    mac.add(&server, &mut pc, "sam").await;

    let mut phone_live = phone.live(&server).await;
    let mut pc_live = pc.host(&server).await;
    let mut viewer = phone
        .socket(&server, &format!("relay?to={}", pc.id()))
        .await
        .unwrap();
    let call = pc_live.call().await;
    let mut host = pc
        .socket(&server, &format!("relay?call={call}"))
        .await
        .unwrap();
    viewer.send(Message::binary("hello")).await;
    assert_eq!(host.next().await, Some(Message::binary("hello")));

    mac.change(&server, Change::Remove { device: phone.id() })
        .await;
    // The answer to the Mac came after all of this was done, so nothing here has to wait or try again.
    for path in ["head", "entries", "devices", "joins"] {
        assert_eq!(
            phone.get(&server, path).await,
            (401, error("token")),
            "{path}"
        );
    }
    assert_eq!(phone.socket(&server, "live").await.err(), Some(401));
    assert_eq!(phone_live.closed().await.1, 1008);
    assert_eq!(viewer.closed().await.1, 1008);
    assert_eq!(host.closed().await, (vec![], 1008));
    // The others stay connected and are told.
    pc_live.hint("entries").await;

    let (status, answer) = phone.ask_token(&server).await;
    assert_eq!((status, &answer["state"]), (OK, &json!("pending")));
    phone.token = answer["token"].as_str().unwrap().into();
    assert_eq!(
        phone.get(&server, "entries").await,
        (403, error("notOnList"))
    );
    assert_eq!(
        phone
            .socket(&server, &format!("relay?to={}", pc.id()))
            .await
            .err(),
        Some(403)
    );

    // The same device can come back, with a new approval.
    mac.add(&server, &mut phone, "sam").await;
    assert_eq!(phone.get(&server, "devices").await.0, OK);

    // Signing itself out needs only its device key.
    phone.read(&server).await;
    let body = phone.log.write(&Change::Remove { device: phone.id() }, 0);
    let entry = Entry {
        signature: phone.key.sign(&entry_message(&body)),
        signer: phone.key.public(),
        body,
    };
    assert_eq!(phone.post(&server, "entries", json!(entry)).await.0, OK);
    assert_eq!(phone.get(&server, "head").await.0, 401);
}

#[tokio::test]
async fn a_waiting_device_sees_only_its_own_request() {
    let server = Server::start().await;
    let (mut mac, mut phone) = (
        App::new("Mac", Platform::Mac),
        App::new("Phone", Platform::Ios),
    );
    let mut thief = App::new("Thief", Platform::Linux);
    mac.start(&server, "sam").await;
    phone.sign_in(&server, "sam").await;
    thief.sign_in(&server, "sam").await;
    let mut thief_live = thief.live(&server).await;
    let _mac_live = mac.host(&server).await;
    let id = phone.ask_to_join(&server, &random()).await;
    assert_eq!(mac.answer(&server, &id, &random()).await.0, OK);

    assert_eq!(
        thief.get(&server, "joins").await,
        (OK, json!({ "joins": [] }))
    );
    assert_eq!(
        thief.get(&server, "entries").await,
        (403, error("notOnList"))
    );
    assert_eq!(
        thief.get(&server, "devices").await,
        (403, error("notOnList"))
    );
    assert_eq!(
        thief.answer(&server, &id, &random()).await,
        (403, error("notOnList"))
    );
    assert_eq!(
        thief.reveal(&server, &id, &random()).await,
        (404, error("noJoin"))
    );
    assert_eq!(
        thief
            .post(&server, &format!("joins/{id}/decline"), json!({}))
            .await,
        (404, error("noJoin"))
    );
    assert_eq!(
        thief
            .socket(&server, &format!("relay?to={}", mac.id()))
            .await
            .err(),
        Some(403)
    );
    let delete = json!({ "nonce": base64(random::<32>()), "signature": base64([1; 64]) });
    assert_eq!(
        server
            .send("DELETE", "account", &thief.token, Some(delete))
            .await,
        (403, error("notOnList"))
    );
    // Its own remove entry doesn't work either, and doesn't tell it which devices exist.
    thief.log = mac.log.clone();
    for device in [mac.id(), phone.id()] {
        let entry = thief.entry(Change::Remove { device });
        assert_eq!(
            thief.post(&server, "entries", json!(entry)).await,
            (400, error("signer"))
        );
    }
    // It may say it hosts, but nobody hears of it, and it hears of nobody.
    thief_live.send(Message::text(r#"{"hosting":true}"#)).await;
    assert_eq!(thief_live.quiet().await, Vec::<String>::new());
    assert_eq!(
        ids(&mac.get(&server, "devices").await.1),
        [mac.id().to_string()]
    );
    // Not even once someone looks at its own request.
    let own = thief.ask_to_join(&server, &random()).await;
    assert_eq!(mac.answer(&server, &own, &random()).await.0, OK);
    assert!(thief.join(&server, &own).await["answer"].is_object());
    for path in ["entries", "devices"] {
        assert_eq!(thief.get(&server, path).await, (403, error("notOnList")));
    }
}

#[tokio::test]
async fn another_account_reaches_nothing() {
    let server = Server::start().await;
    let (mut mac, mut phone) = (
        App::new("Mac", Platform::Mac),
        App::new("Phone", Platform::Ios),
    );
    let mut stranger = App::new("Stranger", Platform::Mac);
    mac.start(&server, "sam").await;
    stranger.start(&server, "alex").await;
    assert_ne!(mac.log.account(), stranger.log.account());
    phone.sign_in(&server, "sam").await;
    let mut stranger_live = stranger.live(&server).await;
    let mut mac_live = mac.host(&server).await;
    let id = phone.ask_to_join(&server, &random()).await;

    assert_eq!(
        stranger.get(&server, "joins").await,
        (OK, json!({ "joins": [] }))
    );
    assert_eq!(
        stranger.answer(&server, &id, &random()).await,
        (404, error("noJoin"))
    );
    assert_eq!(
        stranger
            .post(&server, &format!("joins/{id}/decline"), json!({}))
            .await,
        (404, error("noJoin"))
    );
    assert_eq!(
        ids(&stranger.get(&server, "devices").await.1),
        [stranger.id().to_string()]
    );
    let (_, entries) = stranger.get(&server, "entries").await;
    assert_eq!(entries["entries"].as_array().unwrap().len(), 1);
    // Entries for the other account, even signed by its own device, don't fit here.
    let entry = mac.entry(Change::Remove { device: mac.id() });
    assert_eq!(
        stranger.post(&server, "entries", json!(entry)).await,
        (400, error("account"))
    );
    // Neither by calling nor by answering a call.
    assert_eq!(
        stranger
            .socket(&server, &format!("relay?to={}", mac.id()))
            .await
            .err(),
        Some(404)
    );
    mac.add(&server, &mut phone, "sam").await;
    let _viewer = phone
        .socket(&server, &format!("relay?to={}", mac.id()))
        .await
        .unwrap();
    let call = mac_live.call().await;
    assert_eq!(
        stranger
            .socket(&server, &format!("relay?call={call}"))
            .await
            .err(),
        Some(404)
    );
    assert_eq!(stranger_live.quiet().await, [r#"{"changed":"devices"}"#]);

    // A device that signs in to another account leaves the first one's reach, both ways.
    mac.sign_in(&server, "alex").await;
    assert_eq!(mac.state, "pending");
    assert_eq!(mac_live.closed().await.1, 1008);
    assert_eq!(mac.get(&server, "entries").await.0, 403);
    let (_, answer) = phone.get(&server, "devices").await;
    let gone = answer["devices"]
        .as_array()
        .unwrap()
        .iter()
        .find(|d| d["id"] == mac.id().to_string())
        .unwrap();
    assert_eq!(
        *gone,
        json!({ "id": mac.id(), "online": false, "hosting": false })
    );
}

#[tokio::test]
async fn the_recovery_code_makes_a_new_device_the_only_one() {
    let server = Server::start().await;
    let (mut mac, mut phone) = (
        App::new("Mac", Platform::Mac),
        App::new("Phone", Platform::Ios),
    );
    let code = mac.start(&server, "sam").await;
    let mut mac_live = mac.live(&server).await;
    phone.sign_in(&server, "sam").await;
    assert_eq!(phone.get(&server, "entries").await.0, 403);

    let (status, head) = phone.get(&server, "head").await;
    assert_eq!(status, OK);
    let next = RecoveryCode::new(&random());
    let recover = |code: &RecoveryCode, device: &App| {
        let (sequence, previous) = (head["sequence"].as_u64().unwrap(), bytes(&head["previous"]));
        let body = write_recover(
            mac.log.account(),
            sequence,
            &previous,
            &device.record,
            &next.key().public(),
            0,
        );
        json!(Entry {
            signature: code.key().sign(&entry_message(&body)),
            signer: code.key().public(),
            body
        })
    };
    let wrong = RecoveryCode::new(&random());
    assert_eq!(
        phone
            .post(&server, "entries", recover(&wrong, &phone))
            .await,
        (400, error("signer"))
    );
    let other = App::new("Other", Platform::Ios);
    assert_eq!(
        phone.post(&server, "entries", recover(&code, &other)).await,
        (403, error("notOnList"))
    );
    let entry = recover(&code, &phone);
    assert_eq!(
        phone.post(&server, "entries", entry.clone()).await,
        (OK, json!({}))
    );

    phone.read(&server).await;
    assert_eq!(
        json!(phone.log.entries().last()),
        entry,
        "it ends with its own entry"
    );
    assert_eq!(
        phone
            .log
            .devices()
            .iter()
            .map(|device| device.id)
            .collect::<Vec<_>>(),
        [phone.id()]
    );
    assert_eq!(phone.log.recovery_key(), Some(&next.key().public()));
    assert_eq!(mac_live.closed().await.1, 1008);
    assert_eq!(mac.get(&server, "head").await.0, 401);
    assert_eq!(mac.ask_token(&server).await.1["state"], "pending");
}

#[tokio::test]
async fn deleting_an_account_needs_a_person_and_leaves_nothing() {
    let server = Server::start().await;
    let (mut mac, mut phone) = (
        App::new("Mac", Platform::Mac),
        App::new("Phone", Platform::Ios),
    );
    mac.start(&server, "sam").await;
    mac.add(&server, &mut phone, "sam").await;
    let mut phone_live = phone.live(&server).await;
    let profile = json!({ "version": 1, "body": base64("{}") });
    let set = server.send("PUT", "profile", &mac.token, Some(profile));
    assert_eq!(set.await.0, OK);
    let nonce = server.challenge().await;
    let delete = async |key: &Pair, account: Id| {
        let signature = key.sign(&delete_message(HOST, &nonce, account));
        let request = json!({ "nonce": base64(nonce), "signature": base64(signature) });
        server
            .send("DELETE", "account", &mac.token, Some(request))
            .await
    };
    let account = mac.log.account();
    assert_eq!(delete(&mac.key, account).await, (400, error("signature")));
    assert_eq!(
        delete(&phone.viewer, account).await,
        (400, error("signature"))
    );
    assert_eq!(
        delete(&mac.viewer, Id([0; 16])).await,
        (400, error("signature"))
    );
    assert_eq!(delete(&mac.viewer, account).await, (OK, json!({})));
    assert_eq!(phone_live.closed().await.1, 1008);
    assert_eq!(phone.get(&server, "head").await.0, 401);
    assert_eq!(phone.ask_token(&server).await, (401, error("signIn")));
    let left: i64 = {
        let db = rusqlite::Connection::open(&server.database).unwrap();
        let count = "SELECT (SELECT count(*) FROM accounts) + (SELECT count(*) FROM entries) + (SELECT count(*) FROM members)
            + (SELECT count(*) FROM profiles) + (SELECT count(*) FROM devices) + (SELECT count(*) FROM tokens) + (SELECT count(*) FROM joins)";
        db.query_row(count, [], |row| row.get(0)).unwrap()
    };
    assert_eq!(left, 0);
    phone.sign_in(&server, "sam").await;
    assert_eq!(phone.state, "new");
    assert_ne!(phone.log.account(), account);
}

/// Whoever has an account notices nothing.
#[tokio::test]
async fn a_server_can_refuse_new_accounts_and_only_those() {
    let server = Server::start().await;
    let (mut mac, mut phone) = (
        App::new("Mac", Platform::Mac),
        App::new("Phone", Platform::Ios),
    );
    let code = mac.start(&server, "sam").await;
    // Signed in, but the answer to its first entry never came.
    let mut early = App::new("Early", Platform::Linux);
    early.sign_in(&server, "alex").await;
    let database = server.stop().await;
    let server = Server::start_with(|config| {
        config.database = database;
        config.new_accounts = false;
    })
    .await;

    let refused = (403, error("noNewAccounts"));
    for _ in 0..2 {
        let nonce = server.challenge().await;
        let request = App::new("Mac", Platform::Mac).sign_in_request(HOST, "kim", &nonce);
        let answer = server.send("POST", "signin", "", Some(request)).await;
        assert_eq!(answer, refused);
    }
    let kept: (i64, i64) = rusqlite::Connection::open(&server.database)
        .unwrap()
        .query_row(
            "SELECT (SELECT count(*) FROM accounts), (SELECT count(*) FROM devices)",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .unwrap();
    assert_eq!(
        kept,
        (2, 2),
        "nothing is kept about someone who was refused"
    );

    early.start(&server, "alex").await;
    // A new token, signing in again, a new device, and the recovery code.
    assert_eq!(mac.ask_token(&server).await.1["state"], "active");
    let log = mac.log.clone();
    mac.sign_in(&server, "sam").await;
    assert_eq!(mac.state, "active");
    mac.log = log;
    mac.add(&server, &mut phone, "sam").await;
    let mut last = App::new("Last", Platform::Android);
    last.sign_in(&server, "sam").await;
    let (_, head) = last.get(&server, "head").await;
    let body = write_recover(
        mac.log.account(),
        head["sequence"].as_u64().unwrap(),
        &bytes(&head["previous"]),
        &last.record,
        &RecoveryCode::new(&random()).key().public(),
        0,
    );
    let entry = json!(Entry {
        signature: code.key().sign(&entry_message(&body)),
        signer: code.key().public(),
        body
    });
    assert_eq!(last.post(&server, "entries", entry).await, (OK, json!({})));

    // Whoever deletes the account has none, like anyone else.
    last.delete_account(&server).await;
    let request = last.sign_in_request(HOST, "sam", &server.challenge().await);
    let answer = server.send("POST", "signin", "", Some(request)).await;
    assert_eq!(answer, refused);
}

#[tokio::test]
async fn a_long_list_comes_in_pages() {
    let server = Server::start().await;
    let (mut mac, mut phone) = (
        App::new("Mac", Platform::Mac),
        App::new("Phone", Platform::Ios),
    );
    mac.start(&server, "sam").await;
    mac.add(&server, &mut phone, "sam").await;
    // As big as an entry can be.
    for _ in 0..40 {
        let recovery_key = Pair::new().public();
        let change = Change::Recovery {
            recovery_key: &recovery_key,
        };
        let mut body = mac.log.write(&change, 0);
        body.pop();
        body.extend_from_slice(br#","pad":""#);
        body.resize(MAX_BODY - 2, b'x');
        body.extend_from_slice(br#""}"#);
        let entry = Entry {
            signature: mac.viewer.sign(&entry_message(&body)),
            signer: mac.viewer.public(),
            body,
        };
        mac.log.append(entry.clone()).unwrap();
        assert_eq!(mac.post(&server, "entries", json!(entry)).await.0, OK);
    }
    let mut pages = 0;
    while phone.log.entries().len() < mac.log.entries().len() {
        let before = phone.log.entries().len();
        phone.read(&server).await;
        assert!((1..=20).contains(&(phone.log.entries().len() - before)));
        pages += 1;
    }
    assert_eq!((pages, phone.log.head()), (3, mac.log.head()));
    phone.read(&server).await;
}

#[tokio::test]
async fn the_profile_reaches_every_device_and_nobody_else() {
    let server = Server::start().await;
    let [mut mac, mut phone, mut waiting] =
        ["Mac", "Phone", "New"].map(|name| App::new(name, Platform::Mac));
    mac.start(&server, "sam").await;
    mac.add(&server, &mut phone, "sam").await;
    waiting.sign_in(&server, "sam").await;
    let put = async |app: &App, version: i64, body: &[u8]| {
        let profile = json!({ "version": version, "body": base64(body) });
        server
            .send("PUT", "profile", &app.token, Some(profile))
            .await
    };
    assert_eq!(
        mac.get(&server, "profile").await,
        (OK, json!({ "version": 0 }))
    );

    let mut live = phone.live(&server).await;
    assert_eq!(put(&mac, 1, b"one").await.0, OK);
    live.hint("profile").await;
    let one = json!({ "version": 1, "body": base64("one") });
    assert_eq!(phone.get(&server, "profile?have=0").await, (OK, one));
    // Nothing to send to whoever has it already.
    let known = phone.get(&server, "profile?have=1").await;
    assert_eq!(known, (OK, json!({ "version": 1 })));

    // Two devices at once: the second has to look first.
    assert_eq!(put(&phone, 1, b"other").await.0, 409);
    assert_eq!(put(&phone, 3, b"other").await.0, 409);
    assert_eq!(put(&phone, 2, b"two").await.0, OK);

    // Signed in isn't enough.
    assert_eq!(waiting.get(&server, "profile").await.0, 403);
    assert_eq!(put(&waiting, 3, b"three").await.0, 403);

    // A picture fits, and there is a limit.
    assert_eq!(put(&mac, 3, &[1; 128 * 1024]).await.0, OK);
    assert_eq!(put(&mac, 4, &[1; 128 * 1024 + 1]).await.0, 413);
    assert_eq!(put(&mac, 4, &[1; 200 * 1024]).await.0, 413);
}

// MARK: Files of older servers

/// Exactly as those servers made them, so never change these.
const OLD_TABLES: [&str; 3] = [
    "
CREATE TABLE accounts (id BLOB PRIMARY KEY, provider TEXT NOT NULL, subject TEXT NOT NULL, UNIQUE (provider, subject)) STRICT;
CREATE TABLE entries (
    account BLOB NOT NULL REFERENCES accounts ON DELETE CASCADE, sequence INTEGER NOT NULL,
    body BLOB NOT NULL, signer BLOB NOT NULL, signature BLOB NOT NULL, PRIMARY KEY (account, sequence)
) STRICT;
CREATE TABLE members (
    account BLOB NOT NULL REFERENCES accounts ON DELETE CASCADE, device BLOB NOT NULL, viewer_key BLOB NOT NULL,
    PRIMARY KEY (account, device)
) STRICT;
CREATE TABLE devices (
    id BLOB PRIMARY KEY, account BLOB NOT NULL REFERENCES accounts ON DELETE CASCADE,
    key BLOB NOT NULL, platform TEXT NOT NULL, seen INTEGER NOT NULL
) STRICT;
CREATE INDEX devices_by_account ON devices (account);
CREATE TABLE tokens (
    hash BLOB PRIMARY KEY, device BLOB NOT NULL REFERENCES devices ON DELETE CASCADE, expires INTEGER NOT NULL
) STRICT;
CREATE INDEX tokens_by_device ON tokens (device);
CREATE TABLE joins (
    id BLOB PRIMARY KEY, account BLOB NOT NULL REFERENCES accounts ON DELETE CASCADE,
    device BLOB NOT NULL REFERENCES devices ON DELETE CASCADE, commitment BLOB NOT NULL, expires INTEGER NOT NULL,
    answer_nonce BLOB, answer_head BLOB, answer_by BLOB, reveal_nonce BLOB, reveal_device BLOB,
    declined INTEGER NOT NULL DEFAULT 0
) STRICT;
CREATE INDEX joins_by_account ON joins (account);
CREATE INDEX joins_by_device ON joins (device);
PRAGMA user_version = 1;",
    "
CREATE TABLE profiles (
    account BLOB PRIMARY KEY REFERENCES accounts ON DELETE CASCADE, version INTEGER NOT NULL, body BLOB NOT NULL
) STRICT;
PRAGMA user_version = 2;",
    "
CREATE TABLE sign_ins (
    provider TEXT NOT NULL, subject TEXT NOT NULL, account BLOB NOT NULL REFERENCES accounts ON DELETE CASCADE,
    PRIMARY KEY (provider, subject)
) STRICT;
CREATE INDEX sign_ins_by_account ON sign_ins (account);
ALTER TABLE accounts ADD COLUMN address BLOB;
CREATE UNIQUE INDEX accounts_by_address ON accounts (address);
ALTER TABLE devices ADD COLUMN provider TEXT;
ALTER TABLE devices ADD COLUMN subject TEXT;
ALTER TABLE devices ADD COLUMN address BLOB;
CREATE TABLE address_key (one INTEGER PRIMARY KEY CHECK (one = 1), check_value BLOB NOT NULL) STRICT;
PRAGMA user_version = 3;",
];

/// The columns that an old file has, with everything in them.
fn contents(db: &rusqlite::Connection, columns: &[(String, String)]) -> Vec<Vec<String>> {
    let read = |(table, columns): &(String, String)| {
        let row = columns.replace(", ", ") || ' ' || quote(");
        let query = format!("SELECT quote({row}) FROM {table} ORDER BY 1");
        let mut query = db.prepare(&query).unwrap();
        let rows = query.query_map([], |row| row.get(0)).unwrap();
        rows.map(Result::unwrap).collect()
    };
    columns.iter().map(read).collect()
}

/// The same data in a file of an older server, and what is in it.
fn older(newer: &std::path::Path, tables: &[&str]) -> (std::path::PathBuf, Vec<(String, String)>) {
    let file = new_database();
    let db = rusqlite::Connection::open(&file).unwrap();
    db.execute_batch(&tables.concat()).unwrap();
    db.execute("ATTACH ?1 AS newer", [newer.to_str().unwrap()])
        .unwrap();
    // In the order they were made, so what a row refers to is there before it.
    let columns: Vec<(String, String)> = db
        .prepare(
            "SELECT name, (SELECT group_concat(name, ', ') FROM pragma_table_info(tables.name))
             FROM main.sqlite_schema AS tables WHERE type = 'table' ORDER BY rowid",
        )
        .unwrap()
        .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))
        .unwrap()
        .map(Result::unwrap)
        .collect();
    for (table, names) in &columns {
        let copy = format!("INSERT INTO main.{table} ({names}) SELECT {names} FROM newer.{table}");
        db.execute(&copy, []).unwrap();
    }
    (file, columns)
}

#[tokio::test]
async fn an_older_file_gets_what_is_new_and_loses_nothing() {
    for version in 1..=OLD_TABLES.len() {
        let server = Server::start().await;
        let [mut mac, mut phone, mut waiting, mut stranger] = [
            ("Mac", Platform::Mac),
            ("Phone", Platform::Ios),
            ("Waiting", Platform::Windows),
            ("Stranger", Platform::Linux),
        ]
        .map(|(name, platform)| App::new(name, platform));
        mac.start(&server, "sam").await;
        mac.add(&server, &mut phone, "sam").await;
        stranger.start(&server, "kim").await;
        waiting.sign_in(&server, "sam").await;
        let join = waiting.ask_to_join(&server, &random()).await;
        for app in [&mac, &stranger] {
            let profile = json!({ "version": 1, "body": base64("Sam") });
            let saved = server.send("PUT", "profile", &app.token, Some(profile));
            assert_eq!(saved.await.0, OK);
        }
        // What only comes with Apple's and Google's sign-ins.
        server.sql(
            "INSERT INTO sign_ins SELECT 'apple', 'a-1', id FROM accounts WHERE subject = 'sam';
             UPDATE accounts SET address = x'A1' WHERE subject = 'sam';
             INSERT INTO address_key VALUES (1, x'A2')",
        );
        let newer = server.stop().await;
        let (file, columns) = older(&newer, &OLD_TABLES[..version]);
        for end in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{}{end}", newer.display()));
        }
        let open = |file: &std::path::Path| rusqlite::Connection::open(file).unwrap();
        let before = contents(&open(&file), &columns);
        assert!(before.iter().all(|rows| !rows.is_empty()), "{before:?}");

        let server = Server::start_with(|config| config.database = file).await;
        let db = open(&server.database);
        assert_eq!(contents(&db, &columns), before);
        let mut broken = db.prepare("PRAGMA foreign_key_check").unwrap();
        assert!(!broken.exists([]).unwrap());
        let is_whole: String = db
            .query_row("PRAGMA integrity_check", [], |row| row.get(0))
            .unwrap();
        assert_eq!(is_whole, "ok");

        // The lists still add up, and everything goes on where it was.
        for app in [&mut mac, &mut phone, &mut stranger] {
            let known = app.log.head();
            app.log = AccountLog::new(app.log.account());
            app.read(&server).await;
            assert_eq!(app.log.head(), known);
        }
        let profile = mac.get(&server, "profile").await.1;
        assert_eq!(profile["version"], if version == 1 { 0 } else { 1 });
        assert_eq!(phone.join(&server, &join).await["id"], json!(join));
        mac.add(&server, &mut waiting, "sam").await;
        phone.read(&server).await;
        assert_eq!(phone.log.devices().len(), 3);

        // What belongs to an account still goes with it, and only that.
        mac.delete_account(&server).await;
        assert_eq!(phone.ask_token(&server).await.0, 401);
        assert_eq!(stranger.get(&server, "entries").await.0, OK);
        let accounts = "SELECT count(*) FROM accounts";
        let left: i64 = db.query_row(accounts, [], |row| row.get(0)).unwrap();
        assert_eq!(left, 1);
    }
}
