//! The Brain's memories: the sentences a session is told before its first prompt. The person
//! saves one (in an app, with the CLI, by typing "remember: …" in a session, see
//! [`super::remember`], or by keeping one the Brain proposed), and the Brain saves a lesson in
//! their own words once they trust it to (see [`super::suggest`]). A change keeps what was
//! there before, so every one can be undone.
//! [`super::recheck`] keeps them correct after that, [`super::brief`] and [`super::remind`]
//! tell them to sessions.

use std::collections::HashMap;

use ainkrad_protocol::api::{self, MemoryKind, MemoryVia};
use ainkrad_redact::Redactor;
use laravel::db;
use laravel::time::Timestamp;
use serde::{Deserialize, Serialize};

use crate::event_log;
use crate::http::errors::problem;

/// The most characters a memory's sentence or its reason holds.
pub(super) const LONGEST: usize = 500;
/// A memory that isn't deleted.
#[derive(db::FromRow)]
pub(super) struct Row {
    pub id: String,
    kind: String,
    pub body: String,
    pub why: Option<String>,
    pub project_id: Option<String>,
    via: String,
    pub source_session_id: Option<String>,
    source_title: Option<String>,
    source_seq: Option<i64>,
    given: i64,
    last_given_at: Option<Timestamp>,
    confirmed: i64,
    /// The sessions with a prompt it was told with ([`super::remind`]).
    matched: i64,
    pub recheck_file: Option<String>,
    pub recheck_at: Option<Timestamp>,
    archived_at: Option<Timestamp>,
    /// The memory for every project it is told in place of, while that one is kept.
    instead_of: Option<String>,
    instead_of_body: Option<String>,
    pub created_at: Timestamp,
    updated_at: Timestamp,
}

/// What a memory says, and the recheck it waits for. A change keeps what it said before, as
/// `memory_changes.before`, so undoing it brings both back.
#[derive(Serialize, Deserialize, PartialEq, db::FromRow)]
struct Says {
    kind: String,
    body: String,
    why: Option<String>,
    project_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    recheck_file: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    recheck_at: Option<Timestamp>,
}

/// A memory to save.
pub struct Draft {
    pub body: String,
    pub kind: MemoryKind,
    pub why: Option<String>,
    /// `None` for every project.
    pub project_id: Option<String>,
    pub via: MemoryVia,
    /// The prompt it was typed in: a session and the prompt's place in its history.
    pub source: Option<(String, u64)>,
    /// The memory for every project that its project's sessions are told this in place of.
    pub instead_of: Option<String>,
}

/// What to change of a memory; `None` leaves a part as it is.
pub struct Edit {
    pub body: Option<String>,
    pub kind: Option<MemoryKind>,
    pub why: Option<Option<String>>,
    pub project_id: Option<Option<String>>,
}

/// The memories that aren't deleted, in the order a session is told them: those for every
/// project first, then by kind, the newest first.
// ponytail: one read of the whole table, also to find a single memory. A person keeps tens of
// these; page and filter in SQL if it ever holds thousands.
async fn active() -> laravel::Result<Vec<Row>> {
    let kinds = MemoryKind::ALL.map(MemoryKind::as_str).join(",");
    db::query!(
        "SELECT m.id, m.kind, m.body, m.why, m.project_id, m.via, s.id AS source_session_id, s.title AS source_title,
                m.source_seq, m.given, m.last_given_at, m.confirmed, m.recheck_file, m.recheck_at, m.archived_at,
                (SELECT count(*) FROM brain_matches b WHERE b.memory_id = m.id AND b.matched_at IS NOT NULL) AS matched,
                o.id AS instead_of, o.body AS instead_of_body, m.created_at, m.updated_at
         FROM memories m LEFT JOIN sessions s ON s.id = m.source_session_id AND s.deleted_at IS NULL
              LEFT JOIN projects p ON p.id = m.project_id
              LEFT JOIN memories o ON o.id = m.instead_of AND o.deleted_at IS NULL AND o.project_id IS NULL
                   AND m.project_id IS NOT NULL
         WHERE m.deleted_at IS NULL AND (m.project_id IS NULL OR p.deleted_at IS NULL)
         ORDER BY m.project_id IS NOT NULL, m.project_id,
                  array_position(string_to_array({kinds}, ','), m.kind), m.created_at DESC, m.id"
    )
    .select_as::<Row>()
    .await
}

/// The memories sessions are told, in that order: [`active`] without the archived ones.
pub(super) async fn live() -> laravel::Result<Vec<Row>> {
    let mut rows = active().await?;
    rows.retain(|row| row.archived_at.is_none());
    Ok(rows)
}

/// The first `most` memories kept for a session in `project`, in the order it is told them:
/// each one's id and sentence. With the archived ones: said again in typed words, one comes back.
pub(super) async fn kept(project: &str, most: usize) -> laravel::Result<Vec<(String, String)>> {
    let rows = active().await?;
    Ok(applying(&rows, Some(project))
        .take(most)
        .map(|row| (row.id.clone(), row.body.clone()))
        .collect())
}

/// The memories of `rows` that apply to a session in `project` (or in none), in their order:
/// those for every project first, without the ones a memory of the project is told in place
/// of, then the project's own.
pub(super) fn applying<'a>(
    rows: &'a [Row],
    project: Option<&'a str>,
) -> impl Iterator<Item = &'a Row> {
    let own = move |row: &&Row| project.is_some() && row.project_id.as_deref() == project;
    let replaced: Vec<&str> = (rows.iter().filter(own))
        .filter_map(|row| row.instead_of.as_deref())
        .collect();
    (rows.iter()).filter(move |row| match row.project_id {
        None => !replaced.contains(&row.id.as_str()),
        Some(_) => own(row),
    })
}

/// Every memory, with what each said before.
pub async fn list() -> laravel::Result<Vec<api::Memory>> {
    #[derive(db::FromRow)]
    struct Past {
        memory_id: String,
        before: String,
        at: Timestamp,
    }
    let past = db::query!(
        "SELECT memory_id, before::text AS before, at FROM memory_changes
         WHERE change = 'replace' AND undone_at IS NULL ORDER BY id DESC"
    )
    .select_as::<Past>()
    .await?;
    let mut history: HashMap<String, Vec<api::MemoryVersion>> = HashMap::new();
    for change in past {
        let Ok(before) = serde_json::from_str::<Says>(&change.before) else {
            continue;
        };
        (history.entry(change.memory_id).or_default()).push(api::MemoryVersion {
            body: before.body,
            why: before.why,
            until: change.at,
        });
    }
    let rows = active().await?;
    Ok((rows.into_iter())
        .filter_map(|row| {
            // Newest first. A change of kind or place said nothing else, and what the memory
            // says again now is nothing to go back to: neither is a version.
            let now = (row.body.clone(), row.why.clone());
            let mut later = now.clone();
            let mut history = history.remove(&row.id).unwrap_or_default();
            history.retain(|version| {
                let said = (version.body.clone(), version.why.clone());
                let differs = said != later && said != now;
                later = said;
                differs
            });
            shown(row, history)
        })
        .collect())
}

fn shown(row: Row, history: Vec<api::MemoryVersion>) -> Option<api::Memory> {
    let source = match (row.source_session_id, row.source_seq) {
        (Some(session), Some(seq)) => Some(api::MemorySource {
            session_id: session.into(),
            session_title: row.source_title.unwrap_or_default(),
            seq: seq as u64,
        }),
        _ => None,
    };
    Some(api::Memory {
        id: row.id.into(),
        kind: MemoryKind::named(&row.kind)?,
        body: row.body,
        why: row.why,
        project_id: row.project_id.map(Into::into),
        via: MemoryVia::named(&row.via)?,
        source,
        given: row.given as u64,
        last_given_at: row.last_given_at,
        confirmed: row.confirmed as u64,
        matched: row.matched as u64,
        archived_at: row.archived_at,
        recheck: (row.recheck_file.zip(row.recheck_at))
            .map(|(file, at)| api::MemoryRecheck { file, at }),
        instead_of: row.instead_of_body,
        created_at: row.created_at,
        updated_at: row.updated_at,
        history,
    })
}

/// The memory `id` as it is now.
async fn find(id: &str) -> laravel::Result<Option<api::Memory>> {
    Ok(list().await?.into_iter().find(|m| m.id.as_str() == id))
}

/// `text` as one line with its secrets masked. 422 when nothing is left or it is too long.
pub(super) fn line(text: &str, what: &str) -> laravel::Result<String> {
    let one: String = text.split_whitespace().collect::<Vec<_>>().join(" ");
    let one = Redactor::new().text(&one).into_owned();
    if one.is_empty() {
        return Err(problem(422, format!("Write {what} first.")));
    }
    if one.chars().count() > LONGEST {
        return Err(problem(
            422,
            format!("Keep {what} under {LONGEST} characters: one sentence works best."),
        ));
    }
    Ok(one)
}

/// The reason, or `None` for an empty one.
fn reason(why: Option<String>) -> laravel::Result<Option<String>> {
    match why.filter(|why| !why.trim().is_empty()) {
        Some(why) => line(&why, "the reason").map(Some),
        None => Ok(None),
    }
}

/// Writes the change to the log and tells the apps. Inside the change's transaction.
async fn logged(
    id: &str,
    change: &str,
    before: Option<&Says>,
) -> laravel::Result<api::MemoryChanged> {
    let before = before
        .map(serde_json::to_string)
        .transpose()?
        .unwrap_or_default();
    let change = db::query!(
        "INSERT INTO memory_changes (memory_id, change, before, at)
         VALUES ({id}, {change}, NULLIF({before}, '')::jsonb, now()) RETURNING id"
    )
    .scalar::<i64>()
    .await?
    .unwrap_or_default();
    told_apps(id, change).await
}

/// The memory `id` as `change` left it, told to the apps. Inside the change's transaction.
pub(super) async fn told_apps(id: &str, change: i64) -> laravel::Result<api::MemoryChanged> {
    let changed = api::MemoryChanged {
        memory: find(id).await?,
        change: change as u64,
    };
    event_log::append("memory.changed", id, &changed).await?;
    Ok(changed)
}

/// Deletes the memory `id`, or brings it back.
async fn set_deleted(id: &str, deleted: bool) -> laravel::Result<()> {
    db::query!(
        "UPDATE memories SET deleted_at = CASE WHEN {deleted} THEN now() END WHERE id = {id}"
    )
    .update()
    .await?;
    Ok(())
}

/// Archives the memory `id`, one the Brain proposed that the person never stood by: no session
/// is told it until they do ([`super::recheck::confirm`]) or take the change back. Nothing for
/// one archived or gone, or stood by meanwhile.
pub(super) async fn archive(id: &str) -> laravel::Result<()> {
    db::transaction(async |_| {
        let archived = db::query!(
            "UPDATE memories SET archived_at = now()
             WHERE id = {id} AND archived_at IS NULL AND deleted_at IS NULL AND via = 'suggested' AND confirmed = 0"
        )
        .update()
        .await?;
        if archived > 0 {
            logged(id, "archive", None).await?;
        }
        Ok(())
    })
    .await
}

/// Brings the memory `id` back from the archive, with the sessions it must go unmatched in
/// counted from none again.
async fn restore(id: &str) -> laravel::Result<()> {
    db::query!("UPDATE memories SET archived_at = NULL WHERE id = {id}")
        .update()
        .await?;
    db::query!("DELETE FROM brain_matches WHERE memory_id = {id} AND matched_at IS NULL")
        .update()
        .await?;
    Ok(())
}

/// A change the table refused because the sentence is kept for that place already (the
/// `memories_said_once` index), said as that: 409.
fn twice(error: laravel::Error) -> laravel::Error {
    match db::is_unique_violation(&error) {
        true => problem(409, "That memory is saved already."),
        false => error,
    }
}

/// Saves a memory. The next session that starts is told it. 409 for one that is kept already;
/// one that is kept but archived comes back instead (the change `restore`).
/// So are [`replace`] and [`undo`], when they would make a second copy.
pub async fn add(draft: Draft) -> laravel::Result<api::MemoryChanged> {
    let body = line(&draft.body, "the memory")?;
    let why = reason(draft.why)?.unwrap_or_default();
    let id = String::from(ainkrad_protocol::ids::MemoryId::generate());
    let (kind, via) = (draft.kind.as_str(), draft.via.as_str());
    let project = draft.project_id.unwrap_or_default();
    let (session, seq) = draft.source.unwrap_or_default();
    let seq = seq as i64;
    let instead_of = draft.instead_of.unwrap_or_default();
    // Said again while it is archived brings it back, and said by the person themself they
    // stand by it: it doesn't fade again.
    let archived = db::query!(
        "SELECT id FROM memories WHERE deleted_at IS NULL AND archived_at IS NOT NULL
           AND lower(rtrim(body, '.! ')) = lower(rtrim({body}, '.! ')) AND COALESCE(project_id, '') = {project}"
    )
    .scalar::<String>()
    .await?;
    if let Some(id) = archived {
        let stood = i64::from(draft.via != MemoryVia::Suggested);
        return db::transaction(async |_| {
            restore(&id).await?;
            db::query!("UPDATE memories SET confirmed = confirmed + {stood} WHERE id = {id}")
                .update()
                .await?;
            logged(&id, "restore", None).await
        })
        .await;
    }
    db::transaction(async |_| {
        db::query!(
            "INSERT INTO memories (id, kind, body, why, project_id, via, source_session_id, source_seq, instead_of, created_at, updated_at)
             VALUES ({id}, {kind}, {body}, NULLIF({why}, ''), NULLIF({project}, ''), {via}, NULLIF({session}, ''),
                     CASE WHEN {session} = '' THEN NULL ELSE {seq} END, NULLIF({instead_of}, ''), now(), clock_timestamp())"
        )
        .statement()
        .await?;
        logged(&id, "add", None).await
    })
    .await
    .map_err(twice)
}

/// Locks the memory `id` and returns what it says now. 404 for one that is gone.
async fn locked(id: &str) -> laravel::Result<Says> {
    db::query!(
        "SELECT kind, body, why, project_id, recheck_file, recheck_at FROM memories
         WHERE id = {id} AND deleted_at IS NULL FOR UPDATE"
    )
    .select_one_as::<Says>()
    .await?
    .ok_or_else(|| problem(404, "That memory isn't there any more."))
}

/// Makes the memory `id` say `to`, with its recheck; with none and `kept` (an undo), the one it
/// waits for now if `to` can need one. `updated_at` is the wall clock's ([`super::recheck::stale`]).
async fn write(id: &str, to: &Says, kept: bool) -> laravel::Result<()> {
    let (kind, body) = (to.kind.as_str(), to.body.as_str());
    let why = to.why.as_deref().unwrap_or_default();
    let project = to.project_id.as_deref().unwrap_or_default();
    let (file, at) = (to.recheck_file.as_deref(), to.recheck_at);
    db::query!(
        "UPDATE memories SET kind = {kind}, body = {body}, why = NULLIF({why}, ''), project_id = NULLIF({project}, ''),
                recheck_file = COALESCE({file}, CASE WHEN {kept} AND {kind} IN ('fact', 'decision') AND {project} <> '' THEN recheck_file END),
                recheck_at = COALESCE({at}, CASE WHEN {kept} AND {kind} IN ('fact', 'decision') AND {project} <> '' THEN recheck_at END), updated_at = clock_timestamp() WHERE id = {id}"
    )
    .update()
    .await?;
    Ok(())
}

/// Replaces what the memory `id` says. What it said before is kept, dated.
pub async fn replace(id: &str, edit: Edit) -> laravel::Result<api::MemoryChanged> {
    let body = edit
        .body
        .map(|body| line(&body, "the memory"))
        .transpose()?;
    let why = edit.why.map(reason).transpose()?;
    db::transaction(async |_| {
        let before = locked(id).await?;
        let mut after = Says {
            kind: edit
                .kind
                .map_or_else(|| before.kind.clone(), |kind| kind.as_str().to_owned()),
            body: body.unwrap_or_else(|| before.body.clone()),
            why: why.unwrap_or_else(|| before.why.clone()),
            project_id: edit.project_id.unwrap_or_else(|| before.project_id.clone()),
            recheck_file: before.recheck_file.clone(),
            recheck_at: before.recheck_at,
        };
        if after == before {
            return Err(problem(422, "The memory says that already."));
        }
        // The person looked at it to change it, which ends its recheck and its time archived.
        (after.recheck_file, after.recheck_at) = (None, None);
        write(id, &after, false).await?;
        restore(id).await?;
        logged(id, "replace", Some(&before)).await
    })
    .await
    .map_err(twice)
}

/// Deletes the memory `id`: no session is told it again. It can still be undone.
pub async fn delete(id: &str) -> laravel::Result<api::MemoryChanged> {
    db::transaction(async |_| {
        locked(id).await?;
        set_deleted(id, true).await?;
        logged(id, "delete", None).await
    })
    .await
}

/// Takes back the change `change`, when it is the last one made to its memory.
pub async fn undo(change: u64) -> laravel::Result<api::MemoryChanged> {
    #[derive(db::FromRow)]
    struct Change {
        memory_id: String,
        change: String,
        before: String,
    }
    let change = change as i64;
    db::transaction(async |_| {
        let gone = || problem(404, "That change can't be undone any more.");
        let made = db::query!(
            "SELECT memory_id, change, COALESCE(before::text, '') AS before FROM memory_changes
             WHERE id = {change} AND undone_at IS NULL"
        )
        .select_one_as::<Change>()
        .await?
        .ok_or_else(gone)?;
        let id = made.memory_id.as_str();
        db::query!("SELECT id FROM memories WHERE id = {id} FOR UPDATE")
            .scalar::<String>()
            .await?;
        let last = db::query!(
            "SELECT max(id) FROM memory_changes WHERE memory_id = {id} AND undone_at IS NULL"
        )
        .scalar::<i64>()
        .await?;
        if last != Some(change) {
            return Err(problem(
                409,
                "This memory was changed again since. Undo the newer change first.",
            ));
        }
        match made.change.as_str() {
            "add" => set_deleted(id, true).await?,
            "delete" => set_deleted(id, false).await?,
            "archive" => restore(id).await?,
            "restore" => {
                db::query!("UPDATE memories SET archived_at = now() WHERE id = {id}")
                    .update()
                    .await?;
            }
            _ => write(id, &serde_json::from_str(&made.before)?, true).await?,
        }
        db::query!("UPDATE memory_changes SET undone_at = now() WHERE id = {change}")
            .update()
            .await?;
        told_apps(id, change).await
    })
    .await
    .map_err(twice)
}
