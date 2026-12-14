use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("terminals", |table| {
            // Renamed by a person: the title its shell sets no longer replaces the name.
            table.boolean("renamed").default(false);
        })
        .await
}
