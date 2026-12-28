use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("devices", |table| {
            // A machine's memory in MB, from its last hello: the Mac warns about a small one.
            table.integer("memory_mb").nullable();
        })
        .await
}
