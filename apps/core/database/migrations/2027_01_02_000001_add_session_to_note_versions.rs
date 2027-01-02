use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("note_versions", |table| {
            // The AI Session that saved the version, so History can open it.
            table.string("session_id").nullable();
        })
        .await
}
