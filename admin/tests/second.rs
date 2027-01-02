mod common;
use common::{passkey::Key, *};
use serde_json::{Value, json};

const NO: u16 = 401;

/// An admin who isn't a super admin. Invitations come later, so the file is changed by hand.
async fn admin(site: &Site) -> Browser {
    let mut eve = site.browser();
    assert_eq!(eve.first_step("google", "2", SECOND).await, "/");
    site.sql(&format!(
        "UPDATE users SET role = 'admin' WHERE email = '{SECOND}'"
    ));
    eve
}

/// Sets up an authenticator while signing in. Gives back its secret and the recovery codes.
async fn with_code(eve: &mut Browser) -> (String, Vec<String>) {
    with_time_for_codes().await;
    let (status, new) = eve.post("/api/setup", json!({ "what": "addCode" })).await;
    assert_eq!(status, 200, "{new}");
    let secret = new["secret"].as_str().unwrap().to_owned();
    assert_eq!(
        eve.post("/api/code", json!({ "code": "12345" })).await.0,
        NO
    );
    let (status, answer) = eve
        .post("/api/code", json!({ "code": code(&secret, -1) }))
        .await;
    assert_eq!(status, 200, "{answer}");
    (
        secret,
        serde_json::from_value(answer["recovery"].clone()).unwrap(),
    )
}

async fn sign_in(browser: &mut Browser, key: &Key) -> u16 {
    let (_, question) = browser.post("/api/signin/ask", json!({})).await;
    browser.post("/api/signin", key.sign(&question)).await.0
}

#[tokio::test]
async fn a_passkey_signs_in_alone() {
    let site = Site::new().await;
    let mut sam = site.browser();
    let (key, codes) = sam.join("1", FIRST).await;
    assert_eq!(codes.len(), 10);
    let session = sam.lines.clone();
    assert!(session.is_empty(), "asking who I am sets no cookie");

    let mut later = site.browser();
    assert_eq!(sign_in(&mut later, &key).await, 200);
    let line = later
        .lines
        .iter()
        .find(|line| line.starts_with("__Host-session="))
        .unwrap();
    assert!(line.contains("; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=28800"));
    let me = later.me().await;
    assert_eq!(
        (&me["state"], me["sessions"].as_array().unwrap().len()),
        (&json!("in"), 2)
    );
    // A new cookie each time, and the one before ends.
    let before = later.clone();
    assert_eq!(sign_in(&mut later, &key).await, 200);
    assert_ne!(
        before.cookies["__Host-session"],
        later.cookies["__Host-session"]
    );
    assert_eq!(before.clone().me().await["state"], "out");
}

#[tokio::test]
async fn a_wrong_passkey_opens_nothing() {
    let site = Site::new().await;
    let (key, _) = site.browser().join("1", FIRST).await;
    let (other, _) = site.browser().join("2", SECOND).await;
    let eve: Vec<u8> = site.ask("SELECT id FROM users WHERE email = 'eve@gmail.com'");
    let mut thief = site.browser();
    let change = |change: &dyn Fn(&mut Key)| {
        let mut key = key.clone();
        change(&mut key);
        key
    };
    for (why, key) in [
        (
            "another page",
            change(&|key| key.origin = "https://admin.example.org".into()),
        ),
        (
            "a page below ours",
            change(&|key| key.origin = "https://x.admin.example.com".into()),
        ),
        (
            "another port",
            change(&|key| key.origin = format!("{ORIGIN}:8443")),
        ),
        (
            "for another name",
            change(&|key| key.name = "example.com".into()),
        ),
        ("nobody showed who they are", change(&|key| key.flags = 1)),
        ("nobody was there", change(&|key| key.flags = 4)),
        ("says it is somebody else", key.clone().of(&eve)),
        ("unknown", change(&|key| key.id[0] ^= 1)),
        (
            "somebody else's id",
            change(&|key| key.id = other.id.clone()),
        ),
    ] {
        assert_eq!(sign_in(&mut thief, &key).await, NO, "{why}");
    }
    // Each question counts once, and in its own browser.
    let (_, question) = thief.post("/api/signin/ask", json!({})).await;
    let answer = key.sign(&question);
    assert_eq!(
        site.browser().post("/api/signin", answer.clone()).await.0,
        NO
    );
    let before = thief.clone();
    assert_eq!(thief.post("/api/signin", answer.clone()).await.0, 200);
    assert_eq!(before.clone().post("/api/signin", answer).await.0, NO);
}

#[tokio::test]
async fn google_alone_opens_nothing() {
    let site = Site::new().await;
    let (key, _) = site.browser().join("1", FIRST).await;
    let mut thief = site.browser();
    assert_eq!(thief.first_step("google", "1", FIRST).await, "/");
    let me = thief.me().await;
    assert_eq!(
        (&me["state"], &me["passkey"], &me["mustSetUp"]),
        (&json!("half"), &json!(true), &json!(false))
    );
    for (path, body) in [
        ("/api/setup", json!({ "what": "addPasskey" })),
        ("/api/setup", json!({ "what": "addCode" })),
        ("/api/ask", json!({ "what": "addPasskey" })),
        (
            "/api/do",
            json!({ "do": { "what": "addPasskey" }, "proof": { "code": "123456" } }),
        ),
        ("/api/code", json!({ "code": "123456" })),
        ("/api/second", json!({ "code": "123456" })),
        ("/api/second", json!({ "recovery": "AAAA-AAAA-AAAA-AAAA" })),
        ("/api/out/everywhere", json!({})),
    ] {
        assert_eq!(thief.post(path, body).await.0, NO, "{path}");
    }
    let (_, question) = thief.post("/api/second/ask", json!({})).await;
    assert_eq!(
        thief
            .post("/api/second", json!({ "passkey": key.sign(&question) }))
            .await
            .0,
        200
    );
    assert_eq!(
        thief.me().await["state"],
        "in",
        "or the refusals prove nothing"
    );
}

#[tokio::test]
async fn a_super_admin_needs_a_passkey() {
    let site = Site::new().await;
    let mut sam = site.browser();
    sam.first_step("google", "1", FIRST).await;
    let (status, why) = sam.post("/api/setup", json!({ "what": "addCode" })).await;
    assert_eq!((status, &why["error"]), (409, &json!("passkeyFirst")));
    let (key, _) = sam.join("1", FIRST).await;
    let id = sam.me().await["passkeys"][0]["id"].clone();
    // An authenticator besides is fine, but it doesn't sign in, and the last passkey stays.
    let (_, new) = sam.act(&key, json!({ "what": "addCode" })).await;
    assert_eq!(
        sam.post(
            "/api/code",
            json!({ "code": code(new["secret"].as_str().unwrap(), 0) })
        )
        .await
        .0,
        200
    );
    let mut thief = site.browser();
    thief.first_step("google", "1", FIRST).await;
    assert_eq!(thief.me().await["code"], false);
    let next = json!({ "code": code(new["secret"].as_str().unwrap(), 1) });
    assert_eq!(thief.post("/api/second", next.clone()).await.0, NO);
    // The same code is right for somebody who isn't a super admin.
    site.sql("UPDATE users SET role = 'admin'");
    assert_eq!(thief.post("/api/second", next).await.0, 200);
    site.sql("UPDATE users SET role = 'super'");
    let (status, why) = sam
        .act(&key, json!({ "what": "removePasskey", "id": id }))
        .await;
    assert_eq!((status, &why["error"]), (409, &json!("last")));
}

#[tokio::test]
async fn a_code_counts_once() {
    let site = Site::new().await;
    let mut eve = admin(&site).await;
    let (secret, _) = with_code(&mut eve).await;
    let mut later = site.browser();
    later.first_step("google", "2", SECOND).await;
    assert_eq!(
        later
            .post("/api/second", json!({ "code": code(&secret, -1) }))
            .await
            .0,
        NO,
        "used at the setup"
    );
    assert_eq!(
        later
            .post("/api/second", json!({ "code": code(&secret, 5) }))
            .await
            .0,
        NO
    );
    let now = code(&secret, 0);
    assert_eq!(
        later
            .post(
                "/api/second",
                json!({ "code": format!("{} {}", &now[..3], &now[3..]) })
            )
            .await
            .0,
        200
    );
    let mut again = site.browser();
    again.first_step("google", "2", SECOND).await;
    assert_eq!(
        again.post("/api/second", json!({ "code": now })).await.0,
        NO
    );
}

#[tokio::test]
async fn codes_cant_be_guessed() {
    let site = Site::new().await;
    let mut eve = admin(&site).await;
    let (secret, codes) = with_code(&mut eve).await;
    let mut thief = site.browser();
    thief.first_step("google", "2", SECOND).await;
    let tries = [
        json!({ "code": "000000" }),
        json!({ "recovery": "AAAA" }),
        json!({ "code": "x" }),
        json!({ "code": "" }),
    ];
    // One wrong one was at the setup already.
    for (wrong, status) in tries
        .into_iter()
        .chain([
            json!({ "code": code(&secret, 0) }),
            json!({ "recovery": codes[0] }),
        ])
        .zip([NO, NO, NO, NO, 429, 429])
    {
        assert_eq!(thief.post("/api/second", wrong).await.0, status);
    }
    assert_eq!(eve.me().await["state"], "in");
}

#[tokio::test]
async fn a_recovery_code_leads_only_to_a_new_second_step() {
    let site = Site::new().await;
    let mut sam = site.browser();
    let (lost, codes) = sam.join("1", FIRST).await;
    let mut anew = site.browser();
    anew.first_step("google", "1", FIRST).await;
    assert_eq!(
        anew.post(
            "/api/second",
            json!({ "recovery": codes[3].to_lowercase() })
        )
        .await
        .0,
        200
    );
    let me = anew.me().await;
    assert_eq!(
        (&me["state"], &me["mustSetUp"]),
        (&json!("half"), &json!(true))
    );
    assert_eq!(
        anew.post("/api/setup", json!({ "what": "addCode" }))
            .await
            .0,
        409
    );
    let (_, question) = anew
        .post("/api/setup", json!({ "what": "addPasskey" }))
        .await;
    let (key, new) = Key::make(&question);
    let (_, answer) = anew
        .post("/api/passkey", json!({ "name": "New", "passkey": new }))
        .await;
    assert_eq!(answer["recovery"].as_array().unwrap().len(), 10);
    // Whoever has the lost device is out at once.
    assert_eq!(sam.me().await["state"], "out");
    // The lost one can be taken away now, and doesn't sign in any more.
    let passkeys = anew.me().await["passkeys"].clone();
    let id = passkeys
        .as_array()
        .unwrap()
        .iter()
        .find(|one| one["name"] == "Mac")
        .unwrap()["id"]
        .clone();
    assert_eq!(
        anew.act(&key, json!({ "what": "removePasskey", "id": id }))
            .await
            .0,
        200
    );
    assert_eq!(sign_in(&mut sam, &lost).await, NO);
    // Neither the used code nor the ones before.
    for code in [&codes[3], &codes[4]] {
        let mut later = site.browser();
        later.first_step("google", "1", FIRST).await;
        assert_eq!(
            later
                .post("/api/second", json!({ "recovery": code }))
                .await
                .0,
            NO
        );
    }
}

#[tokio::test]
async fn whoever_lost_a_passkey_makes_a_new_one() {
    let site = Site::new().await;
    let mut eve = site.browser();
    let (_, codes) = eve.join("2", SECOND).await;
    let mut anew = admin(&site).await;
    let recovery = json!({ "recovery": codes[0] });
    assert_eq!(anew.post("/api/second", recovery).await.0, 200);
    let set_up = async |anew: &mut Browser, what: &str| {
        anew.post("/api/setup", json!({ "what": what })).await
    };
    let (status, why) = set_up(&mut anew, "addCode").await;
    assert_eq!((status, &why["error"]), (409, &json!("passkeyFirst")));
    assert_eq!(set_up(&mut anew, "addPasskey").await.0, 200);
}

#[tokio::test]
async fn a_proof_is_good_for_one_thing_once() {
    let site = Site::new().await;
    let mut sam = site.browser();
    let (key, codes) = sam.join("1", FIRST).await;
    let (_, question) = sam.post("/api/ask", json!({ "what": "newRecovery" })).await;
    let proof = json!({ "passkey": key.sign(&question) });
    let ask = |what: Value, proof: &Value| json!({ "do": what, "proof": proof });
    assert_eq!(
        sam.post("/api/do", ask(json!({ "what": "addPasskey" }), &proof))
            .await
            .0,
        NO
    );
    assert_eq!(
        sam.post("/api/do", ask(json!({ "what": "newRecovery" }), &proof))
            .await
            .0,
        NO,
        "spent by the wrong one"
    );

    // The same thing, but about another one.
    let (_, question) = sam
        .post(
            "/api/ask",
            json!({ "what": "removeWay", "provider": "apple" }),
        )
        .await;
    let proof = json!({ "passkey": key.sign(&question) });
    assert_eq!(
        sam.post(
            "/api/do",
            ask(json!({ "what": "removeWay", "provider": "google" }), &proof)
        )
        .await
        .0,
        NO
    );

    // A question for signing in isn't one for this, and another session's isn't either.
    let (_, question) = sam.post("/api/signin/ask", json!({})).await;
    let proof = json!({ "passkey": key.sign(&question) });
    assert_eq!(
        sam.post("/api/do", ask(json!({ "what": "newRecovery" }), &proof))
            .await
            .0,
        NO
    );
    let mut other = site.browser();
    sign_in(&mut other, &key).await;
    let (_, question) = other
        .post("/api/ask", json!({ "what": "newRecovery" }))
        .await;
    let proof = json!({ "passkey": key.sign(&question) });
    assert_eq!(
        sam.post("/api/do", ask(json!({ "what": "newRecovery" }), &proof))
            .await
            .0,
        NO
    );

    // Whoever has a passkey can't use a weaker way, but for another passkey a recovery code.
    assert_eq!(
        sam.post(
            "/api/do",
            ask(
                json!({ "what": "newRecovery" }),
                &json!({ "recovery": codes[0] })
            )
        )
        .await
        .0,
        NO
    );
    assert_eq!(
        sam.post(
            "/api/do",
            ask(
                json!({ "what": "addPasskey" }),
                &json!({ "recovery": codes[0] })
            )
        )
        .await
        .0,
        200
    );
    let (status, new) = sam.act(&key, json!({ "what": "newRecovery" })).await;
    assert_eq!(
        (status, new["recovery"].as_array().unwrap().len()),
        (200, 10)
    );
}

#[tokio::test]
async fn an_authenticator_alone_cant_go_past_a_passkey() {
    let site = Site::new().await;
    let mut eve = admin(&site).await;
    let (secret, _) = with_code(&mut eve).await;
    assert_eq!(
        eve.post("/api/ask", json!({ "what": "addPasskey" }))
            .await
            .1,
        json!({ "code": true })
    );
    let with = |steps| json!({ "do": { "what": "addPasskey" }, "proof": { "code": code(&secret, steps) } });
    let (status, question) = eve.post("/api/do", with(0)).await;
    assert_eq!(status, 200);
    let (key, new) = Key::make(&question);
    assert_eq!(
        eve.post("/api/passkey", json!({ "name": "", "passkey": new }))
            .await
            .0,
        200
    );
    // From now on the code is too little.
    assert_eq!(eve.post("/api/do", with(1)).await.0, NO);
    assert_eq!(eve.act(&key, json!({ "what": "removeCode" })).await.0, 200);
    assert_eq!(eve.me().await["code"], false);
}

#[tokio::test]
async fn a_new_passkey_needs_its_own_proof() {
    let site = Site::new().await;
    let mut sam = site.browser();
    let (key, _) = sam.join("1", FIRST).await;
    let (_, question) = sam.act(&key, json!({ "what": "addPasskey" })).await;
    let (_, new) = Key::make(&question);
    let body = json!({ "name": "\u{7}iPhone", "passkey": new });
    assert_eq!(
        site.browser().post("/api/passkey", body.clone()).await.0,
        NO
    );
    assert_eq!(sam.post("/api/passkey", body.clone()).await.0, 200);
    assert_eq!(sam.post("/api/passkey", body).await.0, NO);
    assert_eq!(sam.me().await["passkeys"][1]["name"], "iPhone");
}

#[tokio::test]
async fn apple_is_added_from_inside() {
    let site = Site::new().await;
    let mut sam = site.browser();
    let (key, _) = sam.join("1", FIRST).await;
    let (_, to) = sam
        .act(&key, json!({ "what": "addWay", "provider": "apple" }))
        .await;
    let claims = claims(
        "our-apple",
        "a-1",
        "hidden@privaterelay.example.com",
        &nonce(&to),
    );
    assert_eq!(
        sam.arrive(
            "apple",
            &signed(&claims, &KEY, jsonwebtoken::Algorithm::RS256)
        )
        .await,
        "/"
    );
    assert_eq!(sam.me().await["ways"], json!(["apple", "google"]));
    let mut later = site.browser();
    assert_eq!(later.first_step("apple", "a-1", "").await, "/");
    assert_eq!(later.me().await["email"], FIRST);
    // It is somebody's now.
    let mut eve = site.browser();
    let (other, _) = eve.join("2", SECOND).await;
    let (_, to) = eve
        .act(&other, json!({ "what": "addWay", "provider": "apple" }))
        .await;
    let claims = common::claims("our-apple", "a-1", "", &nonce(&to));
    assert_eq!(
        eve.arrive(
            "apple",
            &signed(&claims, &KEY, jsonwebtoken::Algorithm::RS256)
        )
        .await,
        "/?no"
    );
    // One can go, the last one stays.
    assert_eq!(
        sam.act(&key, json!({ "what": "removeWay", "provider": "google" }))
            .await
            .0,
        200
    );
    assert_eq!(
        sam.act(&key, json!({ "what": "removeWay", "provider": "apple" }))
            .await
            .0,
        409
    );
    assert_eq!(
        site.browser().first_step("google", "1", FIRST).await,
        "/?no"
    );
}

#[tokio::test]
async fn signing_out_everywhere_ends_all_of_mine() {
    let site = Site::new().await;
    let (mut sam, mut phone, mut eve) = (site.browser(), site.browser(), site.browser());
    let (key, _) = sam.join("1", FIRST).await;
    sign_in(&mut phone, &key).await;
    eve.join("2", SECOND).await;
    assert_eq!(phone.post("/api/out/everywhere", json!({})).await.0, 200);
    assert_eq!(
        (
            sam.me().await["state"].clone(),
            eve.me().await["state"].clone()
        ),
        (json!("out"), json!("in"))
    );
}

#[tokio::test]
async fn whoever_lost_everything_starts_the_second_step_anew() {
    let site = Site::new().await;
    let mut sam = site.browser();
    let (key, _) = sam.join("1", FIRST).await;
    site.browser().join("2", SECOND).await;
    assert!(tiptop_admin::forget_second_step(&site.file, "nobody@gmail.com").is_err());
    tiptop_admin::forget_second_step(&site.file, FIRST).unwrap();
    assert_eq!(sam.me().await["state"], "out");
    assert_eq!(sign_in(&mut sam, &key).await, NO);
    sam.join("1", FIRST).await;
    assert_eq!(site.ask::<i64>("SELECT count(*) FROM passkeys"), 2);
}

#[tokio::test]
async fn nothing_that_opens_the_page_is_in_the_file() {
    let site = Site::new().await;
    let mut sam = site.browser();
    let (_, codes) = sam.join("1", FIRST).await;
    site.sql("PRAGMA wal_checkpoint(TRUNCATE)");
    let file = std::fs::read(&site.file).unwrap();
    for secret in [
        &sam.cookies["__Host-session"],
        &codes[0],
        &codes[0].replace('-', ""),
    ] {
        assert!(
            !file
                .windows(secret.len())
                .any(|part| part == secret.as_bytes())
        );
    }
}

#[tokio::test]
async fn a_passkey_has_the_name_that_its_person_gives_it() {
    let site = Site::new().await;
    let mut sam = site.browser();
    let (key, codes) = sam.join("1", FIRST).await;
    let me = sam.me().await;
    assert_eq!(me["sessions"][0]["passkey"], "Mac");
    let id = me["passkeys"][0]["id"].clone();
    let body: String = site.ask("SELECT body FROM passkeys");

    let name = async |browser: &mut Browser, id: &Value, name: &str| {
        let new = json!({ "id": id, "name": name });
        browser.post("/api/passkey/name", new).await
    };
    let (status, answer) = name(&mut sam, &id, "  Work\u{202e}\n MacBook ").await;
    assert_eq!((status, &answer["name"]), (200, &json!("Work MacBook")));
    // The same again is no change, and nothing at all is no name.
    assert_eq!(name(&mut sam, &id, "Work MacBook").await.0, 200);
    for nothing in ["", "  ", "\u{200b}\t"] {
        assert_eq!(name(&mut sam, &id, nothing).await.1["error"], "noName");
    }
    let (_, long) = name(&mut sam, &id, &"ä".repeat(99)).await;
    assert_eq!(long["name"], "ä".repeat(40));
    assert_eq!(name(&mut sam, &id, "Work MacBook").await.0, 200);

    let me = sam.me().await;
    assert_eq!(me["passkeys"][0]["name"], "Work MacBook");
    assert_eq!(me["sessions"][0]["passkey"], "Work MacBook");
    assert_eq!(me["log"][2]["what"], "passkeyRenamed");
    assert_eq!(me["log"][2]["about"], "“Mac” is now “Work MacBook”");
    let count = "SELECT count(*) FROM log WHERE what = 'passkeyRenamed'";
    assert_eq!(site.ask::<i64>(count), 3);

    // Only the label changed: it opens the same as before, and the log says with which one.
    assert_eq!(site.ask::<String>("SELECT body FROM passkeys"), body);
    let mut later = site.browser();
    assert_eq!(sign_in(&mut later, &key).await, 200);
    let about = later.me().await["log"][0]["about"].clone();
    assert!(about.as_str().unwrap().starts_with("“Work MacBook”, "));

    // Nobody else's, no unknown one, and nobody who isn't in.
    let mut eve = site.browser();
    eve.join("2", SECOND).await;
    assert_eq!(name(&mut eve, &id, "Mine").await.0, 404);
    assert_eq!(name(&mut sam, &json!("AAAA"), "Mine").await.0, 404);
    assert_eq!(name(&mut sam, &json!("?"), "Mine").await.0, 404);
    // Each has one, also the ones for releasing.
    assert_eq!(name(&mut sam, &Value::Null, "Mine").await.0, 422);
    let mut out = site.browser();
    assert_eq!(name(&mut out, &id, "Mine").await.0, NO);
    out.first_step("google", "1", FIRST).await;
    assert_eq!(name(&mut out, &id, "Mine").await.0, NO);

    // The names of what may be lost show only after a recovery code.
    assert_eq!(out.me().await["passkeys"], json!([]));
    let recovery = json!({ "recovery": codes[0] });
    assert_eq!(out.post("/api/second", recovery).await.0, 200);
    assert_eq!(out.me().await["passkeys"], json!(["Work MacBook"]));
}

#[tokio::test]
async fn a_file_from_before_opens_with_all_that_is_in_it() {
    let site = Site::new().await;
    let mut sam = site.browser();
    let (key, _) = sam.join("1", FIRST).await;
    assert_eq!(sam.me().await["sessions"][0]["passkey"], "Mac");
    // As the program from before left it.
    site.sql("DROP TABLE session_passkeys");
    let again = Site::with(|config| config.database = site.file.clone()).await;
    let mut still = again.browser();
    still.cookies = sam.cookies.clone();
    let me = still.me().await;
    assert_eq!(
        (&me["state"], &me["sessions"][0]["passkey"]),
        (&json!("in"), &Value::Null)
    );
    assert_eq!(me["passkeys"].as_array().unwrap().len(), 1);
    let mut later = again.browser();
    assert_eq!(sign_in(&mut later, &key).await, 200);
    assert_eq!(later.me().await["sessions"][0]["passkey"], "Mac");
    // And back: the program from before knows nothing of the new table, and still opens the file and ends sessions.
    assert_eq!(site.ask::<i64>("PRAGMA user_version"), 1);
    site.sql("PRAGMA foreign_keys = ON; DELETE FROM sessions; DELETE FROM passkeys");
    assert_eq!(site.ask::<i64>("SELECT count(*) FROM session_passkeys"), 0);
}
