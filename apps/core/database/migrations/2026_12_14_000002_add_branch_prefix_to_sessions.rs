use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("sessions", |table| {
            // Put before every branch name its agent makes, like `ahmed/`.
            table.string("branch_prefix").nullable();
        })
        .await
}
