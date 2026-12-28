use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("sessions", |table| {
            // The branch checked out now; none until the agent makes one.
            table.string("branch").nullable().change();
            // Every branch the session made, each with its pull request: [{name, pr_url?}].
            table.jsonb("branches").default("[]");
        })
        .await?;
    // A session so far had one branch, and maybe its pull request.
    tx.query(
        "UPDATE sessions SET branches = jsonb_build_array(jsonb_strip_nulls(\
         jsonb_build_object('name', branch, 'pr_url', pr_url))) WHERE branch IS NOT NULL",
    )
    .statement()
    .await?;
    tx.schema()
        .alter("sessions", |table| {
            table.drop_column("pr_url");
        })
        .await
}
