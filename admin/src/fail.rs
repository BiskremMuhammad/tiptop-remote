use axum::{
    http::StatusCode,
    response::{IntoResponse, Response},
};
use serde_json::json;

/// What a request gets instead of an answer: `{"error": "<code>"}`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Fail(pub StatusCode, pub &'static str);

pub type Result<T, E = Fail> = std::result::Result<T, E>;

impl Fail {
    /// Signing in or proving something failed. It never says why.
    pub const NO: Fail = Fail(StatusCode::UNAUTHORIZED, "no");
    /// Nobody is signed in here, or not any more.
    pub const OUT: Fail = Fail(StatusCode::UNAUTHORIZED, "out");
    pub const NOT_HERE: Fail = Fail(StatusCode::NOT_FOUND, "notHere");
    pub const ELSEWHERE: Fail = Fail(StatusCode::FORBIDDEN, "elsewhere");
    /// The last way in or the last second step stays.
    pub const LAST: Fail = Fail(StatusCode::CONFLICT, "last");
    pub const FULL: Fail = Fail(StatusCode::CONFLICT, "full");
    /// An authenticator is too little for a super admin, and for whoever still has a passkey.
    pub const PASSKEY_FIRST: Fail = Fail(StatusCode::CONFLICT, "passkeyFirst");
    /// Only for super admins.
    pub const NOT_YOURS: Fail = Fail(StatusCode::FORBIDDEN, "notYours");
    /// Nobody changes their own role or removes themselves.
    pub const YOURSELF: Fail = Fail(StatusCode::CONFLICT, "yourself");
    pub const THEIR_PASSKEY_FIRST: Fail = Fail(StatusCode::CONFLICT, "theirPasskeyFirst");
    /// Somebody with this address is in the team.
    pub const ALREADY: Fail = Fail(StatusCode::CONFLICT, "already");
    /// Somebody with this address tests already.
    pub const ALREADY_TESTS: Fail = Fail(StatusCode::CONFLICT, "alreadyTests");
    pub const TOO_MANY_TESTERS: Fail = Fail(StatusCode::CONFLICT, "tooManyTesters");
    pub const NO_PLATFORM: Fail = Fail(StatusCode::BAD_REQUEST, "noPlatform");
    /// Nothing that can be seen was typed.
    pub const NO_NAME: Fail = Fail(StatusCode::BAD_REQUEST, "noName");
    pub const NO_ADDRESS: Fail = Fail(StatusCode::BAD_REQUEST, "noAddress");
    pub const BUSY: Fail = Fail(StatusCode::TOO_MANY_REQUESTS, "tooMany");
    /// Google's or Apple's keys can't be had right now.
    pub const PROVIDER: Fail = Fail(StatusCode::SERVICE_UNAVAILABLE, "provider");
    /// GitHub doesn't answer, or something else than it should.
    pub const GITHUB: Fail = Fail(StatusCode::SERVICE_UNAVAILABLE, "github");
    /// Another version waits by now, or none.
    pub const ANOTHER: Fail = Fail(StatusCode::CONFLICT, "another");
    pub const NO_RELEASE_KEY: Fail = Fail(StatusCode::CONFLICT, "noReleaseKey");
    pub const BROKEN: Fail = Fail(StatusCode::INTERNAL_SERVER_ERROR, "server");
}

impl IntoResponse for Fail {
    fn into_response(self) -> Response {
        (self.0, axum::Json(json!({ "error": self.1 }))).into_response()
    }
}

impl From<rusqlite::Error> for Fail {
    fn from(error: rusqlite::Error) -> Fail {
        tracing::error!(%error, "database");
        Fail::BROKEN
    }
}
