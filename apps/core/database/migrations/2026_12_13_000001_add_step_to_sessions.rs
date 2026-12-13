use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("sessions", |table| {
            // What it is doing right now (its latest tool call's title), while it works.
            table.string("step").nullable();
            // The tool call that set it, so a parallel call's update can't rename it.
            table.string("step_call").nullable();
        })
        .await
}
