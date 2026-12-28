use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("devices", |table| {
            table.string("id").primary();
            table.enumeration("kind", ["app", "runner"]);
            table.string("name");
            table.string("platform");
            table.string("token_hash").unique();
            table.string("version").nullable();
            table.timestamp("last_seen_at").nullable();
            table.timestamp("revoked_at").nullable();
            table.timestamps();
        })
        .await
}
