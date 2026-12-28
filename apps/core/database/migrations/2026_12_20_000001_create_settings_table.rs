use laravel::db::AnyTransaction;

/// The owner's settings kept in Core, by key (`lore.ai_access`). A key with no row has its default.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("settings", |table| {
            table.string("key").primary();
            table.jsonb("value");
            table.timestamps();
        })
        .await
}
