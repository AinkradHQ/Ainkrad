use laravel::db::AnyTransaction;

/// The Brain's memories: the sentences a session is told before its first prompt
/// (`crate::brain::memories`). `project_id` is null for one every session is told. A memory keeps
/// its id for life: changing it writes what it said before to `memory_changes` first, so every
/// version stays, dated, and any change can be undone. A deleted memory stays as a row with
/// `deleted_at`, so it can come back and is never learned again.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("memories", |table| {
            table.string("id").primary();
            // rule, preference, procedure, decision or fact.
            table.string("kind");
            table.text("body");
            table.text("why").nullable();
            table.string("project_id").nullable().index();
            table.foreign(["project_id"]).references("projects", ["id"]).cascade_on_delete();
            // app, cli, session or suggested.
            table.string("via");
            // The prompt it was saved from: a `user` row of `session_updates`.
            table.string("source_session_id").nullable();
            table.big_integer("source_seq").nullable();
            // Sessions that were told it.
            table.big_integer("given").default(0);
            table.timestamp("last_given_at").nullable();
            table.timestamp("deleted_at").nullable();
            table.timestamps();
        })
        .await?;
    tx.schema()
        .create("memory_changes", |table| {
            table.big_increments("id");
            table.string("memory_id").index();
            table.foreign(["memory_id"]).references("memories", ["id"]).cascade_on_delete();
            // add, replace or delete.
            table.string("change");
            // A replace: the kind, body, why and project it had before.
            table.jsonb("before").nullable();
            table.timestamp("at");
            table.timestamp("undone_at").nullable();
        })
        .await?;
    // A memory outlives the session it was said in: it only loses its source.
    tx.query("ALTER TABLE memories ADD FOREIGN KEY (source_session_id) REFERENCES sessions (id) ON DELETE SET NULL")
        .statement()
        .await?;
    Ok(())
}
