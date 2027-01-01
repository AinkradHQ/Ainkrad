//! The record: every finished turn of an AI Session as rows to search, one a message. A prompt
//! the person typed, a message of the agent (its streamed chunks joined) and each tool call (its
//! title and the start of what it answered) are a row each, read out of `session_updates`, which
//! stays the truth: the rows here can always be made again from it. The parts of a prompt the app
//! marked as pasted ([`pasted`]) are a row of their own, apart from what the person wrote.
//!
//! With the local model ([`meaning`]), what the person typed and what the agent said also get a
//! vector, so a search finds them by what they mean; and a typed row that says again what an
//! earlier session's did is marked, which is how the Brain will show that it helps: fewer of
//! those a week.

use std::collections::HashMap;

use ainkrad_protocol::api::{self, RecordOrigin, SessionState, SessionUpdateRow, Update};
use laravel::db;
use laravel::time::Timestamp;
use laravel::time::civil::Date;
use serde_json::Value;
use tokio::sync::Mutex;

use super::meaning::{self, literal};
use super::{prompts, recheck};
use crate::session_updates::{self, PAGE};

/// The most characters of a row that are kept (its migration: a tsvector holds 1 MB).
const BODY: usize = 100_000;
/// How much of a tool call's answer is kept: its first lines say what came back.
const ANSWER: usize = 400;
/// How much of a row the model is given, in characters: about what it reads (`meaning::TOKENS`).
const READ: usize = 1000;
/// Rows given their vector at a time.
const BATCH: i64 = 16;
/// How close (cosine distance) a typed row must be to an earlier session's to say the same again.
/// Two messages are nearer than a search and a message (`search::FAR`): on the same turns,
/// rewordings of one instruction were within this, different instructions beyond.
pub(super) const SAME: f64 = 0.07;
/// The fewest words of a typed row that can repeat another: "yes" and "go ahead" repeat nothing.
pub(super) const WORDS: usize = 5;
/// One pass at a time gives rows their vectors, so two never do the same rows.
static READING: Mutex<()> = Mutex::const_new(());

/// A row of the record before it is stored.
#[derive(Debug, PartialEq)]
struct Piece {
    seq: u64,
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

/// Indexes the session's turns that finished since the last time, and marks the memories about
/// the files they changed ([`recheck::stale`]). Safe to call twice at once.
pub async fn index(session_id: &str) -> laravel::Result<()> {
    db::transaction(async |_| {
        db::query!("SELECT pg_advisory_xact_lock(hashtext('brain:' || {session_id}))")
            .statement()
            .await?;
        let done = db::query!("SELECT recorded_through FROM sessions WHERE id = {session_id}")
            .scalar::<i64>()
            .await?
            .unwrap_or(0);
        // Until a page is empty: `page` leaves out rows it can't read, so a short page isn't the end.
        let mut rows: Vec<SessionUpdateRow> = Vec::new();
        loop {
            let after = rows.last().map_or(done, |row| row.seq as i64);
            let page = session_updates::page(session_id, after, PAGE).await?;
            if page.is_empty() {
                break;
            }
            rows.extend(page);
        }
        let Some(end) = finished(&rows) else {
            return Ok(());
        };
        for piece in pieces(&rows[..end], &prompts::marks(session_id).await?) {
            db::table("brain_record")
                .insert(db::values! {
                    session_id: session_id,
                    seq: piece.seq as i64,
                    at: piece.at,
                    origin: piece.origin.as_str(),
                    body: piece.body,
                })
                .await?;
        }
        recheck::stale(session_id, &rows[..end]).await?;
        // Also when the turn left no rows (a session that ended, or failed before it said
        // anything), so it isn't read again.
        let through = rows[end].seq as i64;
        db::query!("UPDATE sessions SET recorded_through = {through} WHERE id = {session_id}")
            .update()
            .await?;
        Ok(())
    })
    .await
}

#[derive(db::FromRow)]
struct Behind {
    session_id: String,
}

/// Indexes every session with a finished turn the record doesn't hold yet (the ones from before
/// the record existed, and any whose indexing failed), then starts the model if it isn't ready
/// and gives the rows that wait for it their vectors. Last, the typed ones among them are looked
/// at for lessons to propose ([`super::suggest`]).
// ponytail: finds the sessions behind by reading every turn end in `session_updates`. Keep each
// session's last turn end on its row too if this ever shows up in a profile.
pub async fn catch_up() -> laravel::Result<()> {
    let behind = db::query!(
        "SELECT u.session_id FROM session_updates u
         JOIN sessions s ON s.id = u.session_id
         WHERE u.kind = 'turn_end' OR (u.kind = 'state' AND u.data->>'state' IN ('ended', 'failed'))
         GROUP BY u.session_id, s.recorded_through
         HAVING max(u.seq) > s.recorded_through"
    )
    .select_as::<Behind>()
    .await?;
    for session in behind {
        // One session that can't be read doesn't keep the others, or the model, waiting.
        if let Err(error) = index(&session.session_id).await {
            tracing::warn!(session = %session.session_id, %error, "a session's turns couldn't be added to the Brain's record");
        }
    }
    meaning::start().await?;
    read().await?;
    super::suggest::pass().await
}

/// Where in `rows` the last turn that finished ends: what is before it is ready to index.
fn finished(rows: &[SessionUpdateRow]) -> Option<usize> {
    rows.iter().rposition(|row| ends_turn(&row.update))
}

/// The rows of finished turns as pieces. A prompt with `marks` is two pieces: what was typed,
/// then what was pasted.
fn pieces(rows: &[SessionUpdateRow], marks: &prompts::Marks) -> Vec<Piece> {
    let mut pieces: Vec<Piece> = Vec::new();
    // The agent message being streamed, and each tool call by its id: where they are in `pieces`.
    let mut message = None;
    let mut calls: HashMap<&str, usize> = HashMap::new();
    for row in rows {
        let piece = |origin, body: &str| Piece {
            seq: row.seq,
            at: row.at,
            origin,
            body: body.to_owned(),
        };
        match &row.update {
            Update::User { text, .. } => {
                message = None;
                let (typed, pasted) = prompts::split(text, marks);
                pieces.push(piece(RecordOrigin::Typed, &typed));
                pieces.push(piece(RecordOrigin::Pasted, &pasted));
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
    pieces
}

/// The record's own search tool (the runner's `record_search`), as the name a call's title starts
/// with ends (`mcp__ainkrad__record_search`). What it answers are rows of the record already:
/// kept, every search would find the results of the searches before it.
const OWN_SEARCH: &str = "record_search";

/// Adds the start of what the tool answered (the text of a `tool_call` or its update) to `call`,
/// once.
fn answered(call: &mut Piece, acp: &Value) {
    let own = (call.body.split_whitespace().next()).is_some_and(|name| name.ends_with(OWN_SEARCH));
    if call.body.contains('\n') || own {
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

/// A row waiting for its vector.
#[derive(db::FromRow)]
struct Unread {
    session_id: String,
    seq: i64,
    at: Timestamp,
    origin: String,
    body: String,
}

/// Gives every typed and agent row without a vector of the loaded model one, oldest first, and
/// marks the typed rows that say again what an earlier session's said. Pasted text and tool calls
/// are found by their words only. Does nothing until the model is ready ([`meaning::start`]).
pub async fn read() -> laravel::Result<()> {
    let Some(model) = meaning::ready().await? else {
        return Ok(());
    };
    let _one = READING.lock().await;
    let name = model.name;
    // ponytail: a row the model can't read would stop the ones after it (none seen: any text
    // gets a vector). Skip and mark such a row if one ever shows up.
    loop {
        let rows = db::query!(
            "SELECT r.session_id, r.seq, r.at, r.origin, r.body
             FROM brain_record r LEFT JOIN brain_meaning m USING (session_id, seq, origin)
             WHERE r.origin IN ('typed', 'agent') AND m.model IS DISTINCT FROM {name}
             ORDER BY r.at, r.session_id, r.seq LIMIT {BATCH}"
        )
        .select_as::<Unread>()
        .await?;
        if rows.is_empty() {
            return Ok(());
        }
        let texts = (rows.iter())
            .map(|row| row.body.chars().take(READ).collect())
            .collect();
        for (row, vector) in rows.iter().zip(model.passages(texts).await?) {
            let (session_id, seq, origin, at) = (&row.session_id, row.seq, &row.origin, row.at);
            let vector = literal(&vector);
            // ponytail: an exact scan of every typed row for each new one, like the search. Give
            // `brain_meaning.embedding` an HNSW index once the record is large enough for this to show.
            if row.origin == "typed" && row.body.split_whitespace().count() >= WORDS {
                db::query!(
                    "UPDATE brain_record r SET (repeats_session_id, repeats_seq) = (
                       SELECT m.session_id, m.seq
                       FROM brain_meaning m JOIN brain_record e USING (session_id, seq, origin)
                            JOIN sessions s ON s.id = m.session_id
                       WHERE m.origin = 'typed' AND m.model = {name} AND m.session_id <> {session_id}
                         AND e.at <= {at} AND s.deleted_at IS NULL
                         AND m.embedding <=> {vector}::halfvec <= {SAME}
                       ORDER BY m.embedding <=> {vector}::halfvec LIMIT 1)
                     WHERE r.session_id = {session_id} AND r.seq = {seq} AND r.origin = 'typed'"
                )
                .update()
                .await?;
            }
            // The vector last: a row that has one is looked at for a suggestion at once
            // (`suggest::pass`), and by then whether it repeats must be known.
            db::query!(
                "INSERT INTO brain_meaning (session_id, seq, origin, model, embedding)
                 VALUES ({session_id}, {seq}, {origin}, {name}, {vector}::halfvec)
                 ON CONFLICT (session_id, seq, origin) DO UPDATE SET model = EXCLUDED.model, embedding = EXCLUDED.embedding"
            )
            .statement()
            .await?;
        }
    }
}

#[derive(db::FromRow)]
struct Week {
    week: Date,
    typed: i64,
    repeated: i64,
}

/// How much the record holds, whether it is searched by meaning, and how often the person said
/// the same again in each of the last `weeks` weeks (Monday to Sunday, UTC), newest first.
pub async fn status(weeks: u32) -> laravel::Result<api::BrainStatus> {
    let model = meaning::ready().await?.map(|model| model.name);
    let messages = db::query!(
        "SELECT count(*) FROM brain_record r JOIN sessions s ON s.id = r.session_id WHERE s.deleted_at IS NULL"
    )
    .scalar::<i64>()
    .await?;
    let embedded = match model {
        Some(model) => {
            db::query!(
                "SELECT count(*) FROM brain_meaning m JOIN sessions s ON s.id = m.session_id
                 WHERE m.model = {model} AND s.deleted_at IS NULL"
            )
            .scalar::<i64>()
            .await?
        }
        None => None,
    };
    let weeks = i32::try_from(weeks).unwrap_or(i32::MAX);
    let weeks = db::query!(
        "SELECT date_trunc('week', r.at AT TIME ZONE 'UTC')::date AS week,
                count(*) AS typed, count(r.repeats_seq) AS repeated
         FROM brain_record r JOIN sessions s ON s.id = r.session_id
         WHERE r.origin = 'typed' AND s.deleted_at IS NULL
           AND r.at >= date_trunc('week', now() AT TIME ZONE 'UTC') AT TIME ZONE 'UTC' - make_interval(weeks => {weeks} - 1)
         GROUP BY 1 ORDER BY 1 DESC"
    )
    .select_as::<Week>()
    .await?;
    let count = |n: i64| u64::try_from(n).unwrap_or(0);
    Ok(api::BrainStatus {
        messages: count(messages.unwrap_or(0)),
        embedded: count(embedded.unwrap_or(0)),
        model: model.map(str::to_owned),
        weeks: weeks
            .into_iter()
            .map(|week| api::RecordWeek {
                week: week.week,
                typed: count(week.typed),
                repeated: count(week.repeated),
            })
            .collect(),
    })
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

    /// The pieces of the turns of `rows` that finished.
    fn indexed(rows: &[SessionUpdateRow], marks: &prompts::Marks) -> Vec<Piece> {
        finished(rows).map_or_else(Vec::new, |end| pieces(&rows[..end], marks))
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
        let pieces = indexed(&rows, &prompts::Marks::new());
        let said: Vec<(u64, RecordOrigin, &str)> = (pieces.iter())
            .map(|p| (p.seq, p.origin, p.body.as_str()))
            .collect();
        assert_eq!(
            said,
            [
                (1, RecordOrigin::Typed, "Use pnpm here, never npm"),
                (2, RecordOrigin::Agent, "Switching to pnpm now."),
                (4, RecordOrigin::Tool, "pnpm install\nDone in 4.1s"),
                (6, RecordOrigin::File, "Read package.json"),
                (8, RecordOrigin::Agent, "Installed."),
            ]
        );
    }

    #[test]
    fn a_prompt_keeps_what_was_pasted_apart_from_what_was_typed() {
        let text = "Fix this:\nerror: no such file\nand rerun the tests";
        let rows = rows(json!([
            { "kind": "user", "data": { "text": text } },
            { "kind": "user", "data": { "text": "Only pasted" } },
            { "kind": "turn_end", "data": { "stop_reason": "end_turn" } },
        ]));
        // Out of range and backwards ranges mark nothing.
        let marks = prompts::Marks::from([
            (prompts::hash(text), vec![[10, 29], [500, 900], [4, 2]]),
            (prompts::hash("Only pasted"), vec![[0, 11]]),
        ]);
        let pieces = indexed(&rows, &marks);
        let said: Vec<(u64, RecordOrigin, &str)> = (pieces.iter())
            .map(|p| (p.seq, p.origin, p.body.as_str()))
            .collect();
        assert_eq!(
            said,
            [
                (1, RecordOrigin::Typed, "Fix this:\n\n\nand rerun the tests"),
                (1, RecordOrigin::Pasted, "error: no such file"),
                (2, RecordOrigin::Pasted, "Only pasted"),
            ]
        );
    }

    #[test]
    fn what_the_record_s_own_search_answered_is_not_kept() {
        let found = json!([{ "type": "content", "content": { "type": "text", "text": "Use pnpm here, never npm" } }]);
        let searched = rows(json!([
            acp(json!({ "sessionUpdate": "tool_call", "toolCallId": "t1", "title": "mcp__ainkrad__record_search", "content": found })),
            acp(json!({ "sessionUpdate": "tool_call_update", "toolCallId": "t1", "status": "completed", "content": found })),
            { "kind": "turn_end", "data": { "stop_reason": "end_turn" } },
        ]));
        let pieces = indexed(&searched, &prompts::Marks::new());
        assert_eq!(pieces.len(), 1);
        assert_eq!(pieces[0].body, "mcp__ainkrad__record_search");

        // A command that only names it is a call like any other.
        let named = rows(json!([
            acp(json!({ "sessionUpdate": "tool_call", "toolCallId": "t1", "title": "grep -rn record_search apps", "content": found })),
            { "kind": "turn_end", "data": { "stop_reason": "end_turn" } },
        ]));
        let pieces = indexed(&named, &prompts::Marks::new());
        assert!(pieces[0].body.ends_with("Use pnpm here, never npm"));
    }

    #[test]
    fn nothing_is_indexed_before_a_turn_ends() {
        let rows = rows(json!([{ "kind": "user", "data": { "text": "Fix the login" } }]));
        assert_eq!(finished(&rows), None);
    }
}
