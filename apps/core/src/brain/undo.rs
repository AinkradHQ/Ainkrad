//! Taking back a change to a memory: the last one made to it, from the log of changes.

use ainkrad_protocol::api;
use laravel::db;

use super::memories::{restore, set_deleted, told_apps, twice, write};
use crate::http::errors::problem;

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
