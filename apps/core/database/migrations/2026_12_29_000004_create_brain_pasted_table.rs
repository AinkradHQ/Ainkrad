use laravel::db::AnyTransaction;

/// The parts of a prompt that were pasted, as the app that sent it marked them: `ranges` is a
/// JSON list of `[start, end)` character positions in the prompt whose SHA-256 is `hash`. Kept
/// by Core when the prompt arrives, so a machine never has to carry it; `crate::brain::record`
/// reads it when the prompt's turn is indexed, to keep what was pasted apart from what was typed.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("brain_pasted", |table| {
            table.string("session_id");
            table.foreign(["session_id"]).references("sessions", ["id"]).cascade_on_delete();
            table.string("hash");
            table.primary(["session_id", "hash"]);
            table.jsonb("ranges");
        })
        .await
}
