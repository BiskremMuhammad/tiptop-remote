//! What a device signs for the server. `host` is the name of the server the app was told to talk to, without a
//! port, so that a signature made for one server is useless at another.
use crate::{Id, Nonce};

/// Signed by the device key.
pub fn signin_message(host: &str, nonce: &Nonce, record: &[u8]) -> Vec<u8> {
    message("tiptop signin v1", host, nonce, record)
}

/// Signed by the device key.
pub fn token_message(host: &str, nonce: &Nonce) -> Vec<u8> {
    message("tiptop token v1", host, nonce, &[])
}

/// Signed by the viewer key.
pub fn delete_message(host: &str, nonce: &Nonce, account: Id) -> Vec<u8> {
    message("tiptop delete v1", host, nonce, &account.0)
}

fn message(label: &str, host: &str, nonce: &Nonce, rest: &[u8]) -> Vec<u8> {
    [label.as_bytes(), host.as_bytes(), &[0], nonce, rest].concat()
}
