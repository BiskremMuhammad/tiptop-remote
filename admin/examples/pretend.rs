//! The admin page with a pretend Google that says you are whoever you want, to see it in a real browser. Only on this computer.
//! A passkey needs HTTPS, so put a proxy with a certificate of your own in front, and let a test browser find admin.example.com there.
use aws_lc_rs::{
    encoding::AsDer,
    rsa::{KeyPair, KeySize},
};
use axum::{Router, extract::Query, response::Html, routing::get};
use jsonwebtoken::{
    Algorithm, EncodingKey, Header, encode, get_current_timestamp,
    jwk::{Jwk, JwkSet},
};
use serde_json::json;
use std::collections::HashMap;
use tiptop_admin::{Config, Provider, router};
use tokio::net::TcpListener;

#[tokio::main]
async fn main() {
    let key = KeyPair::generate(KeySize::Rsa2048)
        .unwrap()
        .as_der()
        .unwrap();
    let key = EncodingKey::from_rsa_der(&key.as_ref()[26..]);
    let mut jwk = Jwk::from_encoding_key(&key, Algorithm::RS256).unwrap();
    jwk.common.key_id = Some("k".into());
    let keys = serde_json::to_string(&JwkSet { keys: vec![jwk] }).unwrap();
    let google = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let there = format!("http://{}", google.local_addr().unwrap());
    let ask = async move |Query(asked): Query<HashMap<String, String>>| {
        let header = Header {
            kid: Some("k".into()),
            ..Header::new(Algorithm::RS256)
        };
        let now = get_current_timestamp();
        let form = |name: &str| {
            let who = name.to_lowercase();
            let claims = json!({ "iss": "https://accounts.google.com", "aud": "pretend", "sub": who, "email": format!("{who}@gmail.com"), "email_verified": true,
            "nonce": asked["nonce"], "iat": now, "exp": now + 600 });
            let token = encode(&header, &claims, &key).unwrap();
            format!(
                r#"<form method="post" action="{}"><input type="hidden" name="id_token" value="{token}"><button>I am {name}</button></form>"#,
                asked["redirect_uri"]
            )
        };
        // Sam is the first super admin. Ann is nobody until somebody invites ann@gmail.com.
        Html(["Sam", "Ann"].map(form).concat())
    };
    let folder = std::env::temp_dir().join(format!("tiptop-admin-pretend-{}", std::process::id()));
    std::fs::create_dir(&folder).unwrap();
    // Our website's list of testers. Put what /testers.json says into this file, as the owner's Mac would.
    let list = folder.join("testers.json");
    let app = Router::new()
        .route(
            "/list",
            get(async move || std::fs::read_to_string(&list).unwrap_or_default()),
        )
        .route("/keys", get(async move || keys))
        .route("/", get(ask));
    tokio::spawn(async { axum::serve(google, app).await });

    let mut config = Config::new("admin.example.com".into(), folder.join("admin.db"));
    config.providers = vec![Provider {
        keys_url: format!("{there}/keys"),
        page: format!("{there}/"),
        ..Provider::google("pretend".into())
    }];
    config.places.list = format!("{there}/list");
    // A pretend GitHub with its two keys, if whoever starts this has one.
    if let Ok(github) = std::env::var("PRETEND_GITHUB") {
        let part = |name: &str| std::env::var(name).unwrap_or_default();
        let release = tiptop_admin::Release::read("1", &part("PRETEND_KEY"), &part("PRETEND_LOCK"));
        config.places.everybody = format!("{github}/mac.xml");
        config.places.windows = Some(format!("{github}/windows.txt"));
        config.release = release
            .ok()
            .map(|one| tiptop_admin::Release { github, ..one });
    }
    config.list_lives = std::time::Duration::ZERO;
    // Only to be seen: its button leads to the real Apple, which doesn't know us.
    config.providers.push(Provider::apple("pretend".into()));
    config.first = vec!["sam@gmail.com".into()];
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    println!("http://{}", listener.local_addr().unwrap());
    axum::serve(listener, router(config).unwrap())
        .await
        .unwrap();
}
