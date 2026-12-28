use laravel::db::AnyTransaction;

/// The host a terminal is an ssh session to: its host's recent sessions.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("terminals", |table| {
            table.string("host_id").nullable().index();
        })
        .await
}
