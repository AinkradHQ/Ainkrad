use laravel::db::AnyTransaction;

/// The lessons the Brain proposes to keep (`crate::brain::suggest`): a sentence the writer model
/// wrote from a typed row of the record, waiting for the person's answer to its `brain.keep`
/// decision, whose `subject` is the suggestion's id. One that was skipped stays, so the same
/// lesson isn't proposed again. `brain_record.weighed_at` says a typed row was looked at.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("brain_suggestions", |table| {
            table.string("id").primary();
            // The typed row it was written from.
            table.string("session_id").nullable();
            table.big_integer("seq").nullable();
            table.string("project_id").nullable();
            table.foreign(["project_id"]).references("projects", ["id"]).cascade_on_delete();
            // repeat, remember or correction.
            table.string("signal");
            // What the memory would be: its kind, sentence and reason.
            table.string("kind");
            table.text("body");
            table.text("why").nullable();
            // The memory it would replace.
            table.string("replaces").nullable();
            // waiting, kept, skipped or expired.
            table.string("state").index();
            table.timestamps();
        })
        .await?;
    tx.schema()
        .alter("brain_record", |table| {
            table.timestamp("weighed_at").nullable();
        })
        .await?;
    // A suggestion outlives the session it was said in, like a memory.
    tx.query("ALTER TABLE brain_suggestions ADD FOREIGN KEY (session_id) REFERENCES sessions (id) ON DELETE SET NULL")
        .statement()
        .await?;
    Ok(())
}
