use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("devices", |table| {
            // A machine's memory right now, from its heartbeat: the pick prefers one that has some.
            table.integer("free_memory_mb").nullable();
            table.boolean("low_memory").nullable();
        })
        .await?;
    tx.schema()
        .alter("sessions", |table| {
            // Since when it has been working without a pause.
            table.timestamp("working_since").nullable();
        })
        .await
}
