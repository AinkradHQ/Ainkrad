//! Lore (M4): notes kept in Core, so every Mac, the CLI and (later) AI Sessions share them. Each
//! write and its `note.*` or `note_folder.*` event commit together; events carry ids and titles,
//! never a body. Every save that changes a title or body is a version, with the device that saved
//! it. The pure logic (wikilinks, counts, the merge) is `ainkrad-lore`.
//!
//! Privacy rule: a note's title and body are the owner's private text. Never log a `Note` model,
//! a body, a version or a link line (the model's derived `Debug` prints them); log ids only.

use std::collections::HashMap;

use ainkrad_protocol::api::{self, MAX_NOTE_BODY, MAX_NOTE_TITLE};
use ainkrad_protocol::ids::NoteId;
use laravel::db;
use laravel::model::create;
use laravel::time::civil::Date;
use laravel::validation::InvalidInput;

use crate::event_log;
use crate::http::errors::problem;
use crate::models::{Device, Note};

pub mod ai;
pub mod folders;
pub mod notes;
pub mod search;
pub mod seed;
pub mod settings;

// The handlers' validation rules take literals, which must stay the protocol's limits (the notes
// tools, `ainkrad mcp`, check them too): a change to a constant fails the build here, a change to
// a rule fails `tests/lore_ai.rs` (each limit, and one past it, on each route).
const _: () = assert!(api::MAX_QUERY == 200 && api::MAX_ID == 64 && api::MAX_FOLDER_NAME == 100);
const _: () = assert!(MAX_NOTE_TITLE == 200);

/// The largest note write a request may carry: a full body, JSON-escaped.
pub const MAX_REQUEST: usize = 4 * MAX_NOTE_BODY;

/// The longest preview a card shows.
const PREVIEW: usize = 300;

/// Who saves: a device by name (as it was then), or Core itself for what it seeds.
pub struct By {
    pub name: String,
    pub id: Option<String>,
    /// The AI Session that saves, so History can open it.
    pub session_id: Option<String>,
}

impl From<&Device> for By {
    fn from(device: &Device) -> Self {
        Self {
            name: device.name.clone(),
            id: Some(device.id.clone()),
            session_id: None,
        }
    }
}

impl By {
    /// Core itself: the templates it seeds.
    pub fn core() -> Self {
        Self {
            name: "Core".into(),
            id: None,
            session_id: None,
        }
    }
}

/// A body as stored: `\n` line endings.
pub fn normalized(body: &str) -> String {
    body.replace("\r\n", "\n").replace('\r', "\n")
}

/// Refuses a body over the cap, or with control characters other than tabs and newlines. Call it
/// on a [`normalized`] body: a `\r` is gone by then.
pub fn check_body(errors: &mut InvalidInput, field: &str, body: &str) {
    if body.len() > MAX_NOTE_BODY {
        errors.add(
            field,
            format!("A note holds at most {MAX_NOTE_BODY} bytes."),
        );
    } else if body
        .chars()
        .any(|c| c.is_control() && !matches!(c, '\t' | '\n'))
    {
        errors.add(
            field,
            "A note can't hold control characters, except tabs and newlines.",
        );
    }
}

/// A title as stored: trimmed, at most [`MAX_NOTE_TITLE`] characters.
pub fn clipped(title: &str) -> String {
    title.trim().chars().take(MAX_NOTE_TITLE).collect()
}

/// What Core keeps beside a body, read from it on every save.
struct Derived {
    preview: String,
    word_count: i32,
    tasks_done: i32,
    tasks_total: i32,
}

fn derive(body: &str) -> Derived {
    let tasks = ainkrad_lore::tasks(body);
    let int = |n: u32| i32::try_from(n).unwrap_or(i32::MAX);
    Derived {
        preview: ainkrad_lore::preview(body, PREVIEW),
        word_count: int(ainkrad_lore::word_count(body)),
        tasks_done: int(tasks.done),
        tasks_total: int(tasks.total),
    }
}

/// A new note, before it is saved.
pub struct Draft {
    pub title: String,
    pub body: String,
    pub folder_id: Option<String>,
    pub pinned: bool,
    pub day: Option<Date>,
    /// `daily` for the seeded Daily template.
    pub role: Option<String>,
}

/// Saves a new note at version 1, with its links, and says `note.created`.
pub async fn create(draft: Draft, by: &By) -> laravel::Result<Note> {
    db::transaction(async |_| {
        let derived = derive(&draft.body);
        let note = create!(Note {
            id: String::from(NoteId::generate()),
            folder_id: draft.folder_id.clone(),
            title: draft.title.clone(),
            body: draft.body.clone(),
            preview: derived.preview,
            pinned: draft.pinned,
            version: 1i64,
            word_count: derived.word_count,
            tasks_done: derived.tasks_done,
            tasks_total: derived.tasks_total,
            day: draft.day,
            role: draft.role.clone(),
            updated_by: by.name.clone(),
        })
        .await?;
        record(&note, "created", by, "").await?;
        index_links(&note).await?;
        event_log::append("note.created", &note.id, note.to_ref(Some(&by.name))).await?;
        Ok(note)
    })
    .await
}

/// Keeps the note as it is now as version `note.version`, with its word changes since `before`.
async fn record(note: &Note, kind: &str, by: &By, before: &str) -> laravel::Result<()> {
    let (added, removed) = ainkrad_lore::words_changed(before, &note.body);
    let (added, removed) = (i64::from(added), i64::from(removed));
    let at = laravel::now().timestamp();
    let (n, name, id, session) = (note.version, &by.name, &by.id, &by.session_id);
    db::query!(
        "INSERT INTO note_versions (note_id, n, kind, title, body, device, device_id, session_id, words_added, words_removed, at)
         VALUES ({note.id}, {n}, {kind}, {note.title}, {note.body}, {name}, {id}, {session}, {added}, {removed}, {at})"
    )
    .insert()
    .await?;
    Ok(())
}

/// Re-reads the note's wikilinks: each title once (as Postgres lowercases it), in order, with
/// the line that links.
async fn index_links(note: &Note) -> laravel::Result<()> {
    struct Row {
        from_id: String,
        title: String,
        line: String,
        position: i64,
    }
    db::table("note_links")
        .filter(db::col("from_id").eq(&note.id))
        .delete()
        .await?;
    let rows: Vec<Row> = ainkrad_lore::links(&note.body)
        .into_iter()
        .filter(|link| link.title.chars().count() <= MAX_NOTE_TITLE)
        .enumerate()
        .map(|(n, link)| Row {
            from_id: note.id.clone(),
            title: link.title.to_owned(),
            line: link.text.trim().chars().take(PREVIEW).collect(),
            position: i64::try_from(n).unwrap_or(i64::MAX),
        })
        .collect();
    // Four parameters a row, well under Postgres's 65 535 a statement.
    for rows in rows.chunks(10_000) {
        db::query!(
            "INSERT INTO note_links (from_id, title, line, position) VALUES {...rows(from_id, title, line, position)}
             ON CONFLICT (from_id, title_key) DO NOTHING"
        )
        .insert()
        .await?;
    }
    Ok(())
}

#[derive(db::FromRow)]
struct Count {
    id: String,
    n: i64,
}

/// How many live notes (other than itself) link to each of `notes`.
async fn linked_counts(notes: &[Note]) -> laravel::Result<HashMap<String, u32>> {
    let ids: Vec<&str> = notes.iter().map(|n| n.id.as_str()).collect();
    if ids.is_empty() {
        return Ok(HashMap::new());
    }
    let counts = db::query!(
        "SELECT n.id, COUNT(DISTINCT l.from_id) AS n FROM notes n
         JOIN note_links l ON l.title_key = lower(n.title)
         JOIN notes f ON f.id = l.from_id AND f.deleted_at IS NULL AND f.id <> n.id
         WHERE n.id IN ({...ids}) GROUP BY n.id"
    )
    .select_as::<Count>()
    .await?;
    Ok(counts
        .into_iter()
        .map(|c| (c.id, u32::try_from(c.n).unwrap_or(u32::MAX)))
        .collect())
}

/// Notes as lists show them, in the order given.
pub async fn summaries(notes: &[Note]) -> laravel::Result<Vec<api::NoteSummary>> {
    let counts = linked_counts(notes).await?;
    Ok(notes
        .iter()
        .map(|n| n.to_summary(counts.get(&n.id).copied().unwrap_or(0)))
        .collect())
}

#[derive(db::FromRow)]
struct Target {
    key: String,
    id: String,
}

/// The live note each lowercase title opens: the newest-changed of that title.
pub async fn targets(keys: &[String]) -> laravel::Result<HashMap<String, String>> {
    if keys.is_empty() {
        return Ok(HashMap::new());
    }
    let rows = db::query!(
        "SELECT DISTINCT ON (lower(title)) lower(title) AS key, id FROM notes
         WHERE deleted_at IS NULL AND lower(title) IN ({...keys})
         ORDER BY lower(title), updated_at DESC"
    )
    .select_as::<Target>()
    .await?;
    Ok(rows.into_iter().map(|t| (t.key, t.id)).collect())
}

#[derive(db::FromRow)]
struct Out {
    title: String,
    title_key: String,
}

/// A note with its body and links, as reads and writes answer.
pub async fn full(note: &Note) -> laravel::Result<api::Note> {
    let summary = summaries(std::slice::from_ref(note)).await?.remove(0);
    let links = db::query!(
        "SELECT title, title_key FROM note_links WHERE from_id = {note.id} ORDER BY position"
    )
    .select_as::<Out>()
    .await?;
    let keys: Vec<String> = links.iter().map(|l| l.title_key.clone()).collect();
    let targets = targets(&keys).await?;
    Ok(api::Note {
        summary,
        body: note.body.clone(),
        links_out: links
            .into_iter()
            .map(|l| api::NoteLink {
                note_id: targets.get(&l.title_key).cloned().map(Into::into),
                title: l.title,
            })
            .collect(),
        merged_from: None,
    })
}

/// The note, live or trashed.
pub async fn find(id: &str) -> laravel::Result<Note> {
    Note::find(id)
        .await?
        .ok_or_else(|| problem(404, "Note not found."))
}

/// Says `kind` about a note.
async fn announce(kind: &str, note: &Note, device: Option<&str>) -> laravel::Result<()> {
    event_log::append(kind, &note.id, note.to_ref(device)).await?;
    Ok(())
}
