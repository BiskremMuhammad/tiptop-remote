//! The two WebSockets, limits, and starting and stopping.
mod common;
use common::*;
use futures_util::{SinkExt, StreamExt};
use serde_json::json;
use std::{
    io::Read,
    process::{Command, Stdio},
    time::{Duration, Instant},
};
use tiptop_account::*;
use tiptop_server::{Config, Store, serve};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    time::{sleep, timeout},
};
use tokio_tungstenite::tungstenite::{Bytes, Message};

/// A phone and a PC on one account. The PC is online and can be opened.
async fn pair(server: &Server) -> (App, App, Socket) {
    let (mut phone, mut pc) = (
        App::new("Phone", Platform::Ios),
        App::new("PC", Platform::Windows),
    );
    phone.start(server, "sam").await;
    phone.add(server, &mut pc, "sam").await;
    let live = pc.host(server).await;
    (phone, pc, live)
}

async fn relay(server: &Server, phone: &App, pc: &App, pc_live: &mut Socket) -> (Socket, Socket) {
    let viewer = phone
        .socket(server, &format!("relay?to={}", pc.id()))
        .await
        .unwrap();
    let call = pc_live.call().await;
    (
        viewer,
        pc.socket(server, &format!("relay?call={call}"))
            .await
            .unwrap(),
    )
}

/// What `app` hears about `other`.
async fn find(server: &Server, app: &App, other: &App) -> Option<serde_json::Value> {
    let (_, answer) = app.get(server, "devices").await;
    let devices = answer["devices"].as_array().unwrap().clone();
    devices
        .into_iter()
        .find(|d| d["id"] == other.id().to_string())
}

#[tokio::test]
async fn a_device_that_stays_connected_is_noted_again() {
    let server = Server::start().await;
    let (mut phone, pc, _pc_live) = pair(&server).await;
    let mut mac = App::new("Mac", Platform::Mac);
    phone.add(&server, &mut mac, "sam").await;
    let _mac_live = mac.host(&server).await;
    let seen = async |app: &App| find(&server, &phone, app).await.unwrap()["lastSeen"].as_i64();
    // The PC was noted two hours ago and the Mac half an hour ago. The phone isn't connected.
    let started = seen(&pc).await.unwrap();
    let minute = 60_000;
    let (old, recent) = (started - 120 * minute, started - 30 * minute);
    server.sql(&format!("UPDATE devices SET seen = {old}"));
    server.sql(&format!(
        "UPDATE devices SET seen = {recent} WHERE id = x'{}'",
        mac.id()
    ));

    // The next time it cleans up.
    tokio::time::pause();
    tokio::time::advance(Duration::from_secs(60)).await;
    tokio::time::resume();
    let noted = async {
        while seen(&pc).await.unwrap() < started {
            sleep(Duration::from_millis(5)).await;
        }
    };
    timeout(Duration::from_secs(60), noted).await.unwrap();
    assert_eq!(seen(&mac).await, Some(recent));
    assert_eq!(seen(&phone).await, Some(old));
}

#[tokio::test]
async fn the_relay_passes_bytes_both_ways_untouched() {
    let server = Server::start().await;
    let (phone, pc, mut pc_live) = pair(&server).await;
    let path = format!("relay?to={}", pc.id());
    let mut viewer = phone.socket(&server, &path).await.unwrap();
    // The viewer doesn't wait for the host before it speaks.
    viewer.send(Message::binary("hello")).await;
    let call = pc_live.call().await;
    assert_eq!(
        phone
            .socket(&server, &format!("relay?call={call}"))
            .await
            .err(),
        Some(404),
        "only the host may answer"
    );
    let mut host = pc
        .socket(&server, &format!("relay?call={call}"))
        .await
        .unwrap();
    assert_eq!(
        pc.socket(&server, &format!("relay?call={call}"))
            .await
            .err(),
        Some(404),
        "and only once"
    );
    assert_eq!(host.next().await, Some(Message::binary("hello")));

    let largest: Vec<u8> = (0..64 * 1024).map(|i| (i % 251) as u8).collect();
    for size in [0, 1, 1000, largest.len()] {
        let message = Message::binary(largest[..size].to_vec());
        viewer.send(message.clone()).await;
        assert_eq!(host.next().await, Some(message.clone()));
        host.send(message.clone()).await;
        assert_eq!(viewer.next().await, Some(message));
    }

    // Two at once don't mix.
    let (mut viewer2, mut host2) = relay(&server, &phone, &pc, &mut pc_live).await;
    viewer.send(Message::binary("one")).await;
    viewer2.send(Message::binary("two")).await;
    assert_eq!(host2.next().await, Some(Message::binary("two")));
    assert_eq!(host.next().await, Some(Message::binary("one")));

    // What was sent just before closing still arrives, even with messages to the closing side still unread.
    for _ in 0..4 {
        viewer.send(Message::binary(largest.clone())).await;
    }
    host.send(Message::binary("denied")).await;
    host.0.close(None).await.unwrap();
    let (messages, code) = viewer.closed().await;
    assert_eq!(
        (messages.last(), code),
        (Some(&Message::binary("denied")), 1000)
    );
}

#[tokio::test]
async fn the_relay_refuses_what_it_should() {
    let server = Server::start_with(|config| config.call_wait = Duration::from_millis(300)).await;
    let (phone, pc, mut pc_live) = pair(&server).await;
    let to = |id: Id| format!("relay?to={id}");
    assert_eq!(
        phone.socket(&server, &to(phone.id())).await.err(),
        Some(404),
        "itself"
    );
    assert_eq!(
        phone.socket(&server, &to(Id([1; 16]))).await.err(),
        Some(404),
        "nobody"
    );
    assert_eq!(phone.socket(&server, "relay").await.err(), Some(400));
    assert_eq!(phone.socket(&server, "relay?to=x").await.err(), Some(400));
    let both = format!("relay?to={}&call={}", pc.id(), pc.id());
    assert_eq!(phone.socket(&server, &both).await.err(), Some(400));
    // Online but not hosting.
    let _phone_live = phone.live(&server).await;
    assert_eq!(pc.socket(&server, &to(phone.id())).await.err(), Some(404));

    // The host never comes. A late one finds nothing.
    let mut viewer = phone.socket(&server, &to(pc.id())).await.unwrap();
    let call = pc_live.call().await;
    assert_eq!(viewer.closed().await.1, 1013);
    for _ in 0..100 {
        match pc.socket(&server, &format!("relay?call={call}")).await {
            Err(status) => {
                assert_eq!(status, 404);
                break;
            }
            Ok(mut late) => assert_eq!(late.next().await, None),
        }
    }

    let (mut viewer, mut host) = relay(&server, &phone, &pc, &mut pc_live).await;
    viewer.send(Message::text("text")).await;
    assert_eq!(host.closed().await, (vec![], 1008));
    let (mut viewer, mut host) = relay(&server, &phone, &pc, &mut pc_live).await;
    let _ = viewer.0.send(Message::binary(vec![0; 64 * 1024 + 1])).await;
    assert_eq!(
        host.closed().await.0,
        vec![],
        "too large, so nothing passes"
    );

    pc_live.send(Message::text(r#"{"hosting":false}"#)).await;
    for _ in 0..100 {
        if phone.socket(&server, &to(pc.id())).await.is_err() {
            break;
        }
    }
    assert_eq!(phone.socket(&server, &to(pc.id())).await.err(), Some(404));
}

#[tokio::test]
async fn a_slow_receiver_slows_the_sender_down() {
    let server = Server::start().await;
    let (phone, pc, mut pc_live) = pair(&server).await;
    let (mut viewer, mut host) = relay(&server, &phone, &pc, &mut pc_live).await;
    // The host reads nothing. Without backpressure this would go on until the server ran out of memory.
    let part = |number: u32| Message::binary(Bytes::from(number.to_be_bytes().repeat(16 * 1024)));
    let mut sent = 0;
    while let Ok(result) = timeout(Duration::from_millis(500), viewer.0.send(part(sent))).await {
        result.unwrap();
        sent += 1;
        assert!(sent < 1000, "64 MB went somewhere");
    }
    // The message under way when time ran out is still in the client's own buffer. Then all of it arrives, in order.
    let (mut to_host, _from_host) = viewer.0.split();
    let flush = tokio::spawn(async move { (to_host.flush().await, to_host) });
    for number in 0..sent {
        assert!(
            host.next().await == Some(part(number)),
            "{number} of {sent}"
        );
    }
    flush.abort();
}

#[tokio::test]
async fn the_relay_keeps_to_its_speed_and_its_day() {
    let server = Server::start_with(|config| {
        config.relay_speed = 100_000;
        config.relay_per_account = 300_000;
    })
    .await;
    let (phone, pc, mut pc_live) = pair(&server).await;
    let (mut viewer, mut host) = relay(&server, &phone, &pc, &mut pc_live).await;
    let part = || Message::binary(vec![7; 50_000]);
    let start = Instant::now();
    for _ in 0..6 {
        viewer.send(part()).await;
        assert!(host.next().await == Some(part()));
    }
    // Two seconds' worth goes through at once. The rest comes at the speed: 250,000 bytes are paid for by then.
    let took = start.elapsed();
    assert!(took > Duration::from_millis(400), "{took:?}");
    viewer.send(part()).await;
    assert_eq!(viewer.closed().await.1, 1013);
    assert_eq!(host.closed().await.1, 1013);
    let to = format!("relay?to={}", pc.id());
    assert_eq!(phone.socket(&server, &to).await.err(), Some(429));
}

/// The share belongs to the person, whichever account they have by now.
#[tokio::test]
async fn a_new_account_brings_no_new_share_of_the_relay() {
    let server = Server::start_with(|config| config.relay_per_account = 100_000).await;
    let (phone, pc, mut pc_live) = pair(&server).await;
    let (mut viewer, mut host) = relay(&server, &phone, &pc, &mut pc_live).await;
    for _ in 0..2 {
        viewer.send(Message::binary(vec![7; 50_000])).await;
        host.next().await;
    }
    phone.delete_account(&server).await;
    let (phone, pc, _pc_live) = pair(&server).await;
    let to = format!("relay?to={}", pc.id());
    assert_eq!(phone.socket(&server, &to).await.err(), Some(429));

    let (mut other, mut other_pc) = (
        App::new("Phone", Platform::Android),
        App::new("PC", Platform::Windows),
    );
    other.start(&server, "kim").await;
    other.add(&server, &mut other_pc, "kim").await;
    let mut live = other_pc.host(&server).await;
    relay(&server, &other, &other_pc, &mut live).await;
}

/// They cost the server as much work as larger ones.
#[tokio::test]
async fn pings_and_empty_messages_count_and_wait_their_turn() {
    for message in [Message::Ping(Bytes::new()), Message::binary("")] {
        let server = Server::start_with(|config| {
            config.relay_speed = 64_000;
            config.relay_per_account = 64 * 2500;
        })
        .await;
        let (phone, pc, mut pc_live) = pair(&server).await;
        let (viewer, mut host) = relay(&server, &phone, &pc, &mut pc_live).await;
        let start = Instant::now();
        let (mut to_host, _from_host) = viewer.0.split();
        let send = tokio::spawn(async move {
            for _ in 0..2600 {
                if to_host.send(message.clone()).await.is_err() {
                    break;
                }
            }
        });
        let ended = timeout(Duration::from_secs(4), host.closed()).await;
        send.abort();
        assert_eq!(ended.map(|(_, code)| code), Ok(1013));
        // A thousand a second, after two seconds' worth at once.
        let took = start.elapsed();
        assert!(took > Duration::from_millis(400), "{took:?}");
        let to = format!("relay?to={}", pc.id());
        assert_eq!(phone.socket(&server, &to).await.err(), Some(429));
    }
}

#[tokio::test]
async fn the_relays_of_an_account_share_one_speed() {
    let server = Server::start_with(|config| config.relay_speed = 100_000).await;
    let (phone, pc, mut pc_live) = pair(&server).await;
    let mut relays = vec![];
    for _ in 0..4 {
        relays.push(relay(&server, &phone, &pc, &mut pc_live).await);
    }
    let part = || Message::binary(vec![7; 50_000]);
    let start = Instant::now();
    for _ in 0..3 {
        for (viewer, host) in &mut relays {
            viewer.send(part()).await;
            assert!(host.next().await == Some(part()));
        }
    }
    // Two seconds' worth goes through at once, and one more message in each. Then they wait for each other.
    let took = start.elapsed();
    assert!(took > Duration::from_millis(1000), "{took:?}");
    // The way back has its own.
    let start = Instant::now();
    for (viewer, host) in &mut relays {
        host.send(part()).await;
        assert!(viewer.next().await == Some(part()));
    }
    let took = start.elapsed();
    assert!(took < Duration::from_millis(500), "{took:?}");
}

/// Whoever lost the network a few times has old relays that nobody noticed are dead.
#[tokio::test]
async fn the_server_has_a_limit_of_relays_for_everyone_together() {
    let server = Server::start_with(|config| {
        assert_eq!(config.relays, 300);
        config.relays = 2;
    })
    .await;
    let (phone, pc, mut pc_live) = pair(&server).await;
    let (viewer, host) = relay(&server, &phone, &pc, &mut pc_live).await;
    let _second = relay(&server, &phone, &pc, &mut pc_live).await;
    let to = format!("relay?to={}", pc.id());
    assert_eq!(phone.socket(&server, &to).await.err(), Some(503));
    drop((viewer, host));
    // One that ended makes room, a moment later.
    timeout(Duration::from_secs(5), async {
        while phone.socket(&server, &to).await.is_err() {
            sleep(Duration::from_millis(50)).await;
        }
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn an_account_has_four_relays_and_opening_the_same_computer_again_ends_the_oldest() {
    let server = Server::start().await;
    let (mut phone, pc, mut pc_live) = pair(&server).await;
    let mut laptop = App::new("Laptop", Platform::Mac);
    phone.add(&server, &mut laptop, "sam").await;
    let mut laptop_live = laptop.host(&server).await;
    let mut other = relay(&server, &phone, &laptop, &mut laptop_live).await;
    let mut relays = vec![];
    for _ in 0..3 {
        relays.push(relay(&server, &phone, &pc, &mut pc_live).await);
    }
    let mut newest = relay(&server, &phone, &pc, &mut pc_live).await;
    assert_eq!(relays[0].0.closed().await.1, 1000);
    assert_eq!(relays[0].1.closed().await.1, 1000);
    for (viewer, host) in [&mut newest, &mut other]
        .into_iter()
        .chain(&mut relays[1..])
    {
        viewer.send(Message::binary("still here")).await;
        assert_eq!(host.next().await, Some(Message::binary("still here")));
    }
    // Another device's relays don't make room.
    let to = format!("relay?to={}", laptop.id());
    assert_eq!(pc.socket(&server, &to).await.err(), Some(404));
}

#[tokio::test]
async fn health_says_which_build_runs() {
    let server = Server::start_with(|config| config.build = "abc".into()).await;
    let answer = server.send_raw("GET", "health", &[], String::new()).await;
    assert_eq!(answer, (OK, json!({ "build": "abc" })));
}

#[tokio::test]
async fn live_says_who_is_online_and_hosting() {
    let server = Server::start().await;
    let (phone, pc, pc_live) = pair(&server).await;
    let mut phone_live = phone.live(&server).await;
    phone_live.hint("devices").await;
    let of_pc = async || {
        let (_, answer) = phone.get(&server, "devices").await;
        answer["devices"]
            .as_array()
            .unwrap()
            .iter()
            .find(|d| d["id"] == pc.id().to_string())
            .unwrap()
            .clone()
    };
    let now = of_pc().await;
    assert_eq!(
        (&now["online"], &now["hosting"]),
        (&json!(true), &json!(true))
    );
    assert!(now["lastSeen"].as_i64().unwrap() > 1_700_000_000_000);

    // A second connection of the same device takes over. The first one's end doesn't put it offline.
    let mut newer = pc.live(&server).await;
    let mut old = pc_live;
    assert_eq!(old.closed().await.1, 1000);
    drop(old);
    phone_live.quiet().await;
    let now = of_pc().await;
    assert_eq!(
        (&now["online"], &now["hosting"]),
        (&json!(true), &json!(false))
    );
    newer.send(Message::text("rubbish")).await;
    newer.send(Message::text(r#"{"hosting":true}"#)).await;
    phone_live.hint("devices").await;
    assert_eq!(of_pc().await["hosting"], true);
    newer.0.close(None).await.unwrap();
    phone_live.hint("devices").await;
    assert_eq!(of_pc().await["online"], false);

    // Too much talk ends the connection.
    let mut chatty = pc.live(&server).await;
    for _ in 0..1000 {
        if chatty.0.send(Message::text("{}")).await.is_err() {
            break;
        }
    }
    assert!(
        timeout(Duration::from_secs(5), async {
            while let Some(Ok(_)) = chatty.0.next().await {}
        })
        .await
        .is_ok()
    );
}

/// A computer says so when it connects, which is before anyone approved it. It must not have to say it again.
#[tokio::test]
async fn a_computer_can_be_opened_as_soon_as_it_is_added() {
    let server = Server::start().await;
    let (mut phone, mut pc) = (
        App::new("Phone", Platform::Ios),
        App::new("PC", Platform::Windows),
    );
    phone.start(&server, "sam").await;
    let mut phone_live = phone.live(&server).await;
    pc.sign_in(&server, "sam").await;
    let mut pc_live = pc.live(&server).await;
    pc_live.send(Message::text(r#"{"hosting":true}"#)).await;
    phone_live.quiet().await;
    assert_eq!(
        find(&server, &phone, &pc).await,
        None,
        "Nothing about it before it is added"
    );
    assert_eq!(
        phone
            .socket(&server, &format!("relay?to={}", pc.id()))
            .await
            .err(),
        Some(404)
    );
    let record = pc.record.clone();
    phone.change(&server, Change::Add { record: &record }).await;
    phone_live.hint("entries").await;
    let now = find(&server, &phone, &pc).await.unwrap();
    assert_eq!(
        (&now["online"], &now["hosting"]),
        (&json!(true), &json!(true))
    );
    relay(&server, &phone, &pc, &mut pc_live).await;
}

#[tokio::test]
async fn silent_connections_end_and_living_ones_stay() {
    let server = Server::start_with(|config| config.heartbeat = Duration::from_millis(100)).await;
    let (phone, pc, mut pc_live) = pair(&server).await;
    // Reading is what answers pings.
    let mut phone_live = phone.live(&server).await;
    let reading = tokio::spawn(async move {
        timeout(Duration::from_secs(1), phone_live.closed())
            .await
            .is_err()
    });
    // This one never reads, like a phone that lost its network.
    let mut silent = TcpStream::connect(server.address).await.unwrap();
    let path = format!("relay?to={}", pc.id());
    let request = format!(
        "GET /v1/{path} HTTP/1.1\r\nhost: x\r\nauthorization: Bearer {}\r\nconnection: upgrade\r\nupgrade: websocket\r\n\
         sec-websocket-version: 13\r\nsec-websocket-key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n",
        phone.token
    );
    silent.write_all(request.as_bytes()).await.unwrap();
    let call = pc_live.call().await;
    let mut host = pc
        .socket(&server, &format!("relay?call={call}"))
        .await
        .unwrap();
    let start = Instant::now();
    assert_eq!(host.closed().await.1, 1000);
    assert!(
        start.elapsed() > Duration::from_millis(250) && start.elapsed() < Duration::from_secs(3)
    );
    let mut rest = vec![];
    timeout(Duration::from_secs(5), silent.read_to_end(&mut rest))
        .await
        .unwrap()
        .unwrap();
    assert!(
        reading.await.unwrap(),
        "a connection that answers pings stays"
    );
}

/// Whoever has only the owner's Google or Apple account, or a device that was removed.
#[tokio::test]
async fn an_outsider_cannot_keep_the_owner_from_removing_a_device() {
    let server = Server::start().await;
    let (mut mac, mut laptop) = (
        App::new("Mac", Platform::Mac),
        App::new("Laptop", Platform::Mac),
    );
    let mut old = App::new("Old", Platform::Windows);
    mac.start(&server, "sam").await;
    mac.add(&server, &mut laptop, "sam").await;
    mac.add(&server, &mut old, "sam").await;
    mac.change(&server, Change::Remove { device: old.id() })
        .await;
    let mut live = mac.live(&server).await;
    let mut thief = App::new("Thief", Platform::Ios);
    thief.sign_in(&server, "sam").await;
    old.token = old.ask_token(&server).await.1["token"]
        .as_str()
        .unwrap()
        .into();

    let junk = json!({ "body": base64(b"{}"), "signer": base64([4u8; 65]), "signature": base64([1u8; 64]) });
    for device in [&thief, &old] {
        let mut last = OK;
        for _ in 0..70 {
            last = device.post(&server, "entries", junk.clone()).await.0;
        }
        assert_eq!(last, 429);
        let mut socket = device.live(&server).await;
        for _ in 0..400 {
            if socket.0.send(Message::text("x")).await.is_err() {
                break;
            }
        }
        // Cut off. With messages of ours still unread, the network may lose the code.
        assert!([1008, 0].contains(&socket.closed().await.1));
    }
    // The laptop was stolen too, and does the same from the list.
    for _ in 0..70 {
        laptop.post(&server, "entries", junk.clone()).await;
    }
    assert_eq!(laptop.post(&server, "entries", junk.clone()).await.0, 429);

    mac.change(
        &server,
        Change::Remove {
            device: laptop.id(),
        },
    )
    .await;
    assert_eq!(mac.get(&server, "devices").await.0, OK);
    live.send(Message::text(r#"{"hosting":true}"#)).await;
    assert_eq!(laptop.get(&server, "entries").await.0, 401);
}

#[tokio::test]
async fn an_outsider_cannot_push_out_the_owners_new_phone() {
    let server = Server::start().await;
    let (mut mac, mut phone) = (
        App::new("Mac", Platform::Mac),
        App::new("Phone", Platform::Ios),
    );
    mac.start(&server, "sam").await;
    phone.sign_in(&server, "sam").await;
    let nonce = random();
    let mut refused = 0;
    for _ in 0..20 {
        let fake = App::new("Fake", Platform::Ios);
        let request = fake.sign_in_request(HOST, "sam", &server.challenge().await);
        let (status, answer) = server.send("POST", "signin", "", Some(request)).await;
        if status == 429 {
            refused += 1;
            continue;
        }
        let ask = json!({ "commit": base64([0; 32]) });
        let token = answer["token"].as_str().unwrap();
        assert_eq!(server.send("POST", "joins", token, Some(ask)).await.0, OK);
    }
    assert_eq!(refused, 16, "two of the six at once are the owner's own");
    let join = phone.ask_to_join(&server, &nonce).await;
    assert_eq!(mac.answer(&server, &join, &random()).await.0, OK);
    // A device that is known here may come back as often as it likes, and other accounts notice nothing.
    phone.sign_in(&server, "sam").await;
    App::new("Mac", Platform::Mac).start(&server, "kim").await;
}

#[tokio::test]
async fn only_so_many_devices_can_wait() {
    let server = Server::start_with(|config| config.loose_limits = true).await;
    let mut mac = App::new("Mac", Platform::Mac);
    mac.start(&server, "sam").await;
    let mut waiting = vec![];
    let mut first = None;
    for number in 0..17 {
        let mut device = App::new("X", Platform::Linux);
        device.sign_in(&server, "sam").await;
        if number == 0 {
            first = Some(device.live(&server).await);
        }
        device.ask_to_join(&server, &random()).await;
        waiting.push(device);
        sleep(Duration::from_millis(2)).await;
    }
    assert_eq!(
        waiting[0].get(&server, "head").await.0,
        401,
        "the oldest made room"
    );
    assert_eq!(
        first.unwrap().closed().await.1,
        1008,
        "and doesn't keep its connection"
    );
    assert_eq!(waiting[1].get(&server, "head").await.0, OK);
    assert_eq!(
        mac.get(&server, "joins").await.1["joins"]
            .as_array()
            .unwrap()
            .len(),
        16
    );
    assert_eq!(
        mac.get(&server, "devices").await.0,
        OK,
        "a listed device never does"
    );
    for device in &waiting[1..] {
        let mut live = device.live(&server).await;
        // The first ping comes once the server has let it in.
        assert!(matches!(live.0.next().await, Some(Ok(Message::Ping(_)))));
    }
    mac.host(&server).await;
}

#[tokio::test]
async fn limits_hold() {
    let server = Server::start().await;
    let mut mac = App::new("Mac", Platform::Mac);
    mac.start(&server, "sam").await;
    let large = json!({ "body": "A".repeat(20_000) });
    assert_eq!(
        mac.post(&server, "entries", large).await,
        (413, json!({ "error": "tooLong" }))
    );
    assert_eq!(
        mac.get(&server, "nothing").await,
        (404, json!({ "error": "notFound" }))
    );
    assert_eq!(
        server.send("PUT", "entries", "", None).await,
        (405, json!({ "error": "method" }))
    );

    let mut refused = 0;
    for _ in 0..100 {
        refused += u32::from(
            server.send("POST", "challenge", "", None).await
                == (429, json!({ "error": "tooMany" })),
        );
    }
    assert!(refused > 10, "{refused}");
    // One caller's limit is not another's, but only a proxy we trust can say who is calling.
    let from = [("x-forwarded-for", "192.0.2.1")];
    assert_eq!(
        server
            .send_raw("POST", "challenge", &from, String::new())
            .await
            .0,
        429
    );
}

#[tokio::test]
async fn behind_a_proxy_each_caller_has_its_own_limit() {
    let server = Server::start_with(|config| config.behind_proxy = true).await;
    let ask = async |from: &str| {
        server
            .send_raw(
                "POST",
                "challenge",
                &[("x-forwarded-for", from)],
                String::new(),
            )
            .await
            .0
    };
    let mut last = OK;
    for number in 0..120 {
        last = ask(&format!("198.51.100.{number}, 192.0.2.1")).await;
    }
    assert_eq!(last, 429, "writing other addresses in front doesn't help");
    assert_eq!(ask("192.0.2.2").await, OK);
}

#[tokio::test]
async fn everything_is_there_after_a_restart_and_in_a_backup() {
    let server = Server::start().await;
    let (mut phone, pc, mut pc_live) = pair(&server).await;
    let copy = new_database();
    Store::backup(&server.database, &copy).unwrap();
    assert!(
        Store::backup(&server.database, &copy).is_err(),
        "never over an older copy"
    );
    #[cfg(unix)]
    for file in [&copy, &server.database] {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(
            std::fs::metadata(file).unwrap().permissions().mode() & 0o777,
            0o600
        );
    }

    let old = server.challenge().await;
    let database = server.stop().await;
    assert_eq!(pc_live.closed().await.1, 1001);
    let rest = std::fs::metadata(format!("{}-wal", database.display()));
    assert!(
        rest.map_or(0, |rest| rest.len()) == 0,
        "one file when stopped"
    );
    for database in [database, copy] {
        let server = Server::start_with(|config| config.database = database).await;
        assert_eq!(phone.get(&server, "devices").await.0, OK);
        phone.log = AccountLog::new(phone.log.account());
        phone.read(&server).await;
        assert_eq!(phone.log.devices().len(), 2);
        // A nonce from before the restart is a bad request, not a failed sign-in: that would sign the device out.
        let signature = pc.key.sign(&token_message(HOST, &old));
        let request =
            json!({ "deviceId": pc.id(), "nonce": base64(old), "signature": base64(signature) });
        assert_eq!(
            server.send("POST", "token", "", Some(request)).await,
            (400, json!({ "error": "nonce" }))
        );
        assert_eq!(pc.ask_token(&server).await.1["state"], "active");
    }
}

#[tokio::test]
async fn forgotten_sign_ins_go_and_lists_stay() {
    let server = Server::start().await;
    let (phone, mut pc, _pc_live) = pair(&server).await;
    let mut waiting = App::new("Waiting", Platform::Linux);
    waiting.sign_in(&server, "sam").await;
    pc.log = phone.log.clone();
    let mut nobody = App::new("Nobody", Platform::Linux);
    nobody.sign_in(&server, "alex").await;
    server.sql("UPDATE devices SET seen = 1; UPDATE tokens SET expires = 1");
    let database = server.stop().await;
    // It cleans when it starts, and every minute after.
    let server = Server::start_with(|config| config.database = database).await;
    let db = rusqlite::Connection::open(&server.database).unwrap();
    let accounts = || -> i64 {
        db.query_row("SELECT count(*) FROM accounts", [], |row| row.get(0))
            .unwrap()
    };
    for _ in 0..1000 {
        if accounts() == 1 {
            break;
        }
        sleep(Duration::from_millis(5)).await;
    }
    assert_eq!(accounts(), 1);
    assert_eq!(waiting.ask_token(&server).await.0, 401);
    assert_eq!(nobody.ask_token(&server).await.0, 401);
    assert_eq!(phone.ask_token(&server).await.1["state"], "active");
    assert_eq!(pc.ask_token(&server).await.1["state"], "active");
}

#[tokio::test]
async fn the_test_provider_never_runs_in_public() {
    let mut config = Config::new(vec![HOST.into()], new_database());
    config.test_provider = true;
    let database = config.database.clone();
    let listener = TcpListener::bind("0.0.0.0:0").await.unwrap();
    let error = serve(listener, config, std::future::pending())
        .await
        .unwrap_err();
    assert!(error.contains("private address"), "{error}");
    assert!(!database.exists());

    let server = Server::start_with(|config| config.test_provider = false).await;
    let nonce = server.challenge().await;
    let request = App::new("Mac", Platform::Mac).sign_in_request(HOST, "sam", &nonce);
    let refused = (400, json!({ "error": "provider" }));
    assert_eq!(
        server.send("POST", "signin", "", Some(request)).await,
        refused
    );

    // The program itself, as it is started for real.
    let test = ["--test-provider"].as_slice();
    let (near, apple) = ("127.0.0.1:0", "Never run it");
    for (arguments, listen, setting, reason) in [
        (test, "0.0.0.0:0", None, "private address"),
        (test, near, Some(("TIPTOP_BEHIND_PROXY", "1")), apple),
        (test, near, Some(("TIPTOP_APPLE_CLIENT_IDS", "app")), apple),
        (test, near, Some(("TIPTOP_APPLE_SERVICES_ID", "web")), apple),
        (&[], near, None, "Nobody could sign in"),
    ] {
        let error = Running::start(arguments, listen, setting).refusal().await;
        assert!(error.contains(reason), "{setting:?}: {error}");
    }
}

/// Ends the program with the test, also when the test fails.
struct Running(std::process::Child);

impl Running {
    /// Never with the settings of whoever runs the tests, and always with a database of its own.
    fn start<'a>(
        arguments: &[&str],
        listen: &str,
        settings: impl IntoIterator<Item = (&'a str, &'a str)>,
    ) -> Self {
        let mut program = Command::new(env!("CARGO_BIN_EXE_tiptop-server"));
        program.args(arguments).env_clear().stderr(Stdio::piped());
        program.envs([("TIPTOP_HOST", HOST), ("TIPTOP_LISTEN", listen)]);
        program.env("TIPTOP_DATABASE", new_database());
        Self(program.envs(settings).spawn().unwrap())
    }

    /// What it says when it doesn't start. A test must not wait forever for one that does.
    async fn refusal(mut self) -> String {
        let since = Instant::now();
        while self.0.try_wait().unwrap().is_none() {
            assert!(since.elapsed() < Duration::from_secs(10), "it started");
            sleep(Duration::from_millis(20)).await;
        }
        assert!(!self.0.wait().unwrap().success());
        let mut error = String::new();
        let mut stderr = self.0.stderr.take().unwrap();
        stderr.read_to_string(&mut error).unwrap();
        error
    }
}

impl Drop for Running {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

/// The program itself with only what Apple's sign-in in a browser needs.
#[tokio::test]
async fn the_settings_for_apple_in_a_browser_arrive() {
    let settings = |services_id, fingerprint| {
        [
            ("TIPTOP_APPLE_SERVICES_ID", services_id),
            ("TIPTOP_ANDROID_FINGERPRINTS", fingerprint),
        ]
    };
    for (services_id, fingerprint, reason) in [
        ("web", "AB:CD", "SHA-256 fingerprints"),
        ("web,other", "", "is one id"),
    ] {
        let wrong = Running::start(&[], "127.0.0.1:0", settings(services_id, fingerprint));
        let error = wrong.refusal().await;
        assert!(error.contains(reason), "{error}");
    }

    let free = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = free.local_addr().unwrap().to_string();
    drop(free);
    let _server = Running::start(&[], &address, settings("web", &"ab".repeat(32)));
    let get = async |path: &str| {
        for _ in 0..200 {
            if let Ok(mut stream) = TcpStream::connect(&address).await {
                let request =
                    format!("GET {path} HTTP/1.1\r\nHost: {HOST}\r\nConnection: close\r\n\r\n");
                stream.write_all(request.as_bytes()).await.unwrap();
                let mut answer = String::new();
                stream.read_to_string(&mut answer).await.unwrap();
                return answer;
            }
            sleep(Duration::from_millis(50)).await;
        }
        panic!("the server didn't start")
    };
    let page = get("/v1/apple/app").await;
    assert!(page.starts_with("HTTP/1.1 200"), "{page}");
    let links = get("/.well-known/assetlinks.json").await;
    assert!(links.contains(&["AB"; 32].join(":")), "{links}");
}
