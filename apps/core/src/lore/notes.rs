//! Saving a note (with the 3-way merge of a stale base), Trash, and History.

use ainkrad_lore::Merge;
use ainkrad_protocol::api::{self, ErrorBody, ErrorCode};
use laravel::db;
use laravel::model::update;
use laravel::time::Timestamp;
use laravel::time::civil::Date;

use super::{By, Draft, announce, derive, full, index_links, record};
use crate::event_log;
use crate::http::errors::problem;
use crate::models::{Note, NoteFolder};

/// A save, as sent: `None` leaves a field as it is.
#[derive(Clone)]
pub struct Edit {
    pub base_version: Option<u64>,
    pub title: Option<String>,
    pub body: Option<String>,
    /// `Some(None)` takes it out of its folder.
    pub folder_id: Option<Option<String>>,
    pub pinned: Option<bool>,
}

/// What a save came to.
pub enum Saved {
    Note(Box<api::Note>),
    Conflict(Box<api::NoteConflict>),
}

#[derive(db::FromRow)]
struct Version {
    title: String,
    body: String,
}

async fn version_text(id: &str, n: i64) -> laravel::Result<Option<Version>> {
    db::query!("SELECT title, body FROM note_versions WHERE note_id = {id} AND n = {n}")
        .select_one_as::<Version>()
        .await
}

/// The heading above line `at` of `text`.
fn section(text: &str, at: usize) -> Option<String> {
    let heading = text
        .lines()
        .take(at + 1)
        .filter(|l| l.starts_with('#'))
        .last()?;
    Some(heading.trim_start_matches('#').trim().to_owned()).filter(|s| !s.is_empty())
}

/// The live note, locked for the rest of the transaction.
async fn locked(id: &str) -> laravel::Result<Note> {
    let note = Note::query()
        .filter(Note::id.eq(id))
        .lock_for_update()
        .first()
        .await?
        .ok_or_else(|| problem(404, "Note not found."))?;
    if note.deleted_at.is_some() {
        return Err(problem(409, "This note is in Trash: restore it first."));
    }
    Ok(note)
}

/// Saves an edit under the note's row lock. A stale `base_version` merges; overlapping lines
/// come back as a conflict, with nothing saved. Retried on a deadlock.
pub async fn edit(id: &str, edit: Edit, by: &By) -> laravel::Result<Saved> {
    db::transaction_with_attempts(3, async |_| {
        let mut note = locked(id).await?;
        let before = note.body.clone();
        let (mut title, mut body, mut merged_from) = (note.title.clone(), note.body.clone(), None);
        if edit.title.is_some() || edit.body.is_some() {
            let base = i64::try_from(edit.base_version.unwrap_or(0)).unwrap_or(i64::MAX);
            if base < 1 || base > note.version {
                return Err(problem(409, "This note changed since: reload it."));
            }
            if base == note.version {
                title = edit.title.clone().unwrap_or(title);
                body = edit.body.clone().unwrap_or(body);
            } else {
                let base_text = version_text(&note.id, base)
                    .await?
                    .ok_or_else(|| problem(409, "This note changed since: reload it."))?;
                // Both renamed it, differently: the head's name must not vanish unseen.
                let mut renamed = None;
                if let Some(sent) = edit.title.clone().filter(|t| *t != base_text.title) {
                    if note.title != base_text.title && note.title != sent {
                        renamed = Some(api::TitleConflict {
                            base: base_text.title.clone(),
                            head: note.title.clone(),
                            yours: sent.clone(),
                        });
                    }
                    title = sent;
                }
                let mut regions = Vec::new();
                if let Some(sent) = &edit.body {
                    // A diff is CPU work, bounded by ainkrad_lore::EDIT_BUDGET: off the runtime.
                    let (b, h, y) = (base_text.body.clone(), note.body.clone(), sent.clone());
                    let merged =
                        laravel::task::spawn_blocking(move || ainkrad_lore::merge(&b, &h, &y))
                            .await?;
                    match merged {
                        Merge::Clean {
                            text,
                            head_lines,
                            head_at,
                        } => {
                            if head_lines > 0 {
                                merged_from = Some(api::MergedFrom {
                                    version: note.version.unsigned_abs(),
                                    device: note.updated_by.clone().unwrap_or_default(),
                                    at: note.updated_at,
                                    lines: head_lines,
                                    section: head_at.and_then(|at| section(&text, at)),
                                });
                            }
                            body = text;
                        }
                        Merge::Overlap(overlap) => regions = overlap,
                    }
                }
                if renamed.is_some() || !regions.is_empty() {
                    let yours = edit.body.as_deref().unwrap_or(&note.body);
                    let clash = conflict(&note, base, yours, regions, renamed, &by.name).await?;
                    return Ok(Saved::Conflict(Box::new(clash)));
                }
            }
        }
        let mut changed = false;
        if title != note.title || body != note.body {
            let derived = derive(&body);
            let version = note.version + 1;
            update!(note {
                title: title,
                body: body,
                preview: derived.preview,
                word_count: derived.word_count,
                tasks_done: derived.tasks_done,
                tasks_total: derived.tasks_total,
                version: version,
                updated_by: Some(by.name.clone())
            })
            .await?;
            let kind = if merged_from.is_some() {
                "merged"
            } else {
                "edited"
            };
            record(&note, kind, by, &before).await?;
            if note.body != before {
                index_links(&note).await?;
            }
            changed = true;
        }
        if let Some(folder_id) = edit.folder_id.clone().filter(|f| *f != note.folder_id) {
            update!(note {
                folder_id: folder_id
            })
            .await?;
            changed = true;
        }
        if let Some(pinned) = edit.pinned.filter(|p| *p != note.pinned) {
            update!(note { pinned: pinned }).await?;
            changed = true;
        }
        if changed {
            announce("note.updated", &note, Some(&by.name)).await?;
        }
        let mut shown = full(&note).await?;
        shown.merged_from = merged_from;
        Ok(Saved::Note(Box::new(shown)))
    })
    .await
}

async fn conflict(
    note: &Note,
    base: i64,
    yours: &str,
    regions: Vec<ainkrad_lore::Region>,
    title: Option<api::TitleConflict>,
    me: &str,
) -> laravel::Result<api::NoteConflict> {
    let who = note.updated_by.as_deref().filter(|w| *w != me);
    let what = if regions.is_empty() {
        "renamed this note too: pick a title"
    } else {
        "changed the same lines: pick which to keep"
    };
    let message = match who {
        Some(who) => format!("{who} {what}."),
        None => format!("Another save {what}."),
    };
    Ok(api::NoteConflict {
        error: ErrorBody {
            code: ErrorCode::Conflict,
            message,
            fields: None,
        },
        conflict: api::Conflict {
            base_version: base.unsigned_abs(),
            head: full(note).await?,
            yours: yours.to_owned(),
            title,
            regions: regions
                .into_iter()
                .map(|r| {
                    // The whole note (past the edit budget): `head.body` and `yours` already
                    // carry it, so the region doesn't send it twice more.
                    let whole = r.head == note.body && r.yours == yours;
                    let (base, head, yours) = match whole {
                        true => (String::new(), String::new(), String::new()),
                        false => (r.base, r.head, r.yours),
                    };
                    api::ConflictRegion {
                        line: u32::try_from(r.line).unwrap_or(u32::MAX),
                        base,
                        head,
                        yours,
                    }
                })
                .collect(),
        },
    })
}

/// Moves a note to Trash and says `note.trashed`.
pub async fn trash(mut note: Note) -> laravel::Result<()> {
    if note.deleted_at.is_some() {
        return Ok(());
    }
    db::transaction(async |_| {
        update!(note {
            deleted_at: Some(laravel::now().timestamp())
        })
        .await?;
        announce("note.trashed", &note, None).await
    })
    .await
}

/// Takes a note out of Trash, its folder too when that was deleted.
pub async fn restore(mut note: Note) -> laravel::Result<api::Note> {
    if note.deleted_at.is_none() {
        return full(&note).await;
    }
    db::transaction(async |_| {
        if let Some(folder) = &note.folder_id
            && let Some(mut folder) = NoteFolder::find(folder.as_str()).await?
            && folder.deleted_at.is_some()
        {
            update!(folder {
                deleted_at: None::<Timestamp>
            })
            .await?;
            super::folders::announce("note_folder.restored", &folder).await?;
        }
        // A newer today note holds its day: it comes back as an ordinary note.
        if let Some(day) = note.day
            && Note::query()
                .filter(Note::day.eq(day) & Note::deleted_at.is_null() & Note::id.ne(&note.id))
                .exists()
                .await?
        {
            update!(note { day: None::<Date> }).await?;
        }
        update!(note {
            deleted_at: None::<Timestamp>
        })
        .await?;
        announce("note.restored", &note, None).await?;
        full(&note).await
    })
    .await
    .map_err(|error| {
        if db::is_unique_violation(&error) {
            problem(
                409,
                "Its folder can't come back while another live folder has the same name.",
            )
        } else {
            error
        }
    })
}

/// Deletes a trashed note forever, with its versions and links.
pub async fn delete_forever(note: Note) -> laravel::Result<()> {
    if note.deleted_at.is_none() {
        return Err(problem(409, "Move the note to Trash first."));
    }
    db::transaction(async |_| gone(note).await).await
}

async fn gone(note: Note) -> laravel::Result<()> {
    let (id, title) = (note.id.clone(), note.title.clone());
    note.delete().await?;
    let data = serde_json::json!({ "id": id, "title": title });
    event_log::append("note.deleted", &id, data).await?;
    Ok(())
}

/// Deletes every trashed note forever.
pub async fn empty_trash() -> laravel::Result<u32> {
    db::transaction(async |_| {
        let trashed = Note::query()
            .filter(Note::deleted_at.is_not_null())
            .lock_for_update()
            .get()
            .await?;
        let n = u32::try_from(trashed.len()).unwrap_or(u32::MAX);
        for note in trashed {
            gone(note).await?;
        }
        Ok(n)
    })
    .await
}

/// A copy in the same folder, at version 1.
pub async fn duplicate(note: &Note, by: &By) -> laravel::Result<Note> {
    let title = super::clipped(&format!("{} copy", note.title));
    let draft = Draft {
        title,
        body: note.body.clone(),
        folder_id: note.folder_id.clone(),
        pinned: false,
        day: None,
        role: None,
    };
    super::create(draft, by).await
}

#[derive(db::FromRow)]
struct VersionRow {
    n: i64,
    at: Timestamp,
    device: String,
    device_id: Option<String>,
    session_id: Option<String>,
    kind: String,
    title: String,
    words_added: i32,
    words_removed: i32,
    body: Option<String>,
}

impl VersionRow {
    fn to_api(&self) -> api::NoteVersion {
        api::NoteVersion {
            n: self.n.unsigned_abs(),
            at: self.at,
            device: self.device.clone(),
            device_id: self.device_id.clone().map(Into::into),
            session_id: self.session_id.clone().map(Into::into),
            kind: match self.kind.as_str() {
                "created" => api::VersionKind::Created,
                "merged" => api::VersionKind::Merged,
                "restored" => api::VersionKind::Restored,
                "edited" => api::VersionKind::Edited,
                other => api::VersionKind::Other(other.to_owned()),
            },
            title: self.title.clone(),
            words_added: self.words_added.unsigned_abs(),
            words_removed: self.words_removed.unsigned_abs(),
        }
    }
}

/// Every version, newest first, without bodies. A device that is gone keeps its name; a deleted session's id is
/// left out.
pub async fn versions(note: &Note) -> laravel::Result<Vec<api::NoteVersion>> {
    let rows = db::query!(
        "SELECT v.n, v.at, v.device, d.id AS device_id, s.id AS session_id, v.kind, v.title, v.words_added, v.words_removed, NULL AS body
         FROM note_versions v LEFT JOIN devices d ON d.id = v.device_id
              LEFT JOIN sessions s ON s.id = v.session_id AND s.deleted_at IS NULL
         WHERE v.note_id = {note.id} ORDER BY v.n DESC"
    )
    .select_as::<VersionRow>()
    .await?;
    Ok(rows.iter().map(VersionRow::to_api).collect())
}

/// One version with its body.
pub async fn version(note: &Note, n: u64) -> laravel::Result<api::NoteVersionBody> {
    let n = i64::try_from(n).unwrap_or(i64::MAX);
    let row = db::query!(
        "SELECT v.n, v.at, v.device, d.id AS device_id, s.id AS session_id, v.kind, v.title, v.words_added, v.words_removed, v.body
         FROM note_versions v LEFT JOIN devices d ON d.id = v.device_id
              LEFT JOIN sessions s ON s.id = v.session_id AND s.deleted_at IS NULL
         WHERE v.note_id = {note.id} AND v.n = {n}"
    )
    .select_one_as::<VersionRow>()
    .await?
    .ok_or_else(|| problem(404, "That version isn't kept."))?;
    Ok(api::NoteVersionBody {
        version: row.to_api(),
        body: row.body.unwrap_or_default(),
    })
}

/// Puts version `n` back as a new version; the current one stays in History.
pub async fn restore_version(id: &str, n: u64, by: &By) -> laravel::Result<api::Note> {
    db::transaction(async |_| {
        let mut note = locked(id).await?;
        let old = version_text(&note.id, i64::try_from(n).unwrap_or(i64::MAX))
            .await?
            .ok_or_else(|| problem(404, "That version isn't kept."))?;
        if old.title == note.title && old.body == note.body {
            return full(&note).await;
        }
        let before = note.body.clone();
        let derived = derive(&old.body);
        let version = note.version + 1;
        update!(note {
            title: old.title,
            body: old.body,
            preview: derived.preview,
            word_count: derived.word_count,
            tasks_done: derived.tasks_done,
            tasks_total: derived.tasks_total,
            version: version,
            updated_by: Some(by.name.clone())
        })
        .await?;
        record(&note, "restored", by, &before).await?;
        index_links(&note).await?;
        announce("note.updated", &note, Some(&by.name)).await?;
        full(&note).await
    })
    .await
}
