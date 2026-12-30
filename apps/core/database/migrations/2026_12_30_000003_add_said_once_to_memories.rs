use laravel::db::AnyTransaction;

/// A sentence is kept once per place (a project, or every project), whatever its case and with
/// or without its last full stop. A rule of the table, so adding, changing, undoing and two saves
/// in the same moment all meet it. A deleted memory doesn't count: it can be said again.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    // Copies saved before the rule would refuse the index: the oldest stays, the others are
    // deleted the way the person deletes one, so nothing is lost.
    tx.query(
        "UPDATE memories SET deleted_at = now() WHERE id IN (
           SELECT id FROM (
             SELECT id, row_number() OVER (
               PARTITION BY lower(rtrim(body, '.! ')), COALESCE(project_id, '') ORDER BY created_at, id
             ) AS copy
             FROM memories WHERE deleted_at IS NULL
           ) kept WHERE copy > 1)",
    )
    .statement()
    .await?;
    tx.query(
        "CREATE UNIQUE INDEX memories_said_once ON memories (lower(rtrim(body, '.! ')), COALESCE(project_id, ''))
         WHERE deleted_at IS NULL",
    )
    .statement()
    .await?;
    Ok(())
}
