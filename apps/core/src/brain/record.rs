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
use laravel::db::{self, col};
use laravel::time::Timestamp;
use laravel::time::civil::Date;
use serde_json::Value;
use sha2::{Digest, Sha256};
use tokio::sync::Mutex;

use super::meaning::{self, literal};
use crate::lore::search::{START, STOP, marked};
use crate::session_updates::{self, PAGE};

/// The most characters of a row that are kept (its migration: a tsvector holds 1 MB).
const BODY: usize = 100_000;
/// How much of a tool call's answer is kept: its first lines say what came back.
const ANSWER: usize = 400;
/// How much of a row the model is given, in characters: about what it reads (`meaning::TOKENS`).
const READ: usize = 1000;
/// Rows given their vector at a time.
const BATCH: i64 = 16;
/// The best matches kept from each side, by words and by meaning, before the two are mixed.
const POOL: i64 = 50;
/// How far (cosine distance) a row may be from a search and still match by meaning. Measured on
/// the owner's own turns with e5-small (2026-12-29): half of all unrelated pairs were 0.19 apart
/// and 99 in 100 were beyond this, while a text and its own rewording were within 0.08.
const FAR: f64 = 0.11;
/// How close a typed row must be to an earlier session's to say the same again. Same measure:
/// rewordings of one instruction were within this, different instructions beyond.
const SAME: f64 = 0.07;
/// The fewest words of a typed row that can repeat another: "yes" and "go ahead" repeat nothing.
const WORDS: usize = 5;
/// One pass at a time gives rows their vectors, so two never do the same rows.
static READING: Mutex<()> = Mutex::const_new(());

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

/// The pasted parts of prompts, by the prompt's hash: `[start, end)` in characters.
type Marks = HashMap<String, Vec<[u64; 2]>>;

fn hash(text: &str) -> String {
    hex::encode(Sha256::digest(text.as_bytes()))
}

/// Remembers which parts of a prompt on its way to `session_id` were pasted, as the app marked
/// them, until its turn is indexed. A machine sends the prompt back word for word, so Core keeps
/// the marks itself, by the prompt's hash, and a machine needs to know nothing of them.
pub async fn pasted(session_id: &str, text: &str, ranges: &[Vec<u64>]) -> laravel::Result<()> {
    // Anything that isn't a `[start, end)` pair marks nothing.
    let ranges: Vec<[u64; 2]> = (ranges.iter())
        .filter_map(|range| range.as_slice().try_into().ok())
        .collect();
    if ranges.is_empty() {
        return Ok(());
    }
    let (hash, ranges) = (hash(text), serde_json::json!(ranges).to_string());
    db::query!(
        "INSERT INTO brain_pasted (session_id, hash, ranges) VALUES ({session_id}, {hash}, {ranges}::jsonb)
         ON CONFLICT (session_id, hash) DO UPDATE SET ranges = EXCLUDED.ranges"
    )
    .statement()
    .await?;
    Ok(())
}

#[derive(db::FromRow)]
struct Mark {
    hash: String,
    ranges: String,
}

/// `text` as what was typed and what was pasted, each part's pieces joined by a line break.
fn split(text: &str, pasted: &[[u64; 2]]) -> (String, String) {
    let within =
        |at: usize| (pasted.iter()).any(|[start, end]| (*start..*end).contains(&(at as u64)));
    let (mut typed, mut said) = (String::new(), String::new());
    let mut last = None;
    for (at, c) in text.chars().enumerate() {
        let pasted = within(at);
        let part = if pasted { &mut said } else { &mut typed };
        // Where the other part was cut out, this part's pieces don't run into one another.
        if last == Some(!pasted) && !part.is_empty() {
            part.push('\n');
        }
        part.push(c);
        last = Some(pasted);
    }
    (typed, said)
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
        let marks: Marks = db::query!(
            "SELECT hash, ranges::text AS ranges FROM brain_pasted WHERE session_id = {session_id}"
        )
        .select_as::<Mark>()
        .await?
        .into_iter()
        .filter_map(|mark| Some((mark.hash, serde_json::from_str(&mark.ranges).ok()?)))
        .collect();
        for piece in pieces(&rows, &marks) {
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

/// Indexes every session with a finished turn the record doesn't hold yet (the ones from before
/// the record existed, and any whose indexing failed), then starts the model if it isn't ready
/// and gives the rows that wait for it their vectors.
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
    meaning::start().await?;
    read().await
}

/// The rows of `rows` up to the last turn that finished, as pieces. The last piece reaches to
/// that turn's end, so the next indexing starts after it. A prompt with `marks` is two pieces:
/// what was typed, then what was pasted.
fn pieces(rows: &[SessionUpdateRow], marks: &Marks) -> Vec<Piece> {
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
                let none = Vec::new();
                let (typed, pasted) = split(text, marks.get(&hash(text)).unwrap_or(&none));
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
    loop {
        let rows = db::query!(
            "SELECT session_id, seq, at, origin, body FROM brain_record
             WHERE origin IN ('typed', 'agent') AND model IS DISTINCT FROM {name}
             ORDER BY at, session_id, seq LIMIT {BATCH}"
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
            db::query!(
                "UPDATE brain_record
                 SET embedding = {vector}::halfvec, model = {name}, repeats_session_id = NULL, repeats_seq = NULL
                 WHERE session_id = {session_id} AND seq = {seq} AND origin = {origin}"
            )
            .update()
            .await?;
            if row.origin == "typed" && row.body.split_whitespace().count() >= WORDS {
                db::query!(
                    "UPDATE brain_record r SET repeats_session_id = e.session_id, repeats_seq = e.seq
                     FROM (SELECT e.session_id, e.seq
                           FROM brain_record e JOIN sessions s ON s.id = e.session_id
                           WHERE e.origin = 'typed' AND e.model = {name} AND e.session_id <> {session_id}
                             AND e.at <= {at} AND s.deleted_at IS NULL
                             AND e.embedding <=> {vector}::halfvec <= {SAME}
                           ORDER BY e.embedding <=> {vector}::halfvec LIMIT 1) e
                     WHERE r.session_id = {session_id} AND r.seq = {seq} AND r.origin = 'typed'"
                )
                .update()
                .await?;
            }
        }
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

/// What was said in AI Sessions that matches `q`, best first. By words `q` is read as a web
/// search, the person's own words over the agent's over tool calls, then the newest. With the
/// model, rows that mean what `q` says match too, and the two lists are mixed by place
/// (reciprocal rank fusion): a row both find comes first. In one project with `project`.
/// Deleted sessions are left out.
pub async fn search(
    q: &str,
    project: Option<&str>,
    limit: u64,
) -> laravel::Result<Vec<api::RecordHit>> {
    let limit = i64::try_from(limit).unwrap_or(100);
    let options = format!("StartSel={START},StopSel={STOP}");
    // In both, the tsquery is written inline (not in a CTE) so the planner matches it to the GIN
    // index. The vector side reads every row of the model: exact, and fast enough without an
    // index (0.3 s over 300 000 rows, the 2026-12-29 spike).
    let hits = match meaning::ready().await? {
        Some(model) => {
            let (name, vector) = (model.name, literal(&model.query(q).await?));
            db::query!(
                "WITH words AS (
                   SELECT r.session_id, r.seq, r.origin,
                          row_number() OVER (ORDER BY ts_rank(r.search, websearch_to_tsquery('english', {q})) DESC, r.at DESC) AS place
                   FROM brain_record r JOIN sessions s ON s.id = r.session_id
                   WHERE r.search @@ websearch_to_tsquery('english', {q})
                     AND s.deleted_at IS NULL
                     AND ({project}::text IS NULL OR s.project_id = {project})
                   ORDER BY place LIMIT {POOL}),
                 meant AS (
                   SELECT r.session_id, r.seq, r.origin,
                          row_number() OVER (ORDER BY r.embedding <=> {vector}::halfvec, r.at DESC) AS place
                   FROM brain_record r JOIN sessions s ON s.id = r.session_id
                   WHERE r.model = {name} AND r.embedding <=> {vector}::halfvec <= {FAR}
                     AND s.deleted_at IS NULL
                     AND ({project}::text IS NULL OR s.project_id = {project})
                   ORDER BY place LIMIT {POOL}),
                 best AS (
                   SELECT session_id, seq, origin, sum(1.0 / (60 + place)) AS score
                   FROM (SELECT * FROM words UNION ALL SELECT * FROM meant) found
                   GROUP BY session_id, seq, origin)
                 SELECT r.session_id, s.title AS session_title, s.project_id, r.seq, r.at, r.origin,
                        ts_headline('english', r.body, websearch_to_tsquery('english', {q}), {options}) AS snippet
                 FROM best JOIN brain_record r USING (session_id, seq, origin) JOIN sessions s ON s.id = r.session_id
                 ORDER BY best.score DESC, r.at DESC LIMIT {limit}"
            )
            .select_as::<Hit>()
            .await?
        }
        None => {
            db::query!(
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
            .await?
        }
    };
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

#[derive(db::FromRow)]
struct Size {
    messages: i64,
    embedded: i64,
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
    let size = db::query!(
        "SELECT count(*) AS messages, count(*) FILTER (WHERE r.model = {model}) AS embedded
         FROM brain_record r JOIN sessions s ON s.id = r.session_id WHERE s.deleted_at IS NULL"
    )
    .select_as::<Size>()
    .await?;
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
        messages: size.first().map_or(0, |size| count(size.messages)),
        embedded: size.first().map_or(0, |size| count(size.embedded)),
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
        let pieces = pieces(&rows, &Marks::new());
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
    fn a_prompt_keeps_what_was_pasted_apart_from_what_was_typed() {
        let text = "Fix this:\nerror: no such file\nand rerun the tests";
        let rows = rows(json!([
            { "kind": "user", "data": { "text": text } },
            { "kind": "user", "data": { "text": "Only pasted" } },
            { "kind": "turn_end", "data": { "stop_reason": "end_turn" } },
        ]));
        // Out of range and backwards ranges mark nothing.
        let marks = Marks::from([
            (hash(text), vec![[10, 29], [500, 900], [4, 2]]),
            (hash("Only pasted"), vec![[0, 11]]),
        ]);
        let pieces = pieces(&rows, &marks);
        let said: Vec<(u64, u64, RecordOrigin, &str)> = (pieces.iter())
            .map(|p| (p.seq, p.through, p.origin, p.body.as_str()))
            .collect();
        assert_eq!(
            said,
            [
                (
                    1,
                    1,
                    RecordOrigin::Typed,
                    "Fix this:\n\n\nand rerun the tests"
                ),
                (1, 1, RecordOrigin::Pasted, "error: no such file"),
                (2, 3, RecordOrigin::Pasted, "Only pasted"),
            ]
        );
    }

    #[test]
    fn nothing_is_indexed_before_a_turn_ends() {
        let rows = rows(json!([{ "kind": "user", "data": { "text": "Fix the login" } }]));
        assert_eq!(pieces(&rows, &Marks::new()), []);
    }
}
