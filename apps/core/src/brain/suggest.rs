//! Suggestions: lessons the Brain proposes to keep. A typed row of the record is looked at once
//! it has a vector, and only when something says it may last: the person said the same in an
//! earlier session, asked for it to be remembered, or corrected the agent. If it reads as lasting
//! ([`lasting`]) the writer ([`writer`]) turns it into a sentence, and the `brain.keep` decision
//! puts that to the person (`crate::decisions::keep`). Nothing is saved before they keep it,
//! until that kind acts: then what is their words alone is saved at once, and a spot check that
//! says no takes it back. What they skipped, deleted or already keep is not proposed again.

use ainkrad_protocol::api::{self, MemoryKind, MemoryVia, SuggestionSignal, SuggestionState};
use ainkrad_protocol::ids::SuggestionId;
use laravel::db;
use laravel::time::Timestamp;
use tokio::sync::Mutex;

use super::memories::{self, Draft, Edit};
use super::record::{SAME, WORDS};
use super::writer::{self, Written};
use super::{lasting, meaning, recheck};
use crate::decisions::keep::{self, Facts};
use crate::decisions::{self, Made, trust};
use crate::event_log;
use crate::models::{Decision, Level};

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
    /// said no to it: skipped it, or deleted the memory it became. One that is a memory now is not known
    /// here: the writer sees that memory and says whether this says the same or changes it.
    known: bool,
    /// The turn itself was saved as a memory ("remember: …", or picked from a search).
    saved: bool,
    /// Its prompt came from a sender that marks what was pasted into it.
    marked: bool,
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
    /// The memory for every project it would be told in place of, while that one is kept.
    instead_of: Option<String>,
    instead_of_body: Option<String>,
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
/// waited too long. Does nothing without the model or a writer, or while the kind only watches:
/// the rows wait. Safe to call after every turn: a second call waits for the first.
pub async fn pass() -> laravel::Result<()> {
    let _one = WEIGHING.lock().await;
    sweep().await?;
    if trust::level(&keep::KIND).await == Level::Watch {
        return Ok(());
    }
    let Some(model) = meaning::ready().await? else {
        return Ok(());
    };
    let name = model.name;
    let directions = lasting::directions(model).await?;
    let (near, far) = (&directions.lasting, &directions.ordinary);
    // One turn at a time: what the turn before it led to is known to the next. A turn the writer
    // couldn't take before it ever worked is stepped over once: if the one after it works, the
    // writer is fine and that turn is passed over the next time; if not, the pass stops.
    let mut stepped: i64 = 0;
    while writer::ready().await? {
        let turn = db::query!(
            "SELECT r.session_id, r.seq, r.body, s.project_id, r.repeats_session_id IS NOT NULL AS repeats,
                    ((m.embedding <=> {far}::halfvec) - (m.embedding <=> {near}::halfvec))::float8 AS lasting,
                    EXISTS (
                      SELECT 1 FROM brain_meaning k JOIN sessions ks ON ks.id = k.session_id
                      WHERE k.origin = 'typed' AND k.model = {name} AND ks.project_id = s.project_id
                        AND k.embedding <=> m.embedding <= {SAME}
                        AND ((k.session_id, k.seq) IN (SELECT source_session_id, source_seq FROM memories
                                                       WHERE source_session_id IS NOT NULL AND deleted_at IS NOT NULL)
                          OR (k.session_id, k.seq) IN (
                            SELECT g.session_id, g.seq FROM brain_suggestions g LEFT JOIN memories x ON x.id = g.replaces
                            WHERE g.session_id IS NOT NULL
                              AND (g.state IN ('waiting', 'skipped') OR (g.state = 'kept' AND x.deleted_at IS NOT NULL))))
                    ) AS known,
                    EXISTS (SELECT 1 FROM memories x
                            WHERE x.source_session_id = r.session_id AND x.source_seq = r.seq) AS saved,
                    EXISTS (SELECT 1 FROM session_updates u JOIN brain_prompts bp ON bp.session_id = u.session_id
                                   AND bp.hash = encode(sha256(convert_to(u.data->>'text', 'UTF8')), 'hex')
                            WHERE u.session_id = r.session_id AND u.seq = r.seq AND bp.marked) AS marked
             FROM brain_record r JOIN brain_meaning m USING (session_id, seq, origin)
                  JOIN sessions s ON s.id = r.session_id JOIN projects p ON p.id = s.project_id
             WHERE r.origin = 'typed' AND r.weighed_at IS NULL AND m.model = {name}
               AND s.deleted_at IS NULL AND p.deleted_at IS NULL
               AND r.at > now() - make_interval(days => {DAYS}::int)
             ORDER BY r.at, r.session_id, r.seq LIMIT 1 OFFSET {stepped}"
        )
        .select_as::<Turn>()
        .await?;
        let Some(turn) = turn.first() else {
            break;
        };
        match weigh(turn).await? {
            Looked::Done => {}
            Looked::Unsure if stepped == 0 => stepped = 1,
            Looked::Unsure | Looked::Failed => break,
        }
    }
    Ok(())
}

/// How looking at one turn went.
enum Looked {
    /// It is done with: proposed, known, or nothing in it.
    Done,
    /// The writer failed: the turn waits.
    Failed,
    /// The writer couldn't take it and has not worked yet ([`Written::Unsure`]): the turn waits.
    Unsure,
}

/// Looks at one turn.
async fn weigh(turn: &Turn) -> laravel::Result<Looked> {
    let (session, seq) = (&turn.session_id, turn.seq);
    let Some(signal) = signal(turn).filter(|_| !turn.saved) else {
        weighed(session, seq).await?;
        return Ok(Looked::Done);
    };
    // Saved without the person is only what is theirs alone ([`Facts::own`]). The writer is
    // then not given the agent's message, so nothing of the agent's can be in the sentence.
    let own = turn.marked && signal != SuggestionSignal::Correction;
    let level = match trust::level(&keep::KIND).await {
        Level::Act if !own => Level::Suggest,
        level => level,
    };
    let alone = level == Level::Act;
    let mut facts = Facts {
        own,
        signal: signal.as_str().to_owned(),
        lasting: (turn.lasting * 1000.0).round() as i64,
        refused: turn
            .known
            .then(|| "It waits for your answer, or you said no to it before".to_owned()),
    };
    let mut suggestion = None;
    if !turn.known && keep::lasting(&facts.signal, facts.lasting) {
        let notes = memories::kept(&turn.project_id, NOTES).await?;
        let before = db::query!(
            "SELECT body FROM brain_record
             WHERE session_id = {session} AND origin = 'agent' AND seq < {seq} AND NOT {alone}
             ORDER BY seq DESC LIMIT 1"
        )
        .scalar::<String>()
        .await?
        .unwrap_or_default();
        let bodies: Vec<String> = notes.iter().map(|(_, body)| body.clone()).collect();
        match writer::write(&turn.body, &before, &bodies).await {
            Ok(Written::Lesson(lesson)) => {
                let replaces =
                    (lesson.replaces.and_then(|at| notes.get(at))).map(|(id, _)| id.as_str());
                suggestion = Some(propose(turn, signal, &lesson, replaces).await?);
            }
            Ok(Written::Known(said_again)) => {
                // Saying a memory again is standing by it. The count is not worth the turn:
                // a memory deleted just now has none to add to.
                if let Some((id, _)) = said_again.and_then(|at| notes.get(at))
                    && let Err(error) = recheck::confirm(id, false).await
                {
                    tracing::warn!(memory = %id, %error, "couldn't count a memory said again");
                }
                facts.refused = Some("A memory says it already".to_owned());
            }
            Ok(Written::Nothing(why)) => facts.refused = Some(why),
            Ok(Written::Unsure) => return Ok(Looked::Unsure),
            Err(error) => {
                tracing::warn!(session = %session, %error, "the Brain's writer failed");
                return Ok(Looked::Failed);
            }
        }
    }
    let ranking = keep::decide(&facts);
    let asked = decisions::record(Made {
        kind: &keep::KIND,
        subject: suggestion.as_deref(),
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
    match suggestion {
        Some(id) if asked => changed(&id).await,
        // Saved without the person. One in a few is still put to them, after the fact.
        Some(id) if alone && ranking.chosen.as_deref() == Some(keep::KEEP) => kept(&id).await,
        // Nobody is asked, so nothing is saved.
        Some(id) => close(&id, "expired").await,
        None => Ok(()),
    }?;
    Ok(Looked::Done)
}

/// Keeps what the writer made of `turn` as a waiting suggestion; its id. It replaces a memory of
/// its own project only: one that holds for every project isn't rewritten from one of them, so
/// there the lesson is proposed as the project's own, told there in place of that one.
async fn propose(
    turn: &Turn,
    signal: SuggestionSignal,
    lesson: &writer::Lesson,
    replaces: Option<&str>,
) -> laravel::Result<String> {
    let id = String::from(SuggestionId::generate());
    let (session, seq, project) = (&turn.session_id, turn.seq, &turn.project_id);
    let (signal, kind, body) = (signal.as_str(), lesson.kind.as_str(), &lesson.body);
    let why = lesson.why.clone().unwrap_or_default();
    let replaces = replaces.unwrap_or_default();
    db::query!(
        "INSERT INTO brain_suggestions (id, session_id, seq, project_id, signal, kind, body, why, replaces, instead_of, state, created_at, updated_at)
         VALUES ({id}, {session}, {seq}, {project}, {signal}, {kind}, {body}, NULLIF({why}, ''),
                 (SELECT id FROM memories WHERE id = {replaces} AND project_id = {project}),
                 (SELECT id FROM memories WHERE id = {replaces} AND project_id IS NULL),
                 'waiting', now(), now())"
    )
    .statement()
    .await?;
    Ok(id)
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

/// Ends the waiting suggestion `id` as `state`: kept, skipped or expired. One that ended
/// already keeps how it ended.
async fn close(id: &str, state: &str) -> laravel::Result<()> {
    db::query!(
        "UPDATE brain_suggestions SET state = {state}, updated_at = now() WHERE id = {id} AND state = 'waiting'"
    )
    .update()
    .await?;
    changed(id).await
}

/// Takes back the suggestions that waited too long or whose project was deleted, and closes the
/// decisions about one that no longer waits.
async fn sweep() -> laravel::Result<()> {
    let old = db::query!(
        "UPDATE brain_suggestions SET state = 'expired', updated_at = now()
         WHERE state = 'waiting' AND (created_at < now() - make_interval(days => {WAITS}::int)
               OR project_id IN (SELECT id FROM projects WHERE deleted_at IS NOT NULL))
         RETURNING id"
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
                s.title AS session_title, g.seq, g.replaces, m.body AS replaces_body,
                o.id AS instead_of, o.body AS instead_of_body
         FROM brain_suggestions g LEFT JOIN sessions s ON s.id = g.session_id AND s.deleted_at IS NULL
              LEFT JOIN memories m ON m.id = g.replaces AND m.deleted_at IS NULL
              LEFT JOIN memories o ON o.id = g.instead_of AND o.deleted_at IS NULL AND o.project_id IS NULL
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
        instead_of: row.instead_of_body,
    })
}

/// After the person answered `decision`: a suggestion they kept becomes a memory, one they
/// skipped stays skipped, and one saved without them that they say no to in a spot check is
/// taken back. A failure is logged, because the answer stands either way, and a waiting
/// suggestion is taken back so the lesson can be proposed when it is said again.
pub async fn answered(decision: &Decision) {
    let about = (decision.subject.as_deref()).filter(|_| decision.kind == keep::KIND.id);
    let (Some(id), Some(asked)) = (about, decision.asked) else {
        return;
    };
    let done = match (asked.holds(), decision.answer.as_deref()) {
        (true, Some(keep::KEEP)) => kept(id).await,
        (true, _) => close(id, "skipped").await,
        (false, Some(keep::SKIP)) => unkept(id).await,
        (false, _) => return,
    };
    if let Err(error) = done {
        tracing::error!(suggestion = id, %error, "couldn't act on the answer to a suggestion");
        if let Err(error) = close(id, "expired").await {
            tracing::error!(suggestion = id, %error, "couldn't take back a suggestion");
        }
    }
}

/// Saves the waiting suggestion `id` as a memory: in place of the one it replaces, while that
/// one is still kept, else as a new one. A memory that says it already is as good as saved.
async fn kept(id: &str) -> laravel::Result<()> {
    let waiting = db::query!(
        "SELECT g.id, g.created_at, g.kind, g.body, g.why, g.project_id, g.signal, g.state, s.id AS session_id,
                s.title AS session_title, g.seq, m.id AS replaces, m.body AS replaces_body,
                o.id AS instead_of, o.body AS instead_of_body
         FROM brain_suggestions g LEFT JOIN sessions s ON s.id = g.session_id
              LEFT JOIN memories m ON m.id = g.replaces AND m.deleted_at IS NULL
              LEFT JOIN memories o ON o.id = g.instead_of AND o.deleted_at IS NULL AND o.project_id IS NULL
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
                instead_of: row.instead_of,
            };
            memories::add(draft).await
        }
    };
    let change = match saved {
        Ok(saved) => Some(saved.change as i64),
        Err(error) if !matches!(error.status().as_u16(), 409 | 422) => return Err(error),
        Err(_) => None,
    };
    db::query!("UPDATE brain_suggestions SET change_id = {change} WHERE id = {id}")
        .update()
        .await?;
    close(id, "kept").await
}

/// Takes back the memory the suggestion `id` was saved as: the person said no to it, so it
/// counts as skipped and isn't proposed again. A memory they changed since is theirs and stays.
async fn unkept(id: &str) -> laravel::Result<()> {
    let change = db::query!(
        "UPDATE brain_suggestions SET state = 'skipped', updated_at = now()
         WHERE id = {id} AND state = 'kept' RETURNING change_id"
    )
    .scalar::<Option<i64>>()
    .await?;
    if let Some(change) = change.flatten()
        && let Err(error) = memories::undo(change as u64).await
        && !matches!(error.status().as_u16(), 404 | 409)
    {
        return Err(error);
    }
    changed(id).await
}
