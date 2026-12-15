use laravel::db::AnyTransaction;

/// Terminals: metadata only. Their output is never stored, and neither are the titles their
/// shells set (typed commands): `title` is the folder's label or a person's name.
///
/// It replaces two earlier migrations from before the feature shipped, which stored shell
/// titles. On a database that ran them it starts the table over and drops the terminal events
/// that carried those titles; a terminal still running is closed by its machine's next hello.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    // The drop and the event delete below only matter on a database that ran the pre-merge
    // migrations; on a new one they change nothing.
    tx.schema().drop_if_exists("terminals").await?;
    tx.schema()
        .create("terminals", |table| {
            table.string("id").primary();
            table.string("runner_id").index();
            table.jsonb("folder");
            table.string("title");
            // A person named it: the shell's title is no longer shown over the name.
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
        .await?;
    laravel::db::query!("DELETE FROM events WHERE kind LIKE 'terminal.%'")
        .delete()
        .await?;
    Ok(())
}
