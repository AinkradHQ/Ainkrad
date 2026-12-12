use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("sessions", |table| {
            // Put away from the list, still found by search.
            table.timestamp("archived_at").nullable();
            // Gone from every list; kept a while so Undo can bring it back.
            table.timestamp("deleted_at").nullable();
            // The pull request opened from its branch.
            table.text("pr_url").nullable();
            // The model it started with, kept so a start sent again asks for the same one.
            table.string("model").nullable();
        })
        .await
}
