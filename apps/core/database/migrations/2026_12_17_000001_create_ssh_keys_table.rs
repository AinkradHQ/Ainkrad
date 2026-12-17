use laravel::db::AnyTransaction;

/// SSH keys for hosts. The private half is encrypted with APP_KEY (laravel::crypt) and only
/// ever leaves Core inside a `term.open`.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("ssh_keys", |table| {
            table.string("id").primary();
            table.string("name").unique();
            table.string("kind");
            table.text("public_key");
            table.string("fingerprint");
            table.boolean("encrypted").default(false);
            table.text("private_key");
            table.timestamps();
        })
        .await
}
