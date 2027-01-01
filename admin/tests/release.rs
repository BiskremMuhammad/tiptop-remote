mod common;
use base64::{Engine, prelude::BASE64_STANDARD};
use common::{passkey::Key, *};
use p256::{
    ecdsa::{Signature, VerifyingKey, signature::Verifier},
    pkcs8::DecodePublicKey,
};
use serde_json::{Value, json};

async fn add(browser: &mut Browser, key: &Key) -> (u16, Value, Option<Key>) {
    let (status, question) = browser.act(key, json!({ "what": "addReleaseKey" })).await;
    if status != 200 {
        return (status, question, None);
    }
    let (new, made) = Key::make(&question);
    let (status, answer) = browser
        .post("/api/releasekey", json!({ "name": "", "passkey": made }))
        .await;
    (status, answer, Some(new))
}

#[tokio::test]
async fn the_release_passkey_is_apart_from_the_one_for_signing_in() {
    let site = Site::new().await;
    let mut sam = site.browser();
    let (key, _) = sam.join("1", FIRST).await;
    assert_eq!(sam.me().await["releaseKey"], Value::Null);
    let (status, _, release) = add(&mut sam, &key).await;
    let release = release.unwrap();
    assert_eq!(status, 200);
    let me = sam.me().await;
    assert_eq!(me["passkeys"].as_array().unwrap().len(), 1);

    // What the page shows is the public half, as others read it.
    let der = BASE64_STANDARD
        .decode(me["releaseKey"]["key"].as_str().unwrap())
        .unwrap();
    let public = VerifyingKey::from_public_key_der(&der).unwrap();
    let signature: Signature = release.sign_bytes(b"x");
    public.verify(b"x", &signature).unwrap();

    // It is for somebody else than the one for signing in: else Apple would replace that one.
    assert_ne!(release.user(), key.user());
    // It signs nobody in, whatever name it says, and proves nothing.
    let id = site.ask::<Vec<u8>>("SELECT id FROM users");
    for one in [release.clone(), release.clone().of(&id)] {
        let mut other = site.browser();
        let (_, question) = other.post("/api/signin/ask", json!({})).await;
        assert_eq!(other.post("/api/signin", one.sign(&question)).await.0, 401);
    }
    assert_eq!(
        sam.act(&release, json!({ "what": "newRecovery" })).await.0,
        401
    );
    assert_eq!(
        sam.act(&release, json!({ "what": "removeReleaseKey" }))
            .await
            .0,
        401
    );

    // One at a time, and a new one only after the old one is gone.
    assert_eq!(add(&mut sam, &key).await.1["error"], "full");
    assert_eq!(
        sam.act(&key, json!({ "what": "removeReleaseKey" })).await.0,
        200
    );
    assert_eq!(
        sam.act(&key, json!({ "what": "removeReleaseKey" })).await.0,
        404
    );
    assert_eq!(add(&mut sam, &key).await.0, 200);
}

#[tokio::test]
async fn only_a_super_admin_gets_one_and_only_with_a_fresh_passkey() {
    let site = Site::new().await;
    let (mut sam, mut eve) = (site.browser(), site.browser());
    let (key, _) = sam.join("1", FIRST).await;
    let (theirs, _) = eve.join("2", SECOND).await;
    for role in ["admin", "support", "viewer"] {
        site.sql(&format!(
            "UPDATE users SET role = '{role}' WHERE email = '{SECOND}'"
        ));
        for what in ["addReleaseKey", "removeReleaseKey"] {
            assert_eq!(eve.post("/api/ask", json!({ "what": what })).await.0, 403);
        }
    }
    // Asked while still a super admin, and answered afterwards.
    site.sql("UPDATE users SET role = 'super'");
    let (_, question) = eve.act(&theirs, json!({ "what": "addReleaseKey" })).await;
    let made = json!({ "name": "", "passkey": Key::make(&question).1 });
    site.sql(&format!(
        "UPDATE users SET role = 'viewer' WHERE email = '{SECOND}'"
    ));
    assert_eq!(eve.post("/api/releasekey", made).await.0, 403);

    // Without the question before, or with the answer to another one.
    let (_, question) = sam.act(&key, json!({ "what": "addPasskey" })).await;
    let made = json!({ "name": "", "passkey": Key::make(&question).1 });
    assert_eq!(sam.post("/api/releasekey", made.clone()).await.0, 401);
    assert_eq!(sam.post("/api/releasekey", made).await.0, 401);
    let (_, question) = sam.act(&key, json!({ "what": "addReleaseKey" })).await;
    let made = json!({ "name": "", "passkey": Key::make(&question).1 });
    assert_eq!(
        sam.post("/api/passkey", made).await.0,
        401,
        "it doesn't become one for signing in"
    );
    assert_eq!(
        site.browser().post("/api/releasekey", json!({})).await.0,
        422
    );
    assert_eq!(site.ask::<i64>("SELECT count(*) FROM release_keys"), 0);
}
