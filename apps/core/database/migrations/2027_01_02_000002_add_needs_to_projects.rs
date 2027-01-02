use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("projects", |table| {
            // The tools its AI Sessions need (`[String]`): the person's own list, null while they
            // follow what the repos' languages say, which is kept beside it from the last read.
            table.jsonb("needs").nullable();
            table.jsonb("needs_read").nullable();
        })
        .await
}
