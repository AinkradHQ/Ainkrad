use laravel::db::AnyTransaction;

/// The kinds of command the person always allows in a project (`crate::permission_rules`): one
/// row per project and kind, with how often it answered a request.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("permission_rules", |table| {
            table.string("id").primary();
            table.string("project_id");
            table.foreign(["project_id"]).references("projects", ["id"]).cascade_on_delete();
            // The command's kind: `gh run view --log`. As long as a handler lets it be (200).
            table.text("kind");
            // The session whose request it was made from; that session may be gone.
            table.string("session_id").nullable();
            table.integer("used");
            table.timestamp("used_at").nullable();
            table.timestamps();
            table.unique(["project_id", "kind"]);
        })
        .await
}
