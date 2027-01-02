//! A session's history: the rows its machine streams up (`session.events`), stored once each in
//! `session_updates` and acknowledged, and what they do to the session's state.

use std::collections::HashMap;

use ainkrad_protocol::api::{SessionState, SessionUpdateRow, Update};
use ainkrad_protocol::link::{Ack, Down, SessionMark};
use laravel::db::{self, col};
use laravel::model::update;
use laravel::time::Timestamp;
use serde_json::Value;

use crate::decisions::{self, permission};
use crate::event_log;
use crate::models::{Session, State};
use crate::session_state::{self, Input, Snapshot};

/// The most rows one page of history returns.
pub const PAGE: u32 = 500;

#[derive(db::FromRow)]
struct Stored {
    seq: i64,
    at: Timestamp,
    kind: String,
    data: Value,
}

/// Stores the rows Core doesn't have yet, applies them, and returns the ack to send. `None`
/// when the session isn't this machine's: a machine only writes its own sessions.
pub async fn ingest(
    runner: &str,
    session_id: &str,
    rows: Vec<SessionUpdateRow>,
) -> laravel::Result<Option<Ack>> {
    if owned(runner, session_id).await?.is_none() {
        return Ok(None);
    }
    let (last, session, refusal, worked, said, prompts, failed, asks) =
        db::transaction(async |_| {
            let mut session = locked(session_id).await?;
            let mut last = last_seq(session_id).await?;
            // The agent's own refusal (the machine names the account it ran on): a usage limit or a
            // rejected login may switch the account.
            let mut refusal = None;
            let mut worked = false;
            // A turn ended in these rows: what was said in it goes into the Brain's record.
            let mut said = false;
            // The prompts in these rows: one may ask the Brain to remember something.
            let mut prompts = Vec::new();
            // A step failed in these rows: a run of them may mean the session is stuck on its model.
            let mut failed = false;
            // A request came in with these rows, or the open one went unanswered; and the agent
            // took something in from outside the session's folder ([`permission::brings_in`]).
            let mut asked = false;
            let was_asking = session_state::pending_ask_id(&session.pending_ask);
            let mut fetched = false;
            let mut snapshot = Snapshot::of(&session);
            let mut changed = false;
            // A resent row (seq at or below what is stored) is skipped, so a retry never doubles. A
            // row after a missing one isn't stored: the ack says where the machine resends from. A
            // `gap` stands for the rows the machine dropped, `from` to `to`, and takes the seq `to`:
            // it fills the hole when it starts at or before the next seq.
            for mut row in rows {
                if row.seq as i64 <= last {
                    continue;
                }
                // What the person can always allow is Core's to say, whatever a machine sends.
                if let Update::Ask(ask) = &mut row.update {
                    ask.always = permission::kind(ask);
                }
                let fills =
                    matches!(row.update, Update::Gap { from, .. } if from as i64 <= last + 1);
                if row.seq as i64 != last + 1 && !fills {
                    break;
                }
                let stored = serde_json::to_value(&row)?;
                db::table("session_updates")
                    .insert(db::values! {
                        session_id: session_id,
                        seq: row.seq as i64,
                        at: row.at,
                        kind: stored["kind"].as_str().unwrap_or_default().to_owned(),
                        data: stored["data"].clone(),
                    })
                    .await?;
                changed |= session_state::apply(&mut snapshot, Input::Row(&row.update));
                said |= crate::brain::record::ends_turn(&row.update);
                if let Update::User { text, .. } = &row.update {
                    prompts.push((row.seq, text.clone()));
                }
                failed |= matches!(&row.update, Update::Acp(acp) if acp["status"] == "failed");
                asked |= matches!(&row.update, Update::Ask(_));
                fetched |= matches!(&row.update, Update::Acp(acp) if permission::brings_in(acp));
                // The batch's last refusal or completed turn decides: a refusal after a good turn
                // marks the account, a good turn after a refusal clears it.
                match &row.update {
                    Update::TurnEnd {
                        error: Some(error),
                        login_id: Some(login),
                        ..
                    }
                    | Update::State {
                        error: Some(error),
                        login_id: Some(login),
                        ..
                    } => {
                        refusal = Some((error.clone(), login.to_string()));
                        worked = false;
                    }
                    // Only a turn the agent finished proves its account works, not a cancelled one.
                    Update::TurnEnd {
                        error: None,
                        stop_reason,
                        ..
                    } if stop_reason == "end_turn" => {
                        refusal = None;
                        worked = true;
                    }
                    _ => {}
                }
                event_log::append("session.update", session_id, &row).await?;
                last = row.seq as i64;
            }
            if changed {
                save(&mut session, snapshot).await?;
            }
            // With the rows that brought it in: a request among them already waits.
            if fetched {
                permission::took_in_here(&mut session).await?;
            }
            let dropped = was_asking.is_some()
                && session_state::pending_ask_id(&session.pending_ask) != was_asking;
            let asks = (asked, dropped);
            Ok((last, session, refusal, worked, said, prompts, failed, asks))
        })
        .await?;
    let (asked, dropped) = asks;
    // Apart from the ack, which never waits on it: it reads accounts and tells the machine over
    // this same link. The rows are stored either way; an ask that wasn't answered stays open.
    laravel::task::spawn(async move {
        if let Some((error, login)) = refusal {
            crate::login_switch::after_refusal(&session, &error, &login).await;
        }
        if let Some(login) = session.login_id.as_deref().filter(|_| worked) {
            crate::logins::worked(login).await;
        }
        if failed {
            crate::decisions::session_model::after_failure(&session).await;
        }
        let id = session.id.clone();
        if dropped {
            ask_dropped(&id).await;
        }
        for (seq, text) in prompts {
            crate::brain::remember::said(&id, &session.project_id, seq, &text).await;
        }
        if let Err(error) = crate::session_actions::answer_if_allowed(session, asked).await {
            tracing::warn!(session = %id, %error, "couldn't answer an allowed ask");
        }
        // The agent may have opened a pull request itself, and a push starts its checks.
        if said && let Err(error) = crate::session_pulls::follow(&id, true).await {
            tracing::warn!(session = %id, %error, "couldn't read the session's pull requests");
        }
        // Last: the model reads the new rows, which can take seconds.
        if said {
            let recorded = async {
                crate::brain::record::index(&id).await?;
                crate::brain::record::read().await?;
                crate::brain::suggest::pass().await
            };
            if let Err(error) = recorded.await {
                tracing::warn!(session = %id, %error, "couldn't index a turn for the record");
            }
        }
    });
    Ok(Some(Ack {
        session_id: session_id.to_owned().into(),
        seq: last.max(0) as u64,
    }))
}

/// The machine reported a state (`session.state`).
pub async fn machine_state(
    runner: &str,
    session_id: &str,
    state: &SessionState,
    error: Option<&str>,
) -> laravel::Result<()> {
    if owned(runner, session_id).await?.is_none() {
        return Ok(());
    }
    let dropped = db::transaction(async |_| {
        let mut session = locked(session_id).await?;
        let was_asking = session_state::pending_ask_id(&session.pending_ask);
        let mut snapshot = Snapshot::of(&session);
        if session_state::apply(&mut snapshot, Input::Machine(state, error)) {
            save(&mut session, snapshot).await?;
        }
        Ok(was_asking.is_some()
            && session_state::pending_ask_id(&session.pending_ask) != was_asking)
    })
    .await?;
    if dropped {
        ask_dropped(session_id).await;
    }
    Ok(())
}

/// The session's open request went away unanswered (its turn ended, or its machine restarted):
/// the decision about it waits for nothing any more.
async fn ask_dropped(session: &str) {
    if let Err(error) = decisions::close_held(&permission::KIND, session).await {
        tracing::warn!(session, %error, "couldn't close the decision about a dropped ask");
    }
}

/// What `welcome` says and what follows it: the last stored seq of each of the machine's live
/// sessions, its reported states applied, and `session.end` for sessions ended while it was away.
pub async fn on_hello(
    runner: &str,
    marks: &[SessionMark],
) -> laravel::Result<(Vec<Ack>, Vec<Down>)> {
    let sessions = Session::query()
        .filter(Session::runner_id.eq(runner) & Session::state.ne(State::Failed))
        .get()
        .await?;
    let marks: HashMap<&str, &SessionMark> =
        marks.iter().map(|mark| (mark.id.as_str(), mark)).collect();
    let (mut acks, mut ends) = (Vec::new(), Vec::new());
    for session in sessions {
        let mark = marks.get(session.id.as_str());
        if session.state == State::Ended {
            if mark.is_some_and(|mark| mark.state != SessionState::Ended) {
                ends.push(Down::SessionEnd {
                    session_id: session.id.clone().into(),
                });
            }
            continue;
        }
        acks.push(Ack {
            session_id: session.id.clone().into(),
            seq: last_seq(&session.id).await?.max(0) as u64,
        });
        if let Some(mark) = mark {
            machine_state(runner, &session.id, &mark.state, None).await?;
        }
    }
    Ok((acks, ends))
}

/// Rows after `after`, oldest first, at most `limit`.
pub async fn page(
    session_id: &str,
    after: i64,
    limit: u32,
) -> laravel::Result<Vec<SessionUpdateRow>> {
    let rows: Vec<Stored> = db::table("session_updates")
        .filter(col("session_id").eq(session_id) & col("seq").gt(after))
        .order_by(col("seq").asc())
        .limit(u64::from(limit.min(PAGE)))
        .get()
        .await?;
    Ok(rows
        .into_iter()
        .filter_map(|row| {
            serde_json::from_value(serde_json::json!({ "seq": row.seq, "at": row.at, "kind": row.kind, "data": row.data })).ok()
        })
        .collect())
}

/// Writes the snapshot to the session and records `session.updated`. Call inside a transaction.
pub async fn save(session: &mut Session, snapshot: Snapshot) -> laravel::Result<()> {
    let Snapshot {
        state,
        title,
        pending_ask,
        usage,
        error,
        step,
        step_call,
        branch,
        branches,
        repos,
        focus: _,
        needs,
    } = snapshot;
    // Its machine has it now, or it ended before any did: what its first prompt carried goes.
    if session.state == State::Starting && state != State::Starting {
        crate::session_attachments::forget(&session.id).await?;
    }
    // The moment it began working; an ask, a pause or an end clears it.
    let working_since = match (session.state, state) {
        (State::Working, State::Working) => session.working_since,
        (_, State::Working) => Some(laravel::now().timestamp()),
        _ => None,
    };
    let was = session.title.clone();
    update!(session {
        state,
        working_since,
        title,
        pending_ask,
        usage,
        error,
        step,
        step_call,
        branch,
        branches: laravel::db::Json(branches),
        repos: laravel::db::Json(repos),
        needs: needs.and_then(|needs| serde_json::to_value(needs).ok())
    })
    .await?;
    crate::terminals::follow_session(&session.id, &was, &session.title).await?;
    event_log::append("session.updated", &session.id, session.to_api()).await?;
    Ok(())
}

/// The session as stored now, its row locked until the transaction ends: two writers (rows from
/// the machine, a push or rename) never save over each other. Call inside a transaction.
pub async fn locked(session_id: &str) -> laravel::Result<Session> {
    let _: Option<String> = db::table("sessions")
        .filter(col("id").eq(session_id))
        .lock_for_update()
        .value("id")
        .await?;
    Session::find(session_id)
        .await?
        .ok_or_else(|| crate::http::errors::problem(404, "Session not found."))
}

async fn owned(runner: &str, session_id: &str) -> laravel::Result<Option<Session>> {
    let session = Session::find(session_id).await?;
    if session
        .as_ref()
        .is_some_and(|session| session.runner_id != runner)
    {
        tracing::warn!(%runner, %session_id, "a machine sent rows for a session that isn't its own");
        return Ok(None);
    }
    Ok(session)
}

async fn last_seq(session_id: &str) -> laravel::Result<i64> {
    let last: Option<i64> = db::table("session_updates")
        .filter(col("session_id").eq(session_id))
        .max("seq")
        .await?;
    Ok(last.unwrap_or(0))
}

/// The API's page shape: `next` is the cursor for a full page, `null` at the end.
pub fn page_body(updates: Vec<SessionUpdateRow>, limit: u32) -> Value {
    let next = (updates.len() as u32 >= limit.min(PAGE))
        .then(|| updates.last().map(|row| row.seq))
        .flatten();
    serde_json::json!({ "updates": updates, "next": next })
}
