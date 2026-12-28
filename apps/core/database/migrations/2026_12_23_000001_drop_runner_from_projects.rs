use laravel::db::AnyTransaction;

/// Projects have no machine: Core picks one for each session.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("projects", |table| {
            table.drop_column("runner_id");
        })
        .await
}
