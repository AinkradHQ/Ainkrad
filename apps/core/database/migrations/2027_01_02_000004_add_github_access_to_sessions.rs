use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("sessions", |table| {
            // What the session's job reaches GitHub with, in a sentence for the person.
            table.text("github_access").nullable();
        })
        .await
}
