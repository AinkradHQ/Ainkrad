use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("sessions", |table| {
            // What it needs from the person once it stopped without finishing: {kind, text}.
            table.jsonb("needs").nullable();
        })
        .await
}
