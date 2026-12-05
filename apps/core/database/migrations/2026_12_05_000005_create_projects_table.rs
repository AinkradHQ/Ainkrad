use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("projects", |table| {
            table.string("id").primary();
            table.string("name");
            table.text("repo_url").nullable();
            table.string("default_branch").nullable();
            table.string("runner_id").nullable();
            table.timestamps();
            table.timestamp("deleted_at").nullable();
        })
        .await
}
