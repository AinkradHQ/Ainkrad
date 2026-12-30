use laravel::db::AnyTransaction;

/// What keeps a memory correct (`crate::brain::memories`): the file its words name that an AI
/// Session changed since the person last looked at it, how often they stood by it, and the
/// memory for every project it is told in place of in its own project. A suggestion carries
/// that last one until it is kept.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("memories", |table| {
            table.string("recheck_file").nullable();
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
        .await
}
