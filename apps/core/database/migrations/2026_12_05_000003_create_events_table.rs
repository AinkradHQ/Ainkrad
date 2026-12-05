use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("events", |table| {
            table.big_increments("seq");
            table.timestamp("at").index();
            table.string("kind");
            table.string("subject");
            table.jsonb("data");
        })
        .await
}
