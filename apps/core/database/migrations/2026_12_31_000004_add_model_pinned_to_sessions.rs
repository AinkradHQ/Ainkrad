use laravel::db::AnyTransaction;

/// The person chose the session's model: Auto never moves it (`crate::decisions::session_model`).
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("sessions", |table| {
            table.boolean("model_pinned").default(false);
        })
        .await
}
