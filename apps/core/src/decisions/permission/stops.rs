//! When a session's requests all wait for the person from then on: they keep refusing it, or it
//! took something in from outside its folder.

use ainkrad_protocol::api;
use laravel::db;
use laravel::model::update;

use super::{KIND, WAIT, away};
use crate::event_log;
use crate::models::{Decision, Session};
use crate::session_updates;

/// Refusals in all after which a session's requests all wait for the person.
const REFUSALS: usize = 20;

/// [`Session::answers_stopped`]: the person refused it too often.
pub(super) const REFUSED: &str = "refused";
/// [`Session::answers_stopped`]: it took something in from outside its folder.
pub(super) const OUTSIDE: &str = "outside";

/// Stops answering `session` once the person refused its last requests in a row, as many as they
/// set, or [`REFUSALS`] in all.
pub(super) async fn refused_too_often(session: &str) -> laravel::Result<()> {
    let answered = Decision::query()
        .filter(
            Decision::kind.eq(KIND.id)
                & Decision::subject.eq(session)
                & Decision::answer.is_not_null(),
        )
        .order_by(Decision::answered_at.desc())
        .get()
        .await?;
    let answers: Vec<String> = (answered.into_iter())
        .filter_map(|decision| decision.answer)
        .collect();
    let in_a_row = usize::try_from(away::read().await.stop).unwrap_or(usize::MAX);
    let refused = |answer: &String| answer == WAIT;
    let run = answers.len() >= in_a_row && answers.iter().take(in_a_row).all(refused);
    if run || answers.iter().filter(|answer| refused(answer)).count() >= REFUSALS {
        stop(session, REFUSED).await?;
    }
    Ok(())
}

/// The request is for something outside the session's folder: its machine answers a look inside
/// by itself, so a read or a search that asks is one elsewhere, and a fetch is the network. So is
/// a tool this code doesn't know that is given an address or something to search for.
pub fn takes_in(ask: &api::Ask) -> bool {
    matches!(ask.tool_call["kind"].as_str(), Some("read" | "search")) || brings_in(&ask.tool_call)
}

/// Whether a step the agent reports brings in text from outside the session's folder: its own
/// fetch, or a tool this code doesn't know that is given an address or something to search for
/// (a web search some agents report as `other`, an MCP tool).
// ponytail: read from the step's kind and input. Of commands only the ones that ask GitHub or
// the web count ([`asks_elsewhere`]); another can bring text in too (`git log` after a fetch).
// A step that names no kind counts as unknown, so an update that only repeats a local search's
// `query` stops the answers too; look its first row up if that turns out to cost sessions.
pub fn brings_in(step: &serde_json::Value) -> bool {
    match step["kind"].as_str() {
        Some("fetch") => true,
        Some("execute") => (step["rawInput"]["command"].as_str()).is_some_and(asks_elsewhere),
        Some("read" | "edit" | "delete" | "move" | "search" | "think") => false,
        _ => {
            let input = &step["rawInput"];
            step["toolCallId"].is_string()
                && (input["url"].is_string() || input["query"].is_string())
        }
    }
}

/// `gh issue view 5 --comments`, `curl …`: a command that prints what others wrote elsewhere.
/// Its machine lets `gh` look without asking, so nothing else would notice.
fn asks_elsewhere(command: &str) -> bool {
    // Quotes are taken off as the shell does: `"gh" pr 'view' 5` is the same command.
    let plain = command.replace(['\'', '"', '\\'], "");
    plain.split(['|', ';', '&', '\n']).any(|part| {
        let mut words =
            (part.split_whitespace()).skip_while(|word| matches!(*word, "rtk" | "proxy"));
        match words.next() {
            Some("curl" | "wget") => true,
            Some("gh") => words
                .any(|word| matches!(word, "view" | "list" | "diff" | "status" | "search" | "api")),
            _ => false,
        }
    })
}

/// Whether `session`'s answers were stopped for what it took in ([`took_in`]).
pub fn took_outside_text(session: &Session) -> bool {
    session.answers_stopped.as_deref() == Some(OUTSIDE)
}

/// `session` took something in from outside its folder: what it does next may be that text's
/// idea, not the person's, so none of its requests is answered for them any more. An error
/// is the caller's to stop on: what lets the text in must not go on without the stop.
pub async fn took_in(session: &str) -> laravel::Result<()> {
    stop(session, OUTSIDE).await
}

/// [`took_in`], for a caller that holds the session's lock: the rows that brought it in and the
/// stop are one write, so a request in the same rows already waits.
pub async fn took_in_here(session: &mut Session) -> laravel::Result<()> {
    stop_here(session, OUTSIDE).await
}

/// From now on every request of `session` waits for the person. Outside text outranks refusals:
/// it stops the person's own rules too ([`took_outside_text`]).
async fn stop(session: &str, why: &str) -> laravel::Result<()> {
    db::transaction(async |_| {
        let mut session = session_updates::locked(session).await?;
        stop_here(&mut session, why).await
    })
    .await
}

/// [`stop`], with the session's row locked.
async fn stop_here(session: &mut Session, why: &str) -> laravel::Result<()> {
    let stopped = session.answers_stopped.as_deref();
    if stopped == Some(why) || stopped == Some(OUTSIDE) {
        return Ok(());
    }
    update!(session {
        answers_stopped: Some(why.to_owned())
    })
    .await?;
    event_log::append("session.updated", &session.id, session.to_api()).await?;
    Ok(())
}
