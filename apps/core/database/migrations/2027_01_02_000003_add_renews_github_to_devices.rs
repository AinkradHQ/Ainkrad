use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("devices", |table| {
            // The machine can take a new GitHub token while a session runs, from its last hello.
            table.boolean("renews_github").nullable();
        })
        .await
}
