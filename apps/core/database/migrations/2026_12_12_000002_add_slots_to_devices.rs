use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("devices", |table| {
            // How many sessions a machine runs at once, from its last hello.
            table.integer("slots").nullable();
        })
        .await
}
