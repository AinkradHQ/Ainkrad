use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("session_updates", |table| {
            table.string("session_id");
            table.big_integer("seq");
            table.timestamp("at");
            table.string("kind");
            table.jsonb("data");
            table.primary(["session_id", "seq"]);
        })
        .await
}
