//! One of the owner's devices, for `RustAccountTests` in RemoteKit: Swift and Rust on the same account.
//!
//! Its arguments are the server, the person, the device's name, and `computer` or `phone`. Every line it reads is something
//! to do. It writes a line of JSON whenever its state changes, and when an `open` worked or failed.

#[path = "../tests/support/mod.rs"]
mod support;

use std::{
    env::args,
    io::Write,
    sync::{Arc, OnceLock},
};

use serde_json::{Value, json};
use support::*;
use tiptop_engine::{bindings::Tiptop, *};
use tokio::{
    io::{AsyncBufReadExt, BufReader, stdin},
    sync::Notify,
};

struct Me(String);

#[async_trait::async_trait]
impl IdTokens for Me {
    async fn ask(&self, nonce: String) -> Result<String, PlatformError> {
        Ok(test_id_token(self.0.clone(), nonce))
    }
}

#[derive(Default)]
struct News(Notify);

impl AccountEvents for News {
    fn changed(&self) -> Result<(), PlatformError> {
        self.0.notify_one();
        Ok(())
    }
}

struct Screen;

#[async_trait::async_trait]
impl HostPlatform for Screen {
    fn changed(&self) {}
    fn listening(&self, _: Option<u16>) {}
    async fn show(&self, session: HostSession) {
        show_numbers(session).await;
    }
}

fn say(line: &Value) {
    println!("{line}");
    std::io::stdout().flush().unwrap();
}

fn describe(state: &AccountState, hosts: Vec<Peer>) -> Value {
    let (phase, code) = match &state.phase {
        AccountPhase::SignedOut => ("signedOut", None),
        AccountPhase::Working => ("working", None),
        AccountPhase::Waiting { code } => ("waiting", code.clone()),
        AccountPhase::Active => ("active", None),
    };
    let request = state.request.as_ref();
    let names = |on: bool| {
        let devices = state.devices.iter();
        devices
            .filter(|device| !on || device.is_hosting && device.is_online)
            .map(|device| device.name.clone())
            .collect::<Vec<_>>()
    };
    json!({
        "phase": phase, "code": code, "problem": state.problem.as_ref().map(ToString::to_string),
        "asks": request.is_some(), "name": request.and_then(|request| request.name.clone()),
        "requestCode": request.and_then(|request| request.code.clone()),
        "devices": names(false), "hosting": names(true),
        "hosts": hosts.into_iter().map(|host| host.name).collect::<Vec<_>>(),
    })
}

#[tokio::main]
async fn main() {
    let args: Vec<String> = args().skip(1).collect();
    let [server, person, name, kind] = &args[..] else {
        panic!("server, person, name, computer or phone")
    };
    let platform = match kind.as_str() {
        "computer" => DevicePlatform::Windows,
        _ => DevicePlatform::Android,
    };
    let (key, device_key, storage) = (SoftwareKey::new(), SoftwareKey::new(), Arc::default());
    let storage: Arc<Memory> = storage;
    let tiptop = Arc::new(Tiptop::new(name.clone(), key, device_key, storage).unwrap());
    let news = Arc::new(News::default());
    let account = tiptop
        .account(
            server.clone(),
            platform,
            None,
            "0.1".into(),
            0,
            news.clone(),
        )
        .unwrap();
    let hosting = tiptop.hosting(None, Arc::new(Screen)).unwrap();
    let watch = (tiptop.clone(), account.clone());
    tokio::spawn(async move {
        loop {
            news.0.notified().await;
            say(&describe(&watch.1.state(), watch.0.hosts()));
        }
    });

    let me = Arc::new(Me(person.clone()));
    let open: OnceLock<bindings::Session> = OnceLock::new();
    let mut lines = BufReader::new(stdin()).lines();
    while let Ok(Some(line)) = lines.next_line().await {
        match line.as_str() {
            "signIn" => account.sign_in("test".into(), me.clone()).await,
            "look" => {
                if let Some(request) = account.state().request {
                    account.look(request.id).await;
                }
            }
            "approve" => account.approve().await,
            "codesMatch" => {
                account.codes_match().await;
            }
            "turnOn" => hosting.start(0),
            "open" => {
                let host = tiptop.hosts().remove(0);
                let person = Person::typing(&[]);
                let result = tiptop.open_host(host.key, None, PORT, person, Arc::new(Quiet));
                match result.await {
                    Ok(session) => {
                        say(&json!({ "opened": session.host().name }));
                        let _ = open.set(session);
                    }
                    Err(error) => say(&json!({ "error": error.to_string() })),
                }
            }
            other => panic!("{other}?"),
        }
    }
}
