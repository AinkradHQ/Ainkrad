use laravel::db::AnyTransaction;

/// A sentence is kept once per place (a project, or every project), whatever its case and with
/// or without its last full stop. A rule of the table, so adding, changing, undoing and two saves
/// in the same moment all meet it. A deleted memory doesn't count: it can be said again.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.query(
        "CREATE UNIQUE INDEX memories_said_once ON memories (lower(rtrim(body, '.! ')), COALESCE(project_id, ''))
         WHERE deleted_at IS NULL",
    )
    .statement()
    .await?;
    Ok(())
}
