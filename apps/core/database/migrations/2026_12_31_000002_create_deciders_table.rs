use laravel::db::AnyTransaction;

/// The catalog of decision models (`crate::decisions::deciders`): where each one is asked, as
/// which model, and why its last call failed.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("deciders", |table| {
            table.string("id").primary();
            table.string("name");
            // How it is asked: `state`, `input` or `chat`.
            table.string("shape");
            // As long as a handler lets it be (300).
            table.text("address");
            table.string("model");
            // Encrypted with APP_KEY; null: it needs none.
            table.text("key").nullable();
            table.text("failed").nullable();
            table.timestamps();
        })
        .await
}
