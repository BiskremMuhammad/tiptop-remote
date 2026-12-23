//! One end of a connection, for `RustInteropTests` in RemoteKit: Swift runs this and opens it, or is opened by it.
//!
//! Reads one line of JSON (`Scenario`), and writes one with the port if it is the host, then one with what happened. After
//! opening it decodes each message it gets into the Rust type, encodes that again and sends it back, until `releaseAll`.
//! With `pictures` it runs a real viewer session instead, until that many arrived.

#[path = "../tests/support/mod.rs"]
mod support;

use std::{io::Write, sync::Arc, time::Duration};

use base64::{Engine, engine::general_purpose::STANDARD};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use serde_json::json;
use support::*;
use tiptop_engine::{message::*, *};
use tokio::net::TcpListener;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Scenario {
    /// Connects there. Without it this is the host.
    port: Option<u16>,
    secret: String,
    device_secret: String,
    /// Who this side already trusts.
    peers: Vec<Peer>,
    pin: Option<PinRecord>,
    /// The person dismisses the biometric prompt and types these.
    typed: Option<Vec<String>>,
    /// What the person says about the code, on either side.
    agrees: bool,
    pictures: Option<u32>,
}

struct Silent;

impl SessionEvents for Silent {
    fn clipboard(&self, _: String) -> Result<(), PlatformError> {
        Ok(())
    }
    fn round_trip(&self, _: f64) -> Result<(), PlatformError> {
        Ok(())
    }
    fn ended(&self) -> Result<(), PlatformError> {
        Ok(())
    }
}

#[tokio::main]
async fn main() {
    let mut line = String::new();
    std::io::stdin().read_line(&mut line).unwrap();
    let scenario: Scenario = serde_json::from_str(&line).unwrap();
    let key = SoftwareKey::from_secret(&STANDARD.decode(&scenario.secret).unwrap());
    let device_key = SoftwareKey::from_secret(&STANDARD.decode(&scenario.device_secret).unwrap());
    let peers = no_devices();
    for Peer {
        key,
        name,
        device_key,
        look,
        ..
    } in scenario.peers
    {
        peers.trust(&key, name, device_key, look).unwrap();
    }
    let pin = no_pin();
    pin.adopt(scenario.pin).unwrap();
    let person = Person::new(
        Some(scenario.agrees),
        scenario
            .typed
            .iter()
            .flatten()
            .map(|digits| PinAnswer::Pin {
                digits: digits.clone(),
            }),
    );
    let owner = Owner::new(
        if scenario.agrees {
            PairingAnswer::Allow
        } else {
            PairingAnswer::Closed
        },
        Duration::ZERO,
    );
    let timeout = Duration::from_secs(10);

    let result = if let Some(port) = scenario.port {
        let viewer = ViewerAuthenticator {
            key: if scenario.typed.is_some() {
                dismissed(&key)
            } else {
                key
            },
            device_key,
            name: "Rust".into(),
            hosts: peers.clone(),
            pin: pin.clone(),
            prompts: person.clone(),
            timeout,
        };
        viewer
            .authenticate(tcp::connect("127.0.0.1", port).await.unwrap(), None)
            .await
    } else {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        say(&json!({ "port": listener.local_addr().unwrap().port() }));
        let stream = listener.accept().await.unwrap().0;
        tcp::prepare(&stream).unwrap();
        let host = HostAuthenticator {
            key,
            name: "Rust".into(),
            look: Some("desktop".into()),
            devices: peers.clone(),
            pin: pin.clone(),
            prompts: owner.clone(),
            timeout,
        };
        host.authenticate(stream).await
    };

    let codes = [
        person.codes.lock().unwrap().clone(),
        owner.codes.lock().unwrap().clone(),
    ]
    .concat();
    let mut report = json!({ "code": codes.first(), "asked": person.questions().len(), "pin": pin.record(), "peers": peers.all() });
    match result {
        Err(error) => report["error"] = format!("{error:?}").into(),
        Ok(opened) => {
            report["opened"] = opened.peer.name.clone().into();
            match scenario.pictures {
                Some(count) => report["bytes"] = watch(opened, count).await.into(),
                None => say_back(opened.into_channel()).await,
            }
        }
    }
    say(&report);
    // Exiting now would take the last message with it. An app that keeps running doesn't have to think about this.
    tokio::time::sleep(Duration::from_secs(2)).await;
}

fn say(line: &impl Serialize) {
    println!("{}", serde_json::to_string(line).unwrap());
    std::io::stdout().flush().unwrap();
}

/// Takes pictures as a real app would.
async fn watch(opened: Opened, count: u32) -> usize {
    let session = ViewerSession::start(opened, Arc::new(Silent));
    let mut bytes = 0;
    for number in 0..count {
        let picture = session.next_picture().await.expect("the session ended");
        assert_eq!(picture.is_keyframe, number == 0);
        assert_eq!(picture.config.is_some(), number == 0);
        assert!(picture.data.starts_with(&[0, 0, 0, 1]));
        bytes += picture.data.len();
    }
    session.leave();
    bytes
}

async fn say_back(mut channel: Channel) {
    fn again<T: DeserializeOwned + Serialize>(payload: &[u8]) -> Vec<u8> {
        serde_json::to_vec(&serde_json::from_slice::<T>(payload).unwrap()).unwrap()
    }
    while let Ok((kind, payload)) = channel.receiver.receive().await {
        let answer = match kind {
            MessageType::VideoConfig => again::<VideoConfig>(&payload),
            MessageType::VideoAck => again::<VideoAck>(&payload),
            MessageType::Pointer => again::<Pointer>(&payload),
            MessageType::Button => again::<Button>(&payload),
            MessageType::Scroll => again::<Scroll>(&payload),
            MessageType::Key => again::<Key>(&payload),
            MessageType::Clipboard => again::<Clipboard>(&payload),
            _ => payload.to_vec(),
        };
        channel.sender.send(kind, &answer).unwrap();
        if kind == MessageType::ReleaseAll {
            return;
        }
    }
}
