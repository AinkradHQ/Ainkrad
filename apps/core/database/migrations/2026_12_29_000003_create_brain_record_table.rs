use laravel::db::AnyTransaction;

/// The Brain's record: what was said in every AI Session, one row a message, ready to search
/// (`crate::brain::record` fills it from `session_updates`). `seq` is the session update a row
/// starts at; `sessions.recorded_through` is the turn end the record has reached, where indexing
/// goes on. A prompt with pasted parts is two rows of one `seq`: what was typed, and
/// what was pasted. Search is a stored `tsvector` in which the person's own words weigh most,
/// then the agent's, with a GIN index. The vectors that search by meaning aren't made here: they
/// need the pgvector extension, which a server may gain later, so `crate::brain::meaning` makes
/// their table (`brain_meaning`) when it can.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("brain_record", |table| {
            table.string("session_id");
            table.foreign(["session_id"]).references("sessions", ["id"]).cascade_on_delete();
            table.big_integer("seq");
            // typed, pasted, agent, tool, file or fetched.
            table.string("origin");
            table.primary(["session_id", "seq", "origin"]);
            table.timestamp("at");
            // At most 100 000 characters: a tsvector holds at most 1 MB.
            table.text("body");
            // A typed row that says again what an earlier session's typed row said: that row.
            table.string("repeats_session_id").nullable();
            table.big_integer("repeats_seq").nullable();
        })
        .await?;
    tx.schema()
        .alter("sessions", |table| {
            table.big_integer("recorded_through").default(0);
        })
        .await?;
    for sql in [
        "ALTER TABLE brain_record ADD COLUMN search tsvector GENERATED ALWAYS AS (setweight(to_tsvector('english', body), (CASE origin WHEN 'typed' THEN 'A' WHEN 'agent' THEN 'B' ELSE 'C' END)::\"char\")) STORED",
        "CREATE INDEX brain_record_search_index ON brain_record USING gin (search)",
    ] {
        tx.query(sql).statement().await?;
    }
    Ok(())
}
