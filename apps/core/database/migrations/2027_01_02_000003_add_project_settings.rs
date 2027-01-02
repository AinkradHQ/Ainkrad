use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("projects", |table| {
            // The base branch of every repo without its own; null while each uses its default.
            table.string("base_branch").nullable();
            // Null: whatever the app that starts a session sends (Settings → Projects).
            // "": no prefix.
            table.string("branch_prefix").nullable();
            table.boolean("pr_draft").nullable();
        })
        .await?;
    tx.schema()
        .alter("project_repos", |table| {
            table.string("base_branch").nullable();
        })
        .await?;
    // A project's note: how it works, told to every AI Session there. One to a project.
    tx.schema()
        .alter("memories", |table| {
            table.boolean("note").default(false);
        })
        .await?;
    // A note isn't a sentence said once: it is longer than an index entry can be.
    for sql in [
        "DROP INDEX memories_said_once",
        "CREATE UNIQUE INDEX memories_said_once ON memories (lower(rtrim(body, '.! ')), COALESCE(project_id, '')) WHERE deleted_at IS NULL AND NOT note",
        "CREATE UNIQUE INDEX memories_one_note ON memories (project_id) WHERE note AND deleted_at IS NULL",
    ] {
        tx.query(sql).statement().await?;
    }
    Ok(())
}
