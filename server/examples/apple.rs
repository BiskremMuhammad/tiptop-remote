//! The account server with a key of our own in place of Apple's, for the apps' tests. Nobody can use it for anything else:
//! it listens on this computer only, starts empty, and ends with whoever started it.
//!
//! `cargo run -p tiptop-server --example apple -- <database> [off]` prints two addresses: the server's and that of "Apple's page".
//! The page takes what an app wrote into Apple's address, and answers with the form that Apple would make the browser send.
//! With `off` the server doesn't know Apple in a browser.
#[allow(dead_code)]
#[path = "../tests/common/keys.rs"]
mod keys;

use axum::{Router, extract::Query, http::StatusCode, routing::get};
use jsonwebtoken::{Algorithm, encode, get_current_timestamp};
use serde_json::json;
use std::{collections::BTreeMap, env, io::Read, sync::Arc};
use tiptop_server::{Config, ProviderConfig, serve};
use tokio::net::TcpListener;

const SERVICES_ID: &str = "com.biskremer.tiptop.web";

#[tokio::main]
async fn main() {
    let arguments: Vec<String> = env::args().skip(1).collect();
    let key = Arc::new(keys::rsa_key());
    let (_, keys_url) = keys::Keys::serve(&[keys::public(&key, Algorithm::RS256, "a")]).await;
    let apple = |id: &str| ProviderConfig {
        keys_url: keys_url.clone(),
        ..ProviderConfig::apple(vec![id.into()])
    };
    let mut config = Config::new(vec!["127.0.0.1".into()], arguments[0].clone().into());
    config.providers = vec![apple("com.biskremer.tiptop")];
    config.loose_limits = true;
    if arguments.get(1).is_none_or(|word| word != "off") {
        config.apple_web = Some(apple(SERVICES_ID));
    }
    let server = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let page = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = format!("http://{}", server.local_addr().unwrap());
    let back = format!("{address}/v1/apple/return");
    println!("{address} http://{}/", page.local_addr().unwrap());

    // As strict as Apple's, so that a wrong address fails here and not first with a real person.
    let answer = async move |Query(asked): Query<BTreeMap<String, String>>| {
        let of = |name: &str| asked.get(name).cloned().unwrap_or_default();
        let is_right = of("client_id") == SERVICES_ID
            && of("redirect_uri") == back
            && of("response_type") == "code id_token"
            && of("response_mode") == "form_post"
            && of("scope") == "name"
            && asked.len() == 7;
        if !is_right {
            return Err((StatusCode::BAD_REQUEST, format!("{asked:?}")));
        }
        let claims = json!({
            "iss": "https://appleid.apple.com",
            "aud": SERVICES_ID,
            "sub": "001234.abcdef",
            "exp": get_current_timestamp() + 3600,
            "nonce": of("nonce"),
        });
        let token = encode(&keys::header(Algorithm::RS256, "a"), &claims, &key).unwrap();
        // {"name":{"firstName":"Sam","lastName":"Doe"}}
        let user =
            "%7B%22name%22%3A%7B%22firstName%22%3A%22Sam%22%2C%22lastName%22%3A%22Doe%22%7D%7D";
        Ok(format!(
            "state={}&code=c&id_token={token}&user={user}",
            of("state")
        ))
    };
    let page = axum::serve(page, Router::new().route("/", get(answer)));
    tokio::spawn(async { page.await });
    let ended = tokio::task::spawn_blocking(|| std::io::stdin().read_to_end(&mut vec![]));
    let stop = async {
        let _ = ended.await;
    };
    serve(server, config, stop).await.unwrap();
}
