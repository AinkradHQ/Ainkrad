use laravel::db::AnyTransaction;

/// When Core last asked a machine to clean its old workspaces, so the daily clean outlives links
/// and restarts.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("devices", |table| {
            table.timestamp("cleaned_at").nullable();
        })
        .await
}
