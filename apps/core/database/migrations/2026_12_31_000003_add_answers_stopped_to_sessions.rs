use laravel::db::AnyTransaction;

/// Why none of a session's requests is answered for the person any more
/// (`crate::decisions::permission`): `refused` or `outside`. Null: they can be.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("sessions", |table| {
            table.string("answers_stopped").nullable();
        })
        .await
}
