use laravel::db::AnyTransaction;

/// Terminals: metadata only. Their output is never stored, and neither are the titles their
/// shells set (typed commands): `title` is the folder's label or a person's name.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("terminals", |table| {
            table.string("id").primary();
            table.string("runner_id").index();
            table.jsonb("folder");
            table.string("title");
            // A person named it: the shell's title is no longer shown beside the name.
            table.boolean("renamed").default(false);
            // Its folder on the machine, once open.
            table.text("path").nullable();
            table.string("state").index();
            table.string("reason").nullable();
            table.integer("exit_code").nullable();
            table.string("signal").nullable();
            table.text("error").nullable();
            table.timestamp("closes_at").nullable();
            table.timestamp("ended_at").nullable();
            table.timestamps();
        })
        .await
}
