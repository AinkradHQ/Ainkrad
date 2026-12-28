use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("sessions", |table| {
            // The project's repos when it started: [{name, url, base, current?}].
            table.jsonb("repos").default("[]");
            // The repo the work is about, by name.
            table.string("focus").nullable();
        })
        .await?;
    // A session so far had its project's first repo only.
    crate::sessions::backfill_repos().await
}
