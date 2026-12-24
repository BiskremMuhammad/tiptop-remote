//! Both screens show the same six digits only if the server didn't put itself in the middle.
use crate::{Hash, Id, Nonce, sha256};

/// What the new device sends first. It hides the record and nonce until the approving device has answered.
/// The approving device computes it again from what is revealed, and must refuse if it differs.
pub fn join_commit(nonce: &Nonce, record: &[u8]) -> Hash {
    sha256(&[b"tiptop join commit v1", nonce, &sha256(&[record])])
}

/// The six digits both devices show. `answer` and `head` are the approving device's, `nonce` and `record` the new one's.
pub fn join_code(
    account: Id,
    commit: &Hash,
    answer: &Nonce,
    head: &Hash,
    nonce: &Nonce,
    record: &[u8],
) -> String {
    let hash = sha256(&[
        b"tiptop join code v1",
        &account.0,
        commit,
        answer,
        head,
        nonce,
        &sha256(&[record]),
    ]);
    let number = hash[..8]
        .iter()
        .fold(0, |number, byte| number << 8 | u64::from(*byte));
    format!("{:06}", number % 1_000_000)
}
