//! Folders: one level. Deleting one hides it and trashes its notes, so its Undo brings both back.

use ainkrad_protocol::api;
use ainkrad_protocol::ids::NoteFolderId;
use laravel::db;
use laravel::model::{create, update};
use laravel::time::Timestamp;
use laravel::validation::InvalidInput;
use serde_json::json;

use super::announce as announce_note;
use crate::event_log;
use crate::http::errors::problem;
use crate::models::{Note, NoteFolder};

#[derive(db::FromRow)]
struct Count {
    folder_id: String,
    n: i64,
}

/// Every live folder by position, with its live notes counted.
pub async fn list() -> laravel::Result<Vec<api::NoteFolder>> {
    super::seed::seed().await?;
    let folders = NoteFolder::query()
        .filter(NoteFolder::deleted_at.is_null())
        .order_by(NoteFolder::position)
        .get()
        .await?;
    let counts = db::query!(
        "SELECT folder_id, COUNT(*) AS n FROM notes
         WHERE deleted_at IS NULL AND folder_id IS NOT NULL GROUP BY folder_id"
    )
    .select_as::<Count>()
    .await?;
    let count = |id: &str| {
        (counts.iter().find(|c| c.folder_id == id))
            .map_or(0, |c| u32::try_from(c.n).unwrap_or(u32::MAX))
    };
    Ok(folders.iter().map(|f| f.to_api(count(&f.id))).collect())
}

/// One folder as the API shows it.
pub async fn show(folder: &NoteFolder) -> laravel::Result<api::NoteFolder> {
    let n = Note::query()
        .filter(Note::folder_id.eq(&folder.id) & Note::deleted_at.is_null())
        .count()
        .await?;
    Ok(folder.to_api(u32::try_from(n).unwrap_or(u32::MAX)))
}

/// 422 when another live folder (not `me`) has this name, in any case.
async fn name_free(name: &str, me: Option<&str>) -> laravel::Result<()> {
    let me = me.unwrap_or("");
    let taken = db::query!(
        "SELECT name FROM note_folders WHERE deleted_at IS NULL AND lower(name) = lower({name}) AND id <> {me}"
    )
    .scalar::<String>()
    .await?;
    if let Some(taken) = taken {
        let mut errors = InvalidInput::new();
        errors.add("name", format!("Another folder is called {taken}."));
        return Err(errors.into());
    }
    Ok(())
}

fn raced(error: laravel::Error) -> laravel::Error {
    if db::is_unique_violation(&error) {
        problem(409, "Another folder took that name just now: pick another.")
    } else {
        error
    }
}

/// Adds a folder (last when no position is given) and says `note_folder.created`.
pub async fn create(name: String, position: Option<i32>) -> laravel::Result<api::NoteFolder> {
    super::seed::seed().await?;
    name_free(&name, None).await?;
    db::transaction(async |_| {
        let position = match position {
            Some(p) => p,
            None => db::query!("SELECT COALESCE(MAX(position), -1) + 1 FROM note_folders")
                .scalar::<i32>()
                .await?
                .unwrap_or(0),
        };
        let folder = create!(NoteFolder {
            id: String::from(NoteFolderId::generate()),
            name: name.clone(),
            position: position,
        })
        .await?;
        announce("note_folder.created", &folder).await?;
        show(&folder).await
    })
    .await
    .map_err(raced)
}

/// Renames or moves a folder and says `note_folder.updated`.
pub async fn edit(
    mut folder: NoteFolder,
    name: Option<String>,
    position: Option<i32>,
) -> laravel::Result<api::NoteFolder> {
    if let Some(name) = &name {
        name_free(name, Some(&folder.id)).await?;
    }
    db::transaction(async |_| {
        let name = name.unwrap_or_else(|| folder.name.clone());
        let position = position.unwrap_or(folder.position);
        if name != folder.name || position != folder.position {
            update!(folder {
                name: name,
                position: position
            })
            .await?;
            announce("note_folder.updated", &folder).await?;
        }
        show(&folder).await
    })
    .await
    .map_err(raced)
}

/// Hides a folder and trashes its live notes, with one time stamp so restore finds them.
/// Retried on a deadlock.
pub async fn delete(folder: NoteFolder) -> laravel::Result<()> {
    if folder.kind.is_some() {
        return Err(problem(409, "Daily and Templates can't be deleted."));
    }
    let id = folder.id;
    db::transaction_with_attempts(3, async |_| {
        // Under the folder's lock, a note moved into it meanwhile can't escape the trash.
        let Some(mut folder) = NoteFolder::query()
            .filter(NoteFolder::id.eq(&id))
            .lock_for_update()
            .first()
            .await?
            .filter(|f| f.deleted_at.is_none())
        else {
            return Ok(());
        };
        let at = laravel::now().timestamp();
        let notes = Note::query()
            .filter(Note::folder_id.eq(&folder.id) & Note::deleted_at.is_null())
            .get()
            .await?;
        for mut note in notes {
            update!(note {
                deleted_at: Some(at)
            })
            .await?;
            announce_note("note.trashed", &note, None).await?;
        }
        update!(folder {
            deleted_at: Some(at)
        })
        .await?;
        announce("note_folder.deleted", &folder).await
    })
    .await
}

/// Brings back a deleted folder and the notes trashed with it.
pub async fn restore(mut folder: NoteFolder) -> laravel::Result<api::NoteFolder> {
    let Some(at) = folder.deleted_at else {
        return show(&folder).await;
    };
    db::transaction(async |_| {
        update!(folder {
            deleted_at: None::<Timestamp>
        })
        .await?;
        announce("note_folder.restored", &folder).await?;
        let notes = Note::query()
            .filter(Note::folder_id.eq(&folder.id) & Note::deleted_at.eq(at))
            .get()
            .await?;
        for mut note in notes {
            update!(note {
                deleted_at: None::<Timestamp>
            })
            .await?;
            announce_note("note.restored", &note, None).await?;
        }
        show(&folder).await
    })
    .await
    .map_err(|error| {
        if db::is_unique_violation(&error) {
            problem(
                409,
                "A folder or a today note took its place: rename that first.",
            )
        } else {
            error
        }
    })
}

/// Says `kind` about a folder: its id and name.
pub async fn announce(kind: &str, folder: &NoteFolder) -> laravel::Result<()> {
    let data = json!({ "id": folder.id, "name": folder.name });
    event_log::append(kind, &folder.id, data).await?;
    Ok(())
}
