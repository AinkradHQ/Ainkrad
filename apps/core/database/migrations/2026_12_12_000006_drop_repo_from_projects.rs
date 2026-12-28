use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    // Sessions read their repos from project_repos now; the first repo's copy on the project goes.
    tx.schema()
        .alter("projects", |table| {
            table.drop_column("repo_url");
            table.drop_column("default_branch");
        })
        .await
}
