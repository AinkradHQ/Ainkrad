use laravel::db::AnyTransaction;

/// A host's stored password, encrypted with APP_KEY (laravel::crypt). Its own table, loaded only
/// to connect, so listing hosts never decrypts one.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("host_passwords", |table| {
            table.string("host_id").primary();
            table.foreign(["host_id"]).references("hosts", ["id"]).cascade_on_delete();
            table.text("password");
            table.timestamps();
        })
        .await
}
