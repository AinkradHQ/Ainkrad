use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("logins", |table| {
            // One row per agent (`claude`, `codex`, …).
            table.string("name").primary();
            table.string("kind");
            // The login itself, encrypted with APP_KEY (laravel::crypt).
            table.text("value");
            table.big_integer("version");
            // Devices are revoked, never deleted, so this always names one.
            table.string("updated_by");
            table.foreign(["updated_by"]).references("devices", ["id"]);
            table.timestamps();
        })
        .await
}
