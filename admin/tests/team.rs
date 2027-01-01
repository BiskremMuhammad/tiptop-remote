mod common;
use common::{passkey::Key, *};
use serde_json::{Value, json};

const NEW: &str = "ann@gmail.com";
const DAY: i64 = 24 * 60 * 60 * 1000;

async fn sam(site: &Site) -> (Browser, Key) {
    let mut sam = site.browser();
    let (key, _) = sam.join("1", FIRST).await;
    (sam, key)
}
async fn eve(site: &Site) -> (Browser, Key) {
    let mut eve = site.browser();
    let (key, _) = eve.join("2", SECOND).await;
    (eve, key)
}

fn invite(email: &str, role: &str) -> Value {
    json!({ "what": "invite", "email": email, "role": role })
}
async fn link(sam: &mut Browser, key: &Key, email: &str, role: &str) -> String {
    let (status, answer) = sam.act(key, invite(email, role)).await;
    assert_eq!(status, 200, "{answer}");
    answer["invitation"].as_str().unwrap().into()
}
/// Somebody who was invited, came and made a passkey.
async fn ann(site: &Site, sam: &mut Browser, key: &Key, role: &str) -> (Browser, Key) {
    let link = link(sam, key, NEW, role).await;
    let mut ann = site.browser();
    assert_eq!(
        ann.come_with(&link, "google", "3", NEW, Value::Null).await,
        "/"
    );
    let key = ann.make_passkey().await;
    (ann, key)
}
async fn team(browser: &mut Browser) -> Value {
    let (status, team) = browser.get("/api/team").await;
    assert_eq!(status, 200, "{team}");
    team
}
async fn person(browser: &mut Browser, email: &str) -> Value {
    let team = team(browser).await;
    let mut people = team["people"].as_array().unwrap().iter();
    people
        .find(|one| one["email"] == email)
        .cloned()
        .unwrap_or_default()
}
async fn fails(browser: &mut Browser, key: &Key, what: Value) -> (u16, String) {
    let (status, why) = browser.act(key, what).await;
    (
        status,
        why["error"].as_str().unwrap_or("nothing wrong").into(),
    )
}
fn no(status: u16, why: &str) -> (u16, String) {
    (status, why.into())
}

#[tokio::test]
async fn whoever_is_invited_joins_with_a_second_step() {
    let site = Site::new().await;
    let (mut sam, key) = sam(&site).await;
    let link = link(&mut sam, &key, " Ann@GMail.com ", "viewer").await;
    let now = team(&mut sam).await;
    let open = &now["invitations"][0];
    assert_eq!(
        (&open["email"], &open["role"], &open["by"]),
        (&json!(NEW), &json!("viewer"), &json!(FIRST))
    );
    assert!(!now.to_string().contains(&link));

    let mut ann = site.browser();
    assert_eq!(
        ann.come_with(&link, "google", "3", "a.nn@gmail.com", Value::Null)
            .await,
        "/"
    );
    let me = ann.me().await;
    assert_eq!(
        (&me["state"], &me["role"], &me["mustSetUp"]),
        (&json!("half"), &json!("viewer"), &json!(true))
    );
    assert_eq!(ann.get("/api/board").await.0, 401);
    let half = team(&mut sam).await;
    assert_eq!(half["invitations"], json!([]));
    assert!(half["people"][1]["ends"].is_i64());
    ann.make_passkey().await;
    assert_eq!(ann.me().await["state"], "in");
    assert_eq!(site.ask::<i64>("SELECT count(*) FROM invitations"), 0);

    let now = team(&mut sam).await;
    let one = &now["people"][1];
    assert_eq!(
        (&one["email"], &one["passkey"], &one["ends"], &one["isYou"]),
        (
            &json!("a.nn@gmail.com"),
            &json!(true),
            &Value::Null,
            &json!(false)
        )
    );
    let log: Vec<_> = now["log"]
        .as_array()
        .unwrap()
        .iter()
        .map(|one| {
            (
                one["what"].as_str().unwrap(),
                one["about"].as_str().unwrap(),
            )
        })
        .collect();
    assert_eq!(
        log,
        [
            ("joined", "google"),
            ("invited", "viewer ann@gmail.com"),
            ("firstSignIn", "google")
        ]
    );
}

#[tokio::test]
async fn an_invitation_is_for_one_address_once() {
    let site = Site::new().await;
    let (mut sam, key) = sam(&site).await;
    let link = link(&mut sam, &key, NEW, "viewer").await;
    let try_with = async |link: &str, provider: &str, subject: &str, email: &str| {
        let mut one = site.browser();
        one.come_with(link, provider, subject, email, Value::Null)
            .await
    };
    for (why, link, email) in [
        ("another address", &*link, "bob@gmail.com"),
        ("another link", "x", NEW),
        ("no address", &link, ""),
    ] {
        assert_eq!(try_with(link, "google", "9", email).await, "/?no", "{why}");
    }
    assert_eq!(
        site.browser().first_step("google", "3", NEW).await,
        "/?no",
        "the address alone is not enough"
    );
    // Google says that nobody checked the address.
    let mut one = site.browser();
    let ask = json!({ "provider": "google", "invitation": link });
    let (_, to) = one.post("/api/start", ask).await;
    let mut unchecked = claims("our-google", "3", NEW, &nonce(&to));
    unchecked["email_verified"] = json!(false);
    let token = signed(&unchecked, &KEY, jsonwebtoken::Algorithm::RS256);
    assert_eq!(one.arrive("google", &token).await, "/?no");

    assert_eq!(try_with(&link, "google", "3", NEW).await, "/");
    assert_eq!(try_with(&link, "apple", "a-3", NEW).await, "/?no", "used");
    // They come back before they have a second step, without the link.
    assert_eq!(site.browser().first_step("google", "3", NEW).await, "/");
}

#[tokio::test]
async fn google_vouches_only_for_gmail_and_companies() {
    let site = Site::new().await;
    let (mut sam, key) = sam(&site).await;
    let mail = "ann@example.com";
    let link = link(&mut sam, &key, mail, "viewer").await;
    let mut ann = site.browser();
    for company in [Value::Null, json!(""), json!(true)] {
        assert_eq!(
            ann.come_with(&link, "google", "3", mail, company).await,
            "/?no"
        );
    }
    let mut colleague = ann.clone();
    assert_eq!(
        ann.come_with(&link, "google", "3", mail, json!("example.com"))
            .await,
        "/"
    );
    assert_eq!(
        colleague
            .come_with(&link, "google", "4", mail, json!("example.com"))
            .await,
        "/?no"
    );
    // Apple does for any.
    let mail = "bob@example.com";
    let (_, answer) = sam.act(&key, invite(mail, "viewer")).await;
    let link = answer["invitation"].as_str().unwrap();
    let mut bob = site.browser();
    assert_eq!(
        bob.come_with(link, "apple", "a-4", mail, Value::Null).await,
        "/"
    );
}

#[tokio::test]
async fn an_invitation_ends_after_seven_days() {
    let site = Site::new().await;
    let (mut sam, key) = sam(&site).await;
    let link = link(&mut sam, &key, NEW, "viewer").await;
    let left = site
        .ask::<i64>("SELECT ends - CAST(unixepoch('subsec') * 1000 AS INTEGER) FROM invitations");
    assert!((7 * DAY - 60_000..=7 * DAY).contains(&left), "{left}");
    let mut ann = site.browser();
    assert_eq!(
        ann.come_with(&link, "google", "3", NEW, Value::Null).await,
        "/"
    );
    // They came, but never set up a second step. So Google alone doesn't stay enough.
    site.sql("UPDATE invitations SET ends = 1");
    assert_eq!(site.browser().first_step("google", "3", NEW).await, "/?no");
    assert_eq!(team(&mut sam).await["people"].as_array().unwrap().len(), 1);
    assert_eq!(ann.me().await["state"], "out");

    let link = self::link(&mut sam, &key, NEW, "viewer").await;
    site.sql("UPDATE invitations SET ends = 1");
    assert_eq!(
        ann.come_with(&link, "google", "3", NEW, Value::Null).await,
        "/?no"
    );
    // Whoever is in stays, and the next sign-in clears up.
    let (_, question) = sam.post("/api/signin/ask", json!({})).await;
    assert_eq!(sam.post("/api/signin", key.sign(&question)).await.0, 200);
    assert_eq!(site.ask::<i64>("SELECT count(*) FROM invitations"), 0);
    assert_eq!(site.ask::<i64>("SELECT count(*) FROM users"), 1);
}

#[tokio::test]
async fn an_invitation_can_be_replaced_and_taken_back() {
    let site = Site::new().await;
    let (mut sam, key) = sam(&site).await;
    let first = link(&mut sam, &key, NEW, "super").await;
    let second = link(&mut sam, &key, "an.n@gmail.com", "viewer").await;
    assert_eq!(site.ask::<i64>("SELECT count(*) FROM invitations"), 1);
    let mut ann = site.browser();
    assert_eq!(
        ann.come_with(&first, "google", "3", NEW, Value::Null).await,
        "/?no"
    );
    let back = json!({ "what": "takeBack", "email": NEW });
    assert_eq!(sam.act(&key, back.clone()).await.0, 200);
    assert_eq!(
        ann.come_with(&second, "google", "3", NEW, Value::Null)
            .await,
        "/?no"
    );
    assert_eq!(fails(&mut sam, &key, back).await, no(404, "notHere"));
    for wrong in ["", "ann", "@a.b", "a@b", "a@b.", "a@b@c.d", "a b@c.d"] {
        assert_eq!(
            fails(&mut sam, &key, invite(wrong, "viewer")).await,
            no(400, "noAddress"),
            "{wrong}"
        );
    }
    assert_eq!(
        fails(&mut sam, &key, invite("S.am@gmail.com", "viewer")).await,
        no(409, "already")
    );
}

#[tokio::test]
async fn only_super_admins_see_and_change_the_team() {
    let site = Site::new().await;
    let (mut sam, key) = sam(&site).await;
    let (mut ann, hers) = ann(&site, &mut sam, &key, "admin").await;
    let id = person(&mut sam, FIRST).await["id"].clone();
    for role in ["admin", "support", "viewer"] {
        site.sql(&format!(
            "UPDATE users SET role = '{role}' WHERE email = '{NEW}'"
        ));
        assert_eq!(ann.get("/api/team").await.0, 403);
        for what in [
            invite("bob@gmail.com", "viewer"),
            json!({ "what": "takeBack", "email": "bob@gmail.com" }),
            json!({ "what": "setRole", "id": id, "role": "viewer" }),
            json!({ "what": "removeMember", "id": id }),
        ] {
            assert_eq!(ann.post("/api/ask", what.clone()).await.0, 403);
            // Also with a good proof for something of their own.
            let (_, question) = ann.post("/api/ask", json!({ "what": "newRecovery" })).await;
            let proof = json!({ "passkey": hers.sign(&question) });
            let (status, _) = ann
                .post("/api/do", json!({ "do": what, "proof": proof }))
                .await;
            assert_eq!(status, 403);
        }
    }
    assert_eq!(site.browser().get("/api/team").await.0, 401);
    // A role that was taken away counts at once, also for a question asked before.
    let (mut eve, theirs) = eve(&site).await;
    let what = invite("bob@gmail.com", "super");
    let (_, question) = eve.post("/api/ask", what.clone()).await;
    site.sql(&format!(
        "UPDATE users SET role = 'viewer' WHERE email = '{SECOND}'"
    ));
    let proof = json!({ "passkey": theirs.sign(&question) });
    let answer = eve
        .post("/api/do", json!({ "do": what, "proof": proof }))
        .await;
    assert_eq!(answer.0, 403);
    assert_eq!(site.ask::<i64>("SELECT count(*) FROM invitations"), 0);
}

#[tokio::test]
async fn each_change_needs_a_passkey_for_exactly_this() {
    let site = Site::new().await;
    let (mut sam, key) = sam(&site).await;
    let (_, answer) = sam.act(&key, json!({ "what": "newRecovery" })).await;
    let what = invite(NEW, "viewer");
    let recovery = json!({ "do": what, "proof": { "recovery": answer["recovery"][0] } });
    assert_eq!(sam.post("/api/do", recovery).await.0, 409);
    let (_, question) = sam.post("/api/ask", what).await;
    let other = json!({ "do": invite(NEW, "super"), "proof": { "passkey": key.sign(&question) } });
    assert_eq!(sam.post("/api/do", other).await.0, 401);
    assert_eq!(site.ask::<i64>("SELECT count(*) FROM invitations"), 0);
    let unknown = sam.post("/api/ask", invite(NEW, "owner")).await;
    assert_eq!(unknown.0, 422);
}

#[tokio::test]
async fn nobody_becomes_a_super_admin_without_a_passkey() {
    let site = Site::new().await;
    let (mut sam, key) = sam(&site).await;
    let link = link(&mut sam, &key, NEW, "viewer").await;
    let mut ann = site.browser();
    ann.come_with(&link, "google", "3", NEW, Value::Null).await;
    let id = person(&mut sam, NEW).await["id"].clone();
    let up = json!({ "what": "setRole", "id": id, "role": "super" });
    assert_eq!(
        fails(&mut sam, &key, up.clone()).await,
        no(409, "theirPasskeyFirst")
    );
    let (_, new) = ann.post("/api/setup", json!({ "what": "addCode" })).await;
    let secret = new["secret"].as_str().unwrap().to_owned();
    with_time_for_codes().await;
    let first = json!({ "code": code(&secret, -1) });
    assert_eq!(ann.post("/api/code", first).await.0, 200);
    let one = person(&mut sam, NEW).await;
    assert_eq!(
        (&one["passkey"], &one["code"]),
        (&json!(false), &json!(true))
    );
    assert_eq!(
        fails(&mut sam, &key, up.clone()).await,
        no(409, "theirPasskeyFirst")
    );
    let with = json!({ "do": { "what": "addPasskey" }, "proof": { "code": code(&secret, 0) } });
    let (_, question) = ann.post("/api/do", with).await;
    let (theirs, new) = Key::make(&question);
    let new = json!({ "name": "", "passkey": new });
    assert_eq!(ann.post("/api/passkey", new).await.0, 200);
    assert_eq!(sam.act(&key, up).await.0, 200);
    // They were in with a code perhaps. Now only the passkey counts.
    assert_eq!(ann.me().await["state"], "out");
    ann.first_step("google", "3", NEW).await;
    let next = json!({ "code": code(&secret, 1) });
    assert_eq!(ann.post("/api/second", next).await.0, 401);
    let (_, question) = ann.post("/api/signin/ask", json!({})).await;
    assert_eq!(ann.post("/api/signin", theirs.sign(&question)).await.0, 200);
    assert_eq!(team(&mut ann).await["people"][1]["isYou"], true);

    // Invited as one, there is only the way with a passkey.
    let (_, answer) = sam.act(&key, invite("bob@gmail.com", "super")).await;
    let link = answer["invitation"].as_str().unwrap();
    let mut bob = site.browser();
    bob.come_with(link, "google", "4", "bob@gmail.com", Value::Null)
        .await;
    let code = bob.post("/api/setup", json!({ "what": "addCode" })).await;
    assert_eq!(code.0, 409);
    assert_eq!(bob.get("/api/team").await.0, 401);
}

#[tokio::test]
async fn the_last_super_admin_stays() {
    let site = Site::new().await;
    let (mut sam, key) = sam(&site).await;
    let (mut eve, theirs) = eve(&site).await;
    let mine = person(&mut sam, FIRST).await["id"].clone();
    let other = person(&mut sam, SECOND).await["id"].clone();
    for what in [
        json!({ "what": "setRole", "id": mine, "role": "viewer" }),
        json!({ "what": "removeMember", "id": mine }),
    ] {
        assert_eq!(fails(&mut sam, &key, what).await, no(409, "yourself"));
    }
    // Both take the other one out at the same moment: one of them stays.
    let out = |id: &Value| json!({ "what": "removeMember", "id": id });
    let (_, mine_asked) = sam.post("/api/ask", out(&other)).await;
    let (_, theirs_asked) = eve.post("/api/ask", out(&mine)).await;
    let (first, second) = tokio::join!(
        sam.post(
            "/api/do",
            json!({ "do": out(&other), "proof": { "passkey": key.sign(&mine_asked) } })
        ),
        eve.post(
            "/api/do",
            json!({ "do": out(&mine), "proof": { "passkey": theirs.sign(&theirs_asked) } })
        )
    );
    let mut both = [first.0, second.0];
    both.sort();
    assert_eq!(both, [200, 401]);
    assert_eq!(
        site.ask::<i64>("SELECT count(*) FROM users WHERE role = 'super'"),
        1
    );
}

#[tokio::test]
async fn whoever_is_removed_is_out_at_once() {
    let site = Site::new().await;
    let (mut sam, key) = sam(&site).await;
    let (mut ann, theirs) = ann(&site, &mut sam, &key, "super").await;
    // Whatever they left open goes too: an unused link, and somebody who came with one but isn't done.
    let open = link(&mut ann, &theirs, "bob@gmail.com", "super").await;
    let used = link(&mut ann, &theirs, "kim@gmail.com", "super").await;
    let mut kim = site.browser();
    kim.come_with(&used, "google", "5", "kim@gmail.com", Value::Null)
        .await;
    let mut half = site.browser();
    half.first_step("google", "3", NEW).await;
    let id = person(&mut sam, NEW).await["id"].clone();
    let out = json!({ "what": "removeMember", "id": id });
    assert_eq!(sam.act(&key, out.clone()).await.0, 200);
    for one in [&mut ann, &mut half, &mut kim] {
        assert_eq!(one.me().await["state"], "out");
    }
    let (_, question) = ann.post("/api/signin/ask", json!({})).await;
    assert_eq!(ann.post("/api/signin", theirs.sign(&question)).await.0, 401);
    for (subject, email) in [("3", NEW), ("5", "kim@gmail.com")] {
        let to = site.browser().first_step("google", subject, email).await;
        assert_eq!(to, "/?no");
    }
    let mut bob = site.browser();
    let to = bob
        .come_with(&open, "google", "4", "bob@gmail.com", Value::Null)
        .await;
    assert_eq!(to, "/?no");
    assert_eq!(fails(&mut sam, &key, out).await, no(404, "notHere"));
    for table in ["users", "ways", "passkeys", "sessions"] {
        let count = site.ask::<i64>(&format!("SELECT count(*) FROM {table}"));
        assert_eq!(count, 1, "{table}");
    }
    // What they did stays to be read, and they can be invited again.
    assert_eq!(
        site.ask::<i64>(
            "SELECT count(*) FROM log WHERE email = 'ann@gmail.com' AND what = 'invited'"
        ),
        2
    );
    self::ann(&site, &mut sam, &key, "viewer").await;
}

#[tokio::test]
async fn whoever_isnt_a_super_admin_any_more_leaves_no_links() {
    let site = Site::new().await;
    let (mut sam, key) = sam(&site).await;
    let (mut eve, theirs) = eve(&site).await;
    let link = link(&mut eve, &theirs, NEW, "super").await;
    let id = person(&mut sam, SECOND).await["id"].clone();
    let down = json!({ "what": "setRole", "id": id, "role": "viewer" });
    assert_eq!(sam.act(&key, down).await.0, 200);
    let mut ann = site.browser();
    let to = ann.come_with(&link, "google", "3", NEW, Value::Null).await;
    assert_eq!(to, "/?no");
    let log = &team(&mut sam).await["log"][0];
    assert_eq!(
        (&log["what"], &log["about"]),
        (&json!("roleGiven"), &json!("viewer eve@gmail.com"))
    );
    // Removed, a first super admin doesn't come back by the settings, but by an invitation.
    let gone = json!({ "what": "removeMember", "id": id });
    assert_eq!(sam.act(&key, gone).await.0, 200);
    let mut eve = site.browser();
    assert_eq!(eve.first_step("google", "2", SECOND).await, "/?no");
    let link = self::link(&mut sam, &key, SECOND, "viewer").await;
    let to = eve
        .come_with(&link, "google", "2", SECOND, Value::Null)
        .await;
    assert_eq!(to, "/");
    assert_eq!(eve.me().await["role"], "viewer");
}

#[tokio::test]
async fn the_link_isnt_in_the_file() {
    let site = Site::new().await;
    let (mut sam, key) = sam(&site).await;
    let link = link(&mut sam, &key, NEW, "viewer").await;
    site.sql("PRAGMA wal_checkpoint(TRUNCATE)");
    let file = std::fs::read(&site.file).unwrap();
    let has = |text: &str| file.windows(text.len()).any(|part| part == text.as_bytes());
    assert!(has(NEW) && !has(&link));
}

#[tokio::test]
async fn a_first_address_that_was_removed_doesnt_come_back_by_the_settings() {
    let site = Site::new().await;
    let (mut sam, key) = sam(&site).await;
    // Nobody has used this address yet. It comes by invitation, and with Apple.
    let link = link(&mut sam, &key, SECOND, "viewer").await;
    let mut eve = site.browser();
    let to = eve
        .come_with(&link, "apple", "a-2", SECOND, Value::Null)
        .await;
    assert_eq!(to, "/");
    eve.make_passkey().await;
    let id = person(&mut sam, SECOND).await["id"].clone();
    let out = json!({ "what": "removeMember", "id": id });
    assert_eq!(sam.act(&key, out).await.0, 200);
    let to = site.browser().first_step("google", "2", SECOND).await;
    assert_eq!(to, "/?no");
}
