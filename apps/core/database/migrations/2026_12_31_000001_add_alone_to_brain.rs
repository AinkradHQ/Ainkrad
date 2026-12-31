use laravel::db::AnyTransaction;

/// What the Brain needs to work without the person (`crate::brain::remind`,
/// `crate::brain::suggest`): which memories each session was offered for its prompts and which
/// of them matched one, a memory's archive, the change a kept suggestion made (so a spot check
/// that says no can take it back), and whether a prompt's sender saw the person type it.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("brain_matches", |table| {
            table.string("session_id");
            table.string("memory_id").index();
            // When a prompt of the session was told it; null while none was.
            table.timestamp("matched_at").nullable();
            table.primary(["session_id", "memory_id"]);
            table.foreign(["session_id"]).references("sessions", ["id"]).cascade_on_delete();
            table.foreign(["memory_id"]).references("memories", ["id"]).cascade_on_delete();
        })
        .await?;
    tx.schema()
        .alter("memories", |table| {
            table.timestamp("archived_at").nullable();
        })
        .await?;
    tx.schema()
        .alter("brain_suggestions", |table| {
            table.big_integer("change_id").nullable();
        })
        .await?;
    // False for the prompts from before this, and for a sender that doesn't say so (the CLI):
    // their text may hold pasted words, so nothing of it is saved without the person.
    tx.schema()
        .alter("brain_prompts", |table| {
            table.boolean("typed").default(false);
        })
        .await
}
