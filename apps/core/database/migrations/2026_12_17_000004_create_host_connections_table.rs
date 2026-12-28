use laravel::db::AnyTransaction;

/// A host's recent sessions: one row per connect, kept after its terminal is removed. Never any
/// output; the last 50 per host.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("host_connections", |table| {
            table.string("id").primary();
            table.string("host_id").index();
            table.foreign(["host_id"]).references("hosts", ["id"]).cascade_on_delete();
            table.string("runner_id");
            table.string("terminal_id").index();
            table.timestamp("ended_at").nullable();
            table.string("reason").nullable();
            table.integer("exit_code").nullable();
            table.string("signal").nullable();
            table.timestamps();
        })
        .await
}
