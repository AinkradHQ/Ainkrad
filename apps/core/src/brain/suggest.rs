//! Suggestions: lessons the Brain proposes to keep. A typed row of the record is looked at once
//! it has a vector, and only when something says it may last: the person said the same in an
//! earlier session, asked for it to be remembered, or corrected the agent. If it reads as lasting
//! ([`lasting`]) the writer ([`writer`]) turns it into a sentence, and the `brain.keep` decision
//! puts that to the person (`crate::decisions::keep`). Nothing is saved before they keep it.
//! What they skipped, deleted or already keep is not proposed again.

use ainkrad_protocol::api::{self, MemoryKind, MemoryVia, SuggestionSignal, SuggestionState};
use ainkrad_protocol::ids::SuggestionId;
use laravel::db;
use laravel::time::Timestamp;
use tokio::sync::Mutex;

use super::memories::{self, Draft, Edit};
use super::record::{SAME, WORDS};
use super::writer::{self, Written};
use super::{lasting, meaning};
use crate::decisions::keep::{self, Facts};
use crate::decisions::{self, Made, trust};
use crate::event_log;
use crate::models::{Ask, Decision, Level};

/// Typed rows looked at in one read.
const BATCH: i64 = 20;
/// A row older than this many days is left alone: without a writer set, rows wait, but not forever.
const DAYS: i64 = 7;
/// A suggestion nobody answered in this many days is taken back. The lesson may be proposed
/// again when it is said again.
const WAITS: i64 = 14;
/// An ended suggestion stays listed for this many days, and at most this many are listed: what
/// the apps show of the decision record reaches about as far.
const SHOWN: i64 = 30;
const MOST: i64 = 200;
/// The most notes of a place the writer is given to compare with.
// ponytail: memories beyond these are compared only by the turns they were saved from. Give
// memories their own vectors and send the nearest once a place holds more.
const NOTES: usize = 80;
/// Words that ask for something to be kept, anywhere in a turn.
// ponytail: English cues, like "remember: …" itself. They only choose which turns are looked at;
// the writer decides, and what it misses comes back as a repeat.
const REMEMBER: [&str; 7] = [
    "remember",
    "from now on",
    "don't forget",
    "do not forget",
    "keep in mind",
    "in the future",
    "going forward",
];
/// How a turn that corrects the agent starts.
const CORRECTS: [&str; 14] = [
    "no,",
    "no ",
    "don't ",
    "do not ",
    "stop ",
    "never ",
    "i said",
    "i told you",
    "not what i",
    "that's not",
    "that is not",
    "wrong",
    "why did you",
    "you forgot",
];

/// One pass at a time: a second would give the writer the same turns.
static WEIGHING: Mutex<()> = Mutex::const_new(());

/// A typed row to look at.
#[derive(db::FromRow)]
struct Turn {
    session_id: String,
    seq: i64,
    body: String,
    project_id: String,
    repeats: bool,
    /// How much nearer it is to lasting instructions than to ordinary requests.
    lasting: f64,
    /// A turn that says the same, in the same project, waits as a suggestion, or the person
    /// said no to it: skipped it, or deleted its memory. One that is a memory now is not known
    /// here: the writer sees that memory and says whether this says the same or changes it.
    known: bool,
}

#[derive(db::FromRow)]
struct Row {
    id: String,
    created_at: Timestamp,
    kind: String,
    body: String,
    why: Option<String>,
    project_id: Option<String>,
    signal: String,
    state: String,
    session_id: Option<String>,
    session_title: Option<String>,
    seq: Option<i64>,
    replaces: Option<String>,
    replaces_body: Option<String>,
}

#[derive(db::FromRow)]
struct Id {
    id: String,
}

/// Why `turn` may last, if anything says so.
fn signal(turn: &Turn) -> Option<SuggestionSignal> {
    if turn.body.split_whitespace().count() < WORDS {
        return None;
    }
    let said = turn.body.trim().to_lowercase();
    if REMEMBER.iter().any(|cue| said.contains(cue)) {
        Some(SuggestionSignal::Remember)
    } else if turn.repeats {
        Some(SuggestionSignal::Repeat)
    } else {
        (CORRECTS.iter().any(|cue| said.starts_with(cue))).then_some(SuggestionSignal::Correction)
    }
}

/// Looks at the typed rows that got their vector since the last time, and takes back what
/// waited too long. Does nothing without the model or a writer. Safe to call after every turn:
/// a second call waits for the first.
pub async fn pass() -> laravel::Result<()> {
    let _one = WEIGHING.lock().await;
    sweep().await?;
    let Some(model) = meaning::ready().await? else {
        return Ok(());
    };
    let name = model.name;
    let directions = lasting::directions(model).await?;
    let (near, far) = (&directions.lasting, &directions.ordinary);
    while writer::ready().await? {
        let turns = db::query!(
            "SELECT r.session_id, r.seq, r.body, s.project_id, r.repeats_session_id IS NOT NULL AS repeats,
                    ((m.embedding <=> {far}::halfvec) - (m.embedding <=> {near}::halfvec))::float8 AS lasting,
                    EXISTS (
                      SELECT 1 FROM brain_meaning k JOIN sessions ks ON ks.id = k.session_id
                      WHERE k.origin = 'typed' AND k.model = {name} AND ks.project_id = s.project_id
                        AND k.embedding <=> m.embedding <= {SAME}
                        AND ((k.session_id, k.seq) IN (SELECT source_session_id, source_seq FROM memories
                                                       WHERE source_session_id IS NOT NULL AND deleted_at IS NOT NULL)
                          OR (k.session_id, k.seq) IN (SELECT session_id, seq FROM brain_suggestions
                                                       WHERE session_id IS NOT NULL AND state IN ('waiting', 'skipped')))
                    ) AS known
             FROM brain_record r JOIN brain_meaning m USING (session_id, seq, origin)
                  JOIN sessions s ON s.id = r.session_id
             WHERE r.origin = 'typed' AND r.weighed_at IS NULL AND m.model = {name} AND s.deleted_at IS NULL
               AND r.at > now() - make_interval(days => {DAYS}::int)
             ORDER BY r.at, r.session_id, r.seq LIMIT {BATCH}"
        )
        .select_as::<Turn>()
        .await?;
        if turns.is_empty() {
            break;
        }
        for turn in turns {
            if !weigh(&turn).await? {
                return Ok(());
            }
        }
    }
    Ok(())
}

/// Looks at one turn. False: the writer can't take it now, so it waits and the pass stops.
async fn weigh(turn: &Turn) -> laravel::Result<bool> {
    let (session, seq) = (&turn.session_id, turn.seq);
    let Some(signal) = signal(turn) else {
        weighed(session, seq).await?;
        return Ok(true);
    };
    let mut facts = Facts {
        signal: signal.as_str().to_owned(),
        lasting: (turn.lasting * 1000.0).round() as i64,
        refused: turn
            .known
            .then(|| "It waits for your answer, or you said no to it before".to_owned()),
    };
    let mut lesson = None;
    let notes = memories::kept(&turn.project_id, NOTES).await?;
    if !turn.known && keep::lasting(&facts.signal, facts.lasting) {
        if !writer::ready().await? {
            return Ok(false);
        }
        let before = db::query!(
            "SELECT body FROM brain_record WHERE session_id = {session} AND origin = 'agent' AND seq < {seq}
             ORDER BY seq DESC LIMIT 1"
        )
        .scalar::<String>()
        .await?
        .unwrap_or_default();
        let bodies: Vec<String> = notes.iter().map(|(_, body)| body.clone()).collect();
        match writer::write(&turn.body, &before, &bodies).await {
            Ok(Written::Lesson(written)) => lesson = Some(written),
            Ok(Written::Known) => facts.refused = Some("A memory says it already".to_owned()),
            Ok(Written::Nothing(why)) => facts.refused = Some(why),
            Err(error) => {
                tracing::warn!(session = %session, %error, "the Brain's writer failed");
                return Ok(false);
            }
        }
    }
    let id = match &lesson {
        Some(lesson) => {
            let id = String::from(SuggestionId::generate());
            let (kind, body, project) = (lesson.kind.as_str(), &lesson.body, &turn.project_id);
            let why = lesson.why.clone().unwrap_or_default();
            let replaces = (lesson.replaces.and_then(|at| notes.get(at)))
                .map(|(id, _)| id.clone())
                .unwrap_or_default();
            let signal = signal.as_str();
            db::query!(
                "INSERT INTO brain_suggestions (id, session_id, seq, project_id, signal, kind, body, why, replaces, state, created_at, updated_at)
                 VALUES ({id}, {session}, {seq}, {project}, {signal}, {kind}, {body}, NULLIF({why}, ''),
                         NULLIF({replaces}, ''), 'waiting', now(), now())"
            )
            .statement()
            .await?;
            Some(id)
        }
        None => None,
    };
    let level = trust::level(&keep::KIND).await;
    let ranking = keep::decide(&facts);
    let waits = decisions::record(Made {
        kind: &keep::KIND,
        subject: id.as_deref(),
        level,
        decider: "rules",
        pick: ranking.chosen.clone(),
        can_wait: true,
        facts: &facts,
        ranking: &ranking,
        before: None,
    })
    .await;
    weighed(session, seq).await?;
    match id {
        Some(id) if waits => changed(&id).await,
        Some(id) if level == Level::Act => kept(&id).await,
        // Watching: nobody is asked, and nothing is saved.
        Some(id) => close(&id, "expired").await,
        None => Ok(()),
    }?;
    Ok(true)
}

/// Marks a typed row as looked at.
async fn weighed(session: &str, seq: i64) -> laravel::Result<()> {
    db::query!(
        "UPDATE brain_record SET weighed_at = now()
         WHERE session_id = {session} AND seq = {seq} AND origin = 'typed'"
    )
    .update()
    .await?;
    Ok(())
}

/// Tells the apps the suggestions changed.
async fn changed(id: &str) -> laravel::Result<()> {
    event_log::append("suggestion.changed", id, serde_json::json!({ "id": id })).await?;
    Ok(())
}

/// Ends the suggestion `id` as `state`: kept, skipped or expired.
async fn close(id: &str, state: &str) -> laravel::Result<()> {
    db::query!("UPDATE brain_suggestions SET state = {state}, updated_at = now() WHERE id = {id}")
        .update()
        .await?;
    changed(id).await
}

/// Takes back the suggestions that waited too long, and closes the decisions about one that no
/// longer waits (expired here, or gone with its project).
async fn sweep() -> laravel::Result<()> {
    let old = db::query!(
        "UPDATE brain_suggestions SET state = 'expired', updated_at = now()
         WHERE state = 'waiting' AND created_at < now() - make_interval(days => {WAITS}::int) RETURNING id"
    )
    .update_returning_all_as::<Id>()
    .await?;
    for old in &old {
        changed(&old.id).await?;
    }
    let kind = keep::KIND.id;
    let orphans = db::query!(
        "SELECT DISTINCT subject AS id FROM decisions
         WHERE kind = {kind} AND open AND asked <> 'spot' AND subject IS NOT NULL
           AND subject NOT IN (SELECT id FROM brain_suggestions WHERE state = 'waiting')"
    )
    .select_as::<Id>()
    .await?;
    for orphan in &orphans {
        decisions::close(&orphan.id).await?;
    }
    Ok(())
}

/// The suggestions that wait for an answer, then those that ended lately, newest first: a
/// decision about one names it by id for as long as the apps show that decision.
pub async fn list() -> laravel::Result<Vec<api::Suggestion>> {
    let rows = db::query!(
        "SELECT g.id, g.created_at, g.kind, g.body, g.why, g.project_id, g.signal, g.state, s.id AS session_id,
                s.title AS session_title, g.seq, g.replaces, m.body AS replaces_body
         FROM brain_suggestions g LEFT JOIN sessions s ON s.id = g.session_id AND s.deleted_at IS NULL
              LEFT JOIN memories m ON m.id = g.replaces AND m.deleted_at IS NULL
         WHERE g.state = 'waiting' OR g.updated_at > now() - make_interval(days => {SHOWN}::int)
         ORDER BY g.state = 'waiting' DESC, g.created_at DESC, g.id LIMIT {MOST}"
    )
    .select_as::<Row>()
    .await?;
    Ok(rows.into_iter().filter_map(shown).collect())
}

fn shown(row: Row) -> Option<api::Suggestion> {
    let source = match (row.session_id, row.seq) {
        (Some(session), Some(seq)) => Some(api::MemorySource {
            session_id: session.into(),
            session_title: row.session_title.unwrap_or_default(),
            seq: seq as u64,
        }),
        _ => None,
    };
    Some(api::Suggestion {
        id: row.id.into(),
        at: row.created_at,
        kind: MemoryKind::named(&row.kind)?,
        body: row.body,
        why: row.why,
        project_id: row.project_id.map(Into::into),
        signal: SuggestionSignal::named(&row.signal)?,
        state: SuggestionState::named(&row.state)?,
        source,
        replaces: row.replaces_body,
    })
}

/// After the person answered `decision`: a suggestion they kept becomes a memory, one they
/// skipped stays skipped. A failure is logged: the answer stands either way.
pub async fn answered(decision: &Decision) {
    let asked = decision.kind == keep::KIND.id && decision.asked.is_some_and(Ask::holds);
    let Some(id) = decision.subject.as_deref().filter(|_| asked) else {
        return;
    };
    let done = match decision.chosen.as_deref() == Some(keep::KEEP) {
        true => kept(id).await,
        false => close(id, "skipped").await,
    };
    if let Err(error) = done {
        tracing::error!(suggestion = id, %error, "couldn't act on the answer to a suggestion");
    }
}

/// Saves the waiting suggestion `id` as a memory: in place of the one it replaces, while that
/// one is still kept, else as a new one. One that is kept already is fine.
async fn kept(id: &str) -> laravel::Result<()> {
    let waiting = db::query!(
        "SELECT g.id, g.created_at, g.kind, g.body, g.why, g.project_id, g.signal, g.state, s.id AS session_id,
                s.title AS session_title, g.seq, m.id AS replaces, m.body AS replaces_body
         FROM brain_suggestions g LEFT JOIN sessions s ON s.id = g.session_id
              LEFT JOIN memories m ON m.id = g.replaces AND m.deleted_at IS NULL
         WHERE g.id = {id} AND g.state = 'waiting'"
    )
    .select_as::<Row>()
    .await?;
    let Some(row) = waiting.into_iter().next() else {
        return Ok(());
    };
    let kind = MemoryKind::named(&row.kind).unwrap_or(MemoryKind::Rule);
    let saved = match row.replaces {
        Some(old) => {
            let edit = Edit {
                body: Some(row.body),
                kind: Some(kind),
                why: Some(row.why),
                project_id: None,
            };
            memories::replace(&old, edit).await
        }
        None => {
            let draft = Draft {
                body: row.body,
                kind,
                why: row.why,
                project_id: row.project_id,
                via: MemoryVia::Suggested,
                source: row.session_id.zip(row.seq.map(|seq| seq as u64)),
            };
            memories::add(draft).await
        }
    };
    match saved {
        Err(error) if error.status() != 409 => Err(error),
        _ => close(id, "kept").await,
    }
}
