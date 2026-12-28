use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("logins", |table| {
            // Facts that aren't secret, such as the GitHub username and scopes.
            table.jsonb("meta").nullable();
        })
        .await
}
