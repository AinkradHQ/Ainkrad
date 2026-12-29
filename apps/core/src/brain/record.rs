//! The record: every finished turn of an AI Session as rows to search, one a message. A prompt
//! the person typed, a message of the agent (its streamed chunks joined) and each tool call (its
//! title and the start of what it answered) are a row each, read out of `session_updates`, which
//! stays the truth: the rows here can always be made again from it.

use std::collections::HashMap;

use ainkrad_protocol::api::{self, RecordOrigin, SessionState, SessionUpdateRow, Update};
use laravel::db::{self, col};
use laravel::time::Timestamp;
use serde_json::Value;

use crate::lore::search::{START, STOP, marked};
use crate::session_updates::{self, PAGE};

/// The most characters of a row that are kept (its migration: a tsvector holds 1 MB).
const BODY: usize = 100_000;
/// How much of a tool call's answer is kept: its first lines say what came back.
const ANSWER: usize = 400;

/// A row of the record before it is stored.
#[derive(Debug, PartialEq)]
struct Piece {
    seq: u64,
    through: u64,
    at: Timestamp,
    origin: RecordOrigin,
    body: String,
}

/// The update ends a turn or the session: what was said before it is ready to index.
pub fn ends_turn(update: &Update) -> bool {
    match update {
        Update::TurnEnd { .. } => true,
        Update::State { state, .. } => {
            matches!(state, SessionState::Ended | SessionState::Failed)
        }
        _ => false,
    }
}

/// Indexes the session's turns that finished since the last time. Safe to call twice at once.
pub async fn index(session_id: &str) -> laravel::Result<()> {
    db::transaction(async |_| {
        db::query!("SELECT pg_advisory_xact_lock(hashtext({session_id}))")
            .statement()
            .await?;
        let done: Option<i64> = db::table("brain_record")
            .filter(col("session_id").eq(session_id))
            .max("through")
            .await?;
        let mut rows = Vec::new();
        loop {
            let after = rows
                .last()
                .map_or(done.unwrap_or(0), |r: &SessionUpdateRow| r.seq as i64);
            let page = session_updates::page(session_id, after, PAGE).await?;
            let full = page.len() as u32 == PAGE;
            rows.extend(page);
            if !full {
                break;
            }
        }
        for piece in pieces(&rows) {
            db::table("brain_record")
                .insert(db::values! {
                    session_id: session_id,
                    seq: piece.seq as i64,
                    through: piece.through as i64,
                    at: piece.at,
                    origin: piece.origin.as_str(),
                    body: piece.body,
                })
                .await?;
        }
        Ok(())
    })
    .await
}

#[derive(db::FromRow)]
struct Behind {
    session_id: String,
}

/// Indexes every session with a finished turn the record doesn't hold yet: the ones from before
/// the record existed, and any whose indexing failed.
// ponytail: reads every turn end in `session_updates` each time. Keep a cursor on `sessions` if
// this ever shows up in a profile.
pub async fn catch_up() -> laravel::Result<()> {
    let behind = db::query!(
        "SELECT u.session_id FROM session_updates u
         WHERE u.kind = 'turn_end' OR (u.kind = 'state' AND u.data->>'state' IN ('ended', 'failed'))
         GROUP BY u.session_id
         HAVING max(u.seq) > COALESCE((SELECT max(r.through) FROM brain_record r WHERE r.session_id = u.session_id), 0)"
    )
    .select_as::<Behind>()
    .await?;
    for session in behind {
        index(&session.session_id).await?;
    }
    Ok(())
}

/// The rows of `rows` up to the last turn that finished, as pieces. The last piece reaches to
/// that turn's end, so the next indexing starts after it.
fn pieces(rows: &[SessionUpdateRow]) -> Vec<Piece> {
    let Some(end) = rows.iter().rposition(|row| ends_turn(&row.update)) else {
        return Vec::new();
    };
    let mut pieces: Vec<Piece> = Vec::new();
    // The agent message being streamed, and each tool call by its id: where they are in `pieces`.
    let mut message = None;
    let mut calls: HashMap<&str, usize> = HashMap::new();
    for row in &rows[..end] {
        let piece = |origin, body: &str| Piece {
            seq: row.seq,
            through: row.seq,
            at: row.at,
            origin,
            body: body.to_owned(),
        };
        match &row.update {
            Update::User { text, .. } => {
                message = None;
                pieces.push(piece(RecordOrigin::Typed, text));
            }
            Update::Acp(acp) => match acp["sessionUpdate"].as_str() {
                Some("agent_message_chunk") => {
                    let Some(text) = acp["content"]["text"].as_str() else {
                        continue;
                    };
                    match message {
                        Some(at) => {
                            let said: &mut Piece = &mut pieces[at];
                            said.body.push_str(text);
                            said.through = row.seq;
                        }
                        None => {
                            message = Some(pieces.len());
                            pieces.push(piece(RecordOrigin::Agent, text));
                        }
                    }
                }
                Some("tool_call") => {
                    message = None;
                    if let Some(id) = acp["toolCallId"].as_str() {
                        calls.insert(id, pieces.len());
                    }
                    let origin = match acp["kind"].as_str() {
                        Some("read") => RecordOrigin::File,
                        Some("fetch") => RecordOrigin::Fetched,
                        _ => RecordOrigin::Tool,
                    };
                    let mut call = piece(origin, acp["title"].as_str().unwrap_or_default());
                    answered(&mut call, acp);
                    pieces.push(call);
                }
                Some("tool_call_update") => {
                    let at = acp["toolCallId"].as_str().and_then(|id| calls.get(id));
                    if let Some(call) = at.map(|at| &mut pieces[*at]) {
                        // Its own update may name it better ("Read File", then "Read README.md"),
                        // until it has an answer.
                        if let Some(title) = acp["title"].as_str().filter(|t| !t.trim().is_empty())
                            && !call.body.contains('\n')
                        {
                            title.clone_into(&mut call.body);
                        }
                        answered(call, acp);
                    }
                }
                _ => {}
            },
            _ => {}
        }
    }
    pieces.retain_mut(|piece| {
        piece.body = piece.body.trim().chars().take(BODY).collect();
        !piece.body.is_empty()
    });
    if let Some(last) = pieces.last_mut() {
        last.through = rows[end].seq;
    }
    pieces
}

/// Adds the start of what the tool answered (the text of a `tool_call` or its update) to `call`,
/// once.
fn answered(call: &mut Piece, acp: &Value) {
    if call.body.contains('\n') {
        return;
    }
    let text: String = (acp["content"].as_array().into_iter().flatten())
        .filter_map(|part| part["content"]["text"].as_str())
        .collect::<Vec<_>>()
        .join("\n");
    let text: String = text.trim().chars().take(ANSWER).collect();
    if !text.is_empty() {
        call.body.push('\n');
        call.body.push_str(&text);
    }
}

#[derive(db::FromRow)]
struct Hit {
    session_id: String,
    session_title: String,
    project_id: String,
    seq: i64,
    at: Timestamp,
    origin: String,
    snippet: String,
}

/// What was said in AI Sessions that matches `q` (read as a web search), best first: the
/// person's own words over the agent's over tool calls, then the newest. In one project with
/// `project`. Deleted sessions are left out.
pub async fn search(
    q: &str,
    project: Option<&str>,
    limit: u64,
) -> laravel::Result<Vec<api::RecordHit>> {
    let limit = i64::try_from(limit).unwrap_or(100);
    let options = format!("StartSel={START},StopSel={STOP}");
    // The tsquery is written inline (not in a CTE) so the planner matches it to the GIN index.
    let hits = db::query!(
        "WITH best AS (
           SELECT r.session_id, s.title AS session_title, s.project_id, r.seq, r.at, r.origin, r.body,
                  ts_rank(r.search, websearch_to_tsquery('english', {q})) AS score
           FROM brain_record r JOIN sessions s ON s.id = r.session_id
           WHERE r.search @@ websearch_to_tsquery('english', {q})
             AND s.deleted_at IS NULL
             AND ({project}::text IS NULL OR s.project_id = {project})
           ORDER BY score DESC, r.at DESC
           LIMIT {limit})
         SELECT session_id, session_title, project_id, seq, at, origin,
                ts_headline('english', body, websearch_to_tsquery('english', {q}), {options}) AS snippet
         FROM best ORDER BY score DESC, at DESC"
    )
    .select_as::<Hit>()
    .await?;
    Ok(hits
        .into_iter()
        .filter_map(|hit| {
            let (snippet, ranges) = marked(&hit.snippet);
            Some(api::RecordHit {
                session_id: hit.session_id.into(),
                session_title: hit.session_title,
                project_id: hit.project_id.into(),
                seq: hit.seq.max(0) as u64,
                at: hit.at,
                origin: serde_json::from_value(Value::String(hit.origin)).ok()?,
                snippet,
                ranges,
            })
        })
        .collect())
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use serde_json::json;

    use super::*;

    fn rows(updates: Value) -> Vec<SessionUpdateRow> {
        let updates = updates.as_array().cloned().unwrap_or_default();
        (updates.into_iter().zip(1..))
            .map(|(mut row, seq)| {
                row["seq"] = json!(seq);
                row["at"] = json!("2026-12-05T10:00:00Z");
                serde_json::from_value(row).unwrap()
            })
            .collect()
    }

    fn acp(data: Value) -> Value {
        json!({ "kind": "acp", "data": data })
    }

    #[test]
    fn a_finished_turn_becomes_a_row_per_message() {
        let chunk = |text: &str| {
            acp(
                json!({ "sessionUpdate": "agent_message_chunk", "content": { "type": "text", "text": text } }),
            )
        };
        let rows = rows(json!([
            { "kind": "user", "data": { "text": "Use pnpm here, never npm" } },
            chunk("Switching to pn"),
            chunk("pm now."),
            acp(json!({ "sessionUpdate": "tool_call", "toolCallId": "t1", "kind": "execute", "title": "Terminal" })),
            acp(json!({ "sessionUpdate": "tool_call_update", "toolCallId": "t1", "title": "pnpm install" })),
            acp(json!({ "sessionUpdate": "tool_call", "toolCallId": "t2", "kind": "read", "title": "Read package.json" })),
            acp(json!({ "sessionUpdate": "tool_call_update", "toolCallId": "t1", "status": "completed", "content": [{ "type": "content", "content": { "type": "text", "text": "Done in 4.1s" } }] })),
            chunk("Installed."),
            { "kind": "turn_end", "data": { "stop_reason": "end_turn" } },
            { "kind": "user", "data": { "text": "A turn that hasn't finished" } },
        ]));
        let pieces = pieces(&rows);
        let said: Vec<(u64, u64, RecordOrigin, &str)> = (pieces.iter())
            .map(|p| (p.seq, p.through, p.origin, p.body.as_str()))
            .collect();
        assert_eq!(
            said,
            [
                (1, 1, RecordOrigin::Typed, "Use pnpm here, never npm"),
                (2, 3, RecordOrigin::Agent, "Switching to pnpm now."),
                (4, 4, RecordOrigin::Tool, "pnpm install\nDone in 4.1s"),
                (6, 6, RecordOrigin::File, "Read package.json"),
                (8, 9, RecordOrigin::Agent, "Installed."),
            ]
        );
    }

    #[test]
    fn nothing_is_indexed_before_a_turn_ends() {
        let rows = rows(json!([{ "kind": "user", "data": { "text": "Fix the login" } }]));
        assert_eq!(pieces(&rows), []);
    }
}
