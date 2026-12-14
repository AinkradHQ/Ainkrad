use laravel::db::AnyTransaction;

/// `step_call` was added to the 2026-12-13 step migration after some dev databases had already run that migration
/// without it. Adds it where it is missing; a no-op everywhere else.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.query("ALTER TABLE sessions ADD COLUMN IF NOT EXISTS step_call varchar(255)")
        .statement()
        .await?;
    Ok(())
}
