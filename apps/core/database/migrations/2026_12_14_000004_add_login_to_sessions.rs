use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("sessions", |table| {
            // The agent account it runs on, when Core holds one.
            table.string("login_id").nullable();
            // Chosen by the person: it never switches to another account.
            table.boolean("login_pinned").default(false);
        })
        .await
}
