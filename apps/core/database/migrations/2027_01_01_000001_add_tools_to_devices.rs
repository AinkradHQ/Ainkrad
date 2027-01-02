use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("devices", |table| {
            // The tools a machine found on its PATH, from its last hello: the Mac says what it lacks.
            table.jsonb("tools").nullable();
        })
        .await
}
