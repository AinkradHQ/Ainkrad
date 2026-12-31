use laravel::db::AnyTransaction;

/// What keeps a memory correct (`crate::brain::recheck`): the file its words name that an AI
/// Session changed since the person last looked at it, how often they stood by it, and the
/// memory for every project it is told in place of in its own project. A suggestion carries
/// that last one until it is kept.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("memories", |table| {
            // As long as a memory's own words may be.
            table.text("recheck_file").nullable();
            table.timestamp("recheck_at").nullable();
            // Times the person said it again, or said it still holds.
            table.big_integer("confirmed").default(0);
            table.string("instead_of").nullable();
        })
        .await?;
    tx.schema()
        .alter("brain_suggestions", |table| {
            table.string("instead_of").nullable();
        })
        .await?;
    // When Core got a row, by the database's clock like a memory's `updated_at`: a machine's
    // clock (`at`) can't say whether a change came before or after the person looked at a
    // memory. The wall clock, as `now()` stands still inside a transaction. Unknown for the rows
    // from before this.
    tx.schema()
        .alter("session_updates", |table| {
            table.timestamp("received_at").nullable();
        })
        .await?;
    tx.query("ALTER TABLE session_updates ALTER COLUMN received_at SET DEFAULT clock_timestamp()")
        .statement()
        .await?;
    Ok(())
}
