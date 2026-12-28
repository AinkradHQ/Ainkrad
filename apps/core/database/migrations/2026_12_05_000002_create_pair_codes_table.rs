use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("pair_codes", |table| {
            table.string("code_hash").primary();
            table.enumeration("kind", ["app", "runner"]);
            table.timestamp("expires_at");
            table.timestamp("used_at").nullable();
            table.string("created_by").nullable();
            table.foreign(["created_by"]).references("devices", ["id"]).null_on_delete();
        })
        .await
}
