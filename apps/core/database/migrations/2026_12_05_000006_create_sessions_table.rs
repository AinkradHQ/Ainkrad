use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("sessions", |table| {
            table.string("id").primary();
            table.string("project_id").index();
            table.string("runner_id").index();
            table.string("agent");
            table.string("title");
            table.string("state");
            table.string("mode").nullable();
            table.string("branch");
            table.string("base");
            // The first prompt, kept so a start can be sent again when the machine relinks.
            table.text("prompt");
            table.string("acp_session_id").nullable();
            table.jsonb("pending_ask").nullable();
            table.jsonb("usage").nullable();
            table.text("error").nullable();
            table.timestamps();
        })
        .await
}
