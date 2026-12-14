use laravel::db::AnyTransaction;

/// Terminals: metadata only. Their output is never stored, here or anywhere.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("terminals", |table| {
            table.string("id").primary();
            table.string("runner_id").index();
            table.jsonb("folder");
            table.string("title");
            table.string("state").index();
            table.string("reason").nullable();
            table.integer("exit_code").nullable();
            table.string("signal").nullable();
            table.text("error").nullable();
            table.timestamp("closes_at").nullable();
            table.timestamp("ended_at").nullable();
            table.timestamps();
        })
        .await
}
