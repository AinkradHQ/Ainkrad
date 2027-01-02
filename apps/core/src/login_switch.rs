//! Auto-switch (M2 E3-7 C6): when a session's agent refuses a turn for a usage limit or a
//! rejected login, Core marks that account limited or expired, and the session runs on the
//! agent's next usable account from its next turn. A pinned session stays and is told so.

use std::sync::LazyLock;
use std::time::Duration;

use ainkrad_protocol::link::Down;
use laravel::db;
use laravel::model::update;
use laravel::time::Timestamp;
use regex::Regex;
use serde_json::json;

use crate::event_log;
use crate::hub::Hub;
use crate::logins;
use crate::models::{Session, State};

/// How long a limit lasts when the agent doesn't say.
const LIMIT_FOR: Duration = Duration::from_secs(5 * 60 * 60);

/// What an agent's refusal says about its account.
#[derive(Debug, PartialEq, Eq)]
pub enum Refusal {
    /// A usage or rate limit, until when if the agent says (seconds from now, or a moment).
    Limited(Option<Until>),
    /// The login was rejected: it must be added again.
    Expired,
}

/// When a limit ends, as the agent said it.
#[derive(Debug, PartialEq, Eq)]
pub enum Until {
    At(i64),
    In(u64),
}

#[allow(
    clippy::expect_used,
    reason = "constant patterns; the tests below compile them"
)]
static EXPIRED: LazyLock<Regex> = LazyLock::new(|| {
    // ACP's authRequired (Claude's and Codex's adapters), Claude's "run /login", HTTP 401.
    Regex::new(r"(?i)authentication required|\brun /login\b|\b401\b|unauthori[sz]ed|login expired|token (has )?expired|invalid api key")
        .expect("a valid pattern")
});

#[allow(
    clippy::expect_used,
    reason = "constant patterns; the tests below compile them"
)]
static USAGE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(concat!(
        // Claude (the SDK's USAGE_LIMIT_ERROR_PREFIXES, and the adapter's errorKind).
        r"(?i)you(?:'|’)ve (?:hit|reached) your|you(?:'|’)re out of (?:extra )?usage|out of usage|",
        r#""errorKind":"rate_limit"|"#,
        // Codex (codexErrorInfo) and its message.
        r"usageLimitExceeded|usage limit|",
        // Gemini.
        r"RESOURCE_EXHAUSTED|exhausted your capacity|quota"
    ))
    .expect("a valid pattern")
});

/// A short rate limit (too many requests for now), not a usage allowance running out.
#[allow(
    clippy::expect_used,
    reason = "constant patterns; the tests below compile them"
)]
static RATE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)rateLimitExceeded|\b429\b|rate.limit|too many requests")
        .expect("a valid pattern")
});

/// How long a bare rate limit lasts when the agent doesn't say.
const RATE_FOR: u64 = 60;

#[allow(
    clippy::expect_used,
    reason = "constant patterns; the tests below compile them"
)]
static RESETS_AT: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r#""resetsAt"\s*:\s*(\d{9,11})"#).expect("a valid pattern"));

#[allow(
    clippy::expect_used,
    reason = "constant patterns; the tests below compile them"
)]
static RESETS_IN: LazyLock<Regex> = LazyLock::new(|| {
    // "try again in 2 hours 15 minutes", "reset after 1h30m0s", "Please retry in 22h42m41.05s": the
    // units are read by PART.
    Regex::new(r"(?i)(?:try again in|retry in|reset(?:s)? (?:after|in))\s+([0-9a-z ,]+)")
        .expect("a valid pattern")
});

#[allow(
    clippy::expect_used,
    reason = "constant patterns; the tests below compile them"
)]
static PART: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)(\d+)\s*(h|m|s)").expect("a valid pattern"));

/// What the agent's refusal (a turn's `error`) says, if it is about the account.
pub fn refusal(text: &str) -> Option<Refusal> {
    if EXPIRED.is_match(text) {
        return Some(Refusal::Expired);
    }
    let usage = USAGE.is_match(text);
    if !usage && !RATE.is_match(text) {
        return None;
    }
    if let Some(at) = RESETS_AT.captures(text).and_then(|c| c[1].parse().ok()) {
        return Some(Refusal::Limited(Some(Until::At(at))));
    }
    let wait = RESETS_IN.captures(text).map(|c| {
        PART.captures_iter(&c[1])
            .map(|part| {
                let n: u64 = part[1].parse().unwrap_or(0);
                match part[2].to_ascii_lowercase().as_str() {
                    "h" => n * 3600,
                    "m" => n * 60,
                    _ => n,
                }
            })
            .sum::<u64>()
    });
    let said = wait.filter(|s| *s > 0).map(Until::In);
    // A bare rate limit passes in a minute; a usage limit without a time waits LIMIT_FOR.
    Some(Refusal::Limited(
        said.or((!usage).then_some(Until::In(RATE_FOR))),
    ))
}

/// When a limit ends: as said, else [`LIMIT_FOR`] from `now`.
fn until(said: Option<Until>, now: Timestamp) -> Timestamp {
    let at = match said {
        Some(Until::At(seconds)) => Timestamp::from_second(seconds).ok(),
        Some(Until::In(seconds)) => now.checked_add(Duration::from_secs(seconds)).ok(),
        None => None,
    };
    at.filter(|at| *at > now)
        .unwrap_or_else(|| now.checked_add(LIMIT_FOR).unwrap_or(now))
}

/// Acts on a turn the agent refused with `error` on account `login`: marks that account, then switches a
/// session that isn't pinned to the agent's next usable account. Errors are logged: the rows
/// are stored either way.
pub async fn after_refusal(session: &Session, error: &str, login: &str) {
    if let Err(error) = switch(session, error, login).await {
        tracing::warn!(session = %session.id, %error, "couldn't act on the agent's refusal");
    }
}

async fn switch(session: &Session, error: &str, login: &str) -> laravel::Result<()> {
    let Some(refusal) = refusal(error) else {
        return Ok(());
    };
    // The account the agent ran on, as the machine said.
    let Some(mut account) = logins::readable(login).await else {
        return Ok(());
    };
    let (limited_until, why, reason) = match refusal {
        Refusal::Limited(said) => (
            Some(until(said, laravel::now().timestamp())),
            "hit its usage limit",
            "limit",
        ),
        Refusal::Expired => (None, "was refused: add it again", "expired"),
    };
    db::transaction(async |_| logins::mark(&mut account, limited_until).await).await?;
    // A failed session can't go on; one already on another account has switched.
    if session.state == State::Failed || session.login_id.as_deref() != Some(login) {
        return Ok(());
    }
    let from = account.label.clone();
    let next = if session.login_pinned {
        None
    } else {
        logins::first_usable(&session.agent, Some(&account.id), Some(&session.id))
            .await?
            .0
    };
    // What apps toast: the switch, or why there was none (`to` null).
    let switched = |to: Option<&str>| {
        json!({ "session_id": session.id, "agent": session.agent, "from": account.id, "to": to,
            "reason": reason, "pinned": session.login_pinned })
    };
    let Some(next) = next else {
        event_log::append("login.switched", &session.id, switched(None)).await?;
        let note = if session.login_pinned {
            format!("{from} {why}. This AI Session stays on it, as it was pinned.")
        } else {
            format!("{from} {why}, and no other account of this agent is ready.")
        };
        return tell(session, None, note).await;
    };
    let to = next.id.clone();
    db::transaction(async |_| {
        let mut moved = crate::session_updates::locked(&session.id).await?;
        update!(moved {
            login_id: Some(to.clone())
        })
        .await?;
        event_log::append("session.updated", &moved.id, moved.to_api()).await?;
        event_log::append("login.switched", &moved.id, switched(Some(&to))).await?;
        Ok(())
    })
    .await?;
    let note = format!("{from} {why}. Switched to {}.", next.label);
    tell(session, Some(logins::for_start(&next)), note).await
}

/// Tells the machine; the note comes back as a row in the session's history.
async fn tell(
    session: &Session,
    login: Option<ainkrad_protocol::link::Login>,
    note: String,
) -> laravel::Result<()> {
    let hub = laravel::resolve::<Hub>().await?;
    let frame = Down::SessionLogin {
        session_id: session.id.clone().into(),
        login,
        note,
    };
    hub.send(&session.runner_id, frame).await;
    Ok(())
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use super::*;

    #[test]
    fn claude_limits_and_logins_are_told_apart() {
        // The adapter's JSON-RPC error for a usage limit: its message and data.
        let limit = r#"Internal error: You've hit your limit · resets 5pm (Europe/London) {"errorKind":"rate_limit","rateLimit":{"resetsAt":1765900800,"status":"rejected"}}"#;
        assert_eq!(
            refusal(limit),
            Some(Refusal::Limited(Some(Until::At(1_765_900_800))))
        );
        assert_eq!(
            refusal("You're out of extra usage"),
            Some(Refusal::Limited(None))
        );
        assert_eq!(refusal("Authentication required"), Some(Refusal::Expired));
        assert_eq!(
            refusal("Login expired · Run /login to sign in again"),
            Some(Refusal::Expired)
        );
    }

    #[test]
    fn codex_and_gemini_limits_say_when_they_end() {
        let codex = r#"Internal error {"message":"You've hit your usage limit. Upgrade to Pro, or try again in 2 hours 15 minutes.","codexErrorInfo":"usageLimitExceeded"}"#;
        assert_eq!(
            refusal(codex),
            Some(Refusal::Limited(Some(Until::In(2 * 3600 + 15 * 60))))
        );
        let gemini =
            "You have exhausted your capacity on this model. Your quota will reset after 1h30m0s.";
        assert_eq!(
            refusal(gemini),
            Some(Refusal::Limited(Some(Until::In(5400))))
        );
        assert_eq!(
            refusal("[429 Too Many Requests] RESOURCE_EXHAUSTED"),
            Some(Refusal::Limited(None))
        );
        // The Antigravity CLI, as its whole answer to a prompt (2027-01-01 walk).
        let antigravity = "agent executor error: generating and executing: Error 429, Message: You exceeded your current quota, please check your plan and billing details.\nPlease retry in 22h42m41.053815588s., Status: RESOURCE_EXHAUSTED, Details: [map[@type:type.googleapis.com/google.rpc.Help]]";
        assert_eq!(
            refusal(antigravity),
            Some(Refusal::Limited(Some(Until::In(22 * 3600 + 42 * 60))))
        );
    }

    #[test]
    fn a_bare_rate_limit_waits_a_minute_unless_it_says() {
        for bare in [
            "429 Too Many Requests",
            "Rate limit reached for requests",
            r#"{"codexErrorInfo":"rateLimitExceeded"}"#,
        ] {
            assert_eq!(
                refusal(bare),
                Some(Refusal::Limited(Some(Until::In(60)))),
                "{bare}"
            );
        }
        assert_eq!(
            refusal("rate limit: try again in 5 minutes"),
            Some(Refusal::Limited(Some(Until::In(300))))
        );
        // Usage wording wins: a quota is no one-minute wait.
        assert_eq!(
            refusal("429: Quota exceeded for this month"),
            Some(Refusal::Limited(None))
        );
    }

    #[test]
    fn other_failures_are_not_about_the_account() {
        for text in [
            "Internal error",
            "The agent refused session/prompt: bad request",
            "",
        ] {
            assert_eq!(refusal(text), None, "{text}");
        }
    }

    #[test]
    fn a_limit_without_a_time_lasts_five_hours() {
        let now = Timestamp::from_second(1_765_000_000).unwrap();
        assert_eq!(until(None, now).as_second(), 1_765_000_000 + 5 * 3600);
        assert_eq!(until(Some(Until::In(60)), now).as_second(), 1_765_000_060);
        // A moment already past falls back too.
        assert_eq!(
            until(Some(Until::At(1)), now).as_second(),
            1_765_000_000 + 5 * 3600
        );
    }
}
