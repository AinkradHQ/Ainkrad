//! Every error leaves Core as the contract's envelope: `{"error": {"code", "message", "fields"?}}`.

use std::borrow::Cow;
use std::collections::BTreeMap;
use std::fmt;

use ainkrad_protocol::api::{ApiError, ErrorBody, ErrorCode};
use laravel::http::Response;
use laravel::prelude::*;
use laravel::validation::InvalidInput;

/// An expected failure with a sentence for the person: `Err(problem(404, "Device not found."))`.
/// A sentence built at run time (naming what was refused, say) works too.
pub fn problem(status: u16, message: impl Into<Cow<'static, str>>) -> laravel::Error {
    laravel::Error::new(status, Message(message.into()))
}

#[derive(Debug)]
struct Message(Cow<'static, str>);

impl fmt::Display for Message {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for Message {}

/// Rewrites the framework's error body into the envelope, keeping status and headers
/// (`Retry-After` and the rate-limit headers among them).
pub fn envelope(response: Response, error: &laravel::Error, _request: &Request) -> Response {
    let status = response.status();
    let invalid = error.downcast_ref::<InvalidInput>();
    let (code, default) = match status.as_u16() {
        400 => (ErrorCode::BadRequest, "The request couldn't be read."),
        401 => (
            ErrorCode::Unauthenticated,
            "Pair this device again: its token is missing or was revoked.",
        ),
        403 => (ErrorCode::Forbidden, "This token may not do that."),
        404 => (ErrorCode::NotFound, "Not found."),
        409 => (ErrorCode::Conflict, "That can't be done now."),
        410 => (
            ErrorCode::CursorExpired,
            "That cursor is too old: load from the start.",
        ),
        422 => (ErrorCode::Invalid, "Check the highlighted fields."),
        429 => (
            ErrorCode::RateLimited,
            "Too many tries. Wait a minute, then try again.",
        ),
        503 => (ErrorCode::RunnerOffline, "That machine isn't connected."),
        504 => (
            ErrorCode::RunnerTimeout,
            "The machine didn't answer in time. Try again.",
        ),
        s if s >= 500 => (
            ErrorCode::Unknown("server_error".into()),
            "Something went wrong in Core. Its log says what.",
        ),
        _ => (ErrorCode::BadRequest, "The request couldn't be handled."),
    };
    let message = match (error.downcast_ref::<Message>(), invalid) {
        (Some(message), _) => message.0.clone().into_owned(),
        (None, Some(invalid)) => invalid
            .errors()
            .values()
            .flatten()
            .next()
            .cloned()
            .unwrap_or_else(|| default.to_owned()),
        (None, None) => default.to_owned(),
    };
    let fields = invalid.map(|invalid| {
        invalid
            .errors()
            .iter()
            .map(|(field, messages)| (field.clone(), messages.clone()))
            .collect::<BTreeMap<_, _>>()
    });
    let body = ApiError {
        error: ErrorBody {
            code,
            message,
            fields,
        },
    };

    let mut rewritten = Response::new((status, Json(body)));
    for (name, value) in response.headers() {
        if name != "content-type" && name != "content-length" {
            rewritten.headers_mut().append(name, value.clone());
        }
    }
    rewritten
}
