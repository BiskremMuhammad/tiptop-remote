use axum::{
    http::{StatusCode, header::CONTENT_TYPE},
    response::{IntoResponse, Response},
};

/// What a request gets instead of an answer: `{"error": "<code>"}`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Fail(pub StatusCode, pub &'static str);

pub type Result<T, E = Fail> = std::result::Result<T, E>;

impl Fail {
    /// The token is missing, unknown or expired.
    pub const TOKEN: Fail = Fail(StatusCode::UNAUTHORIZED, "token");
    /// Signing in or asking for a token failed. It doesn't say why, so it can't be used to look up devices.
    pub const SIGN_IN: Fail = Fail(StatusCode::UNAUTHORIZED, "signIn");
    /// A challenge that is expired, used, or from before a restart. Never 401, which would sign the device out.
    pub const NONCE: Fail = Fail(StatusCode::BAD_REQUEST, "nonce");
    pub const MALFORMED: Fail = Fail(StatusCode::BAD_REQUEST, "malformed");
    /// The person is who they say, but has no account here, and this server takes no new ones.
    pub const NO_NEW_ACCOUNTS: Fail = Fail(StatusCode::FORBIDDEN, "noNewAccounts");
    pub const NOT_ON_LIST: Fail = Fail(StatusCode::FORBIDDEN, "notOnList");
    /// This sign-in made the account, so it can't leave it.
    pub const MADE_ACCOUNT: Fail = Fail(StatusCode::FORBIDDEN, "madeAccount");
    /// The device is on the list of the account that its sign-in should leave.
    pub const ON_LIST: Fail = Fail(StatusCode::FORBIDDEN, "onList");
    pub const STALE: Fail = Fail(StatusCode::CONFLICT, "stale");
    pub const BUSY: Fail = Fail(StatusCode::TOO_MANY_REQUESTS, "tooMany");
    pub const FULL: Fail = Fail(StatusCode::SERVICE_UNAVAILABLE, "full");
    pub const BROKEN: Fail = Fail(StatusCode::INTERNAL_SERVER_ERROR, "server");

    pub const fn bad(code: &'static str) -> Fail {
        Fail(StatusCode::BAD_REQUEST, code)
    }
    pub const fn missing(code: &'static str) -> Fail {
        Fail(StatusCode::NOT_FOUND, code)
    }
    pub const fn conflict(code: &'static str) -> Fail {
        Fail(StatusCode::CONFLICT, code)
    }
}

impl IntoResponse for Fail {
    fn into_response(self) -> Response {
        (
            self.0,
            [(CONTENT_TYPE, "application/json")],
            format!(r#"{{"error":"{}"}}"#, self.1),
        )
            .into_response()
    }
}

impl From<rusqlite::Error> for Fail {
    fn from(error: rusqlite::Error) -> Fail {
        tracing::error!(%error, "database");
        Fail::BROKEN
    }
}
