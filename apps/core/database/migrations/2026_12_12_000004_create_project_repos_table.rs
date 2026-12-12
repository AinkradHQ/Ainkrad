use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("project_repos", |table| {
            table.string("id").primary();
            table.string("project_id").index();
            table.text("repo_url");
            table.string("name");
            table.string("default_branch").nullable();
            table.integer("position");
            table.timestamps();
            table.unique(["project_id", "repo_url"]);
            table.unique(["project_id", "name"]);
        })
        .await?;
    // A project so far had at most one repo, on its own row: it becomes the first.
    crate::project_repos::backfill().await
}
