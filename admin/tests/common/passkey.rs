//! A passkey in software. It signs whatever it is told to, so a test can also be a wrong one.
use super::{HOST, ORIGIN};
use base64::{Engine, prelude::BASE64_URL_SAFE_NO_PAD as B64};
use p256::ecdsa::{Signature, SigningKey, signature::Signer};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

#[derive(Clone)]
pub struct Key {
    key: SigningKey,
    pub id: Vec<u8>,
    user: Vec<u8>,
    pub origin: String,
    pub name: String,
    /// A person is there (1), and showed who they are (4).
    pub flags: u8,
}

fn client(kind: &str, challenge: &Value, origin: &str) -> Vec<u8> {
    json!({ "type": kind, "challenge": challenge, "origin": origin, "crossOrigin": false })
        .to_string()
        .into_bytes()
}

impl Key {
    /// Makes a new one, as the browser does. Gives back what the page sends.
    pub fn make(question: &Value) -> (Key, Value) {
        let ask = &question["publicKey"];
        assert_eq!(ask["rp"]["id"], HOST);
        assert_eq!(ask["authenticatorSelection"]["residentKey"], "required");
        assert_eq!(
            ask["authenticatorSelection"]["userVerification"],
            "required"
        );
        let (mut seed, mut id) = ([0; 32], vec![0; 16]);
        getrandom::fill(&mut seed).unwrap();
        getrandom::fill(&mut id).unwrap();
        let key = SigningKey::from_slice(&seed).unwrap();
        let user = B64.decode(ask["user"]["id"].as_str().unwrap()).unwrap();
        let one = Key {
            key,
            id,
            user,
            origin: ORIGIN.into(),
            name: HOST.into(),
            flags: 5,
        };
        let point = one.key.verifying_key().to_sec1_point(false);
        let point = point.as_bytes();

        let mut auth = one.auth(0x40);
        auth.extend([0; 16]);
        auth.extend((one.id.len() as u16).to_be_bytes());
        auth.extend(&one.id);
        // {1: 2, 3: -7, -1: 1, -2: x, -3: y}
        auth.extend([0xa5, 1, 2, 3, 0x26, 0x20, 1, 0x21, 0x58, 32]);
        auth.extend(&point[1..33]);
        auth.extend([0x22, 0x58, 32]);
        auth.extend(&point[33..]);
        let mut object = b"\xa3\x63fmt\x64none\x67attStmt\xa0\x68authData\x58".to_vec();
        object.push(auth.len() as u8);
        object.extend(auth);
        let answer = json!({ "id": B64.encode(&one.id), "rawId": B64.encode(&one.id), "type": "public-key", "response": {
            "attestationObject": B64.encode(object), "clientDataJSON": B64.encode(client("webauthn.create", &ask["challenge"], ORIGIN)) } });
        (one, answer)
    }

    fn auth(&self, more: u8) -> Vec<u8> {
        let mut auth = Sha256::digest(self.name.as_bytes()).to_vec();
        auth.push(self.flags | more);
        auth.extend([0; 4]);
        auth
    }

    pub fn sign(&self, question: &Value) -> Value {
        assert_eq!(question["publicKey"]["userVerification"], "required");
        assert!(question.get("mediation").is_none());
        let (auth, client) = (
            self.auth(0),
            client(
                "webauthn.get",
                &question["publicKey"]["challenge"],
                &self.origin,
            ),
        );
        let signature: Signature = self
            .key
            .sign(&[&auth[..], &Sha256::digest(&client)[..]].concat());
        json!({ "id": B64.encode(&self.id), "rawId": B64.encode(&self.id), "type": "public-key", "response": {
            "authenticatorData": B64.encode(auth), "clientDataJSON": B64.encode(client), "signature": B64.encode(signature.to_der()), "userHandle": B64.encode(&self.user) } })
    }

    pub fn sign_bytes(&self, bytes: &[u8]) -> Signature {
        self.key.sign(bytes)
    }

    /// As the page names it.
    pub fn name_id(&self) -> String {
        B64.encode(&self.id)
    }

    pub fn user(&self) -> &[u8] {
        &self.user
    }

    pub fn of(mut self, user: &[u8]) -> Key {
        self.user = user.into();
        self
    }
}
