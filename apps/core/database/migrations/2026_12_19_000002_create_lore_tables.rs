use laravel::db::AnyTransaction;

/// Lore: notes, their one-level folders, every saved version (with the device that saved it) and
/// each note's wikilinks, re-read on every save. Search is an expression GIN index over title
/// (weight A) and body (weight B); `pg_trgm` finds titles by likeness.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.query("CREATE EXTENSION IF NOT EXISTS pg_trgm")
        .statement()
        .await?;
    tx.schema()
        .create("note_folders", |table| {
            table.string("id").primary();
            table.string("name").length(100);
            // daily or templates: seeded, never deleted. NULL for an ordinary folder.
            table.string("kind").nullable().unique();
            table.integer("position");
            // Hidden until restored (a folder delete's Undo).
            table.timestamp("deleted_at").nullable();
            table.timestamps();
        })
        .await?;
    tx.schema()
        .create("notes", |table| {
            table.string("id").primary();
            table.string("folder_id").nullable().index();
            table.foreign(["folder_id"]).references("note_folders", ["id"]);
            table.string("title").length(200);
            table.text("body");
            table.text("preview");
            table.boolean("pinned").default(false);
            table.big_integer("version");
            table.integer("word_count");
            table.integer("tasks_done");
            table.integer("tasks_total");
            // A today note's day.
            table.date("day").nullable();
            // The device that saved the newest version, by name.
            table.string("updated_by").nullable();
            table.timestamp("deleted_at").nullable();
            table.timestamps();
            table.index(["updated_at"]);
        })
        .await?;
    tx.schema()
        .create("note_versions", |table| {
            table.string("note_id");
            table.foreign(["note_id"]).references("notes", ["id"]).cascade_on_delete();
            table.big_integer("n");
            table.primary(["note_id", "n"]);
            // created, edited, merged or restored.
            table.string("kind");
            table.string("title").length(200);
            table.text("body");
            // The device by name as it was then; its id, until the device row goes.
            table.string("device");
            table.string("device_id").nullable();
            table.integer("words_added");
            table.integer("words_removed");
            table.timestamp("at");
        })
        .await?;
    tx.schema()
        .create("note_links", |table| {
            table.string("from_id");
            table.foreign(["from_id"]).references("notes", ["id"]).cascade_on_delete();
            // As written, and lowercased for matching a title.
            table.string("title").length(200);
            table.string("title_key").length(200).index();
            // The line that links, for Linked.
            table.text("line");
            table.integer("position");
            table.primary(["from_id", "position"]);
        })
        .await?;
    for sql in [
        "CREATE UNIQUE INDEX note_folders_live_name_unique ON note_folders (lower(name)) WHERE deleted_at IS NULL",
        "CREATE UNIQUE INDEX notes_live_day_unique ON notes (day) WHERE day IS NOT NULL AND deleted_at IS NULL",
        "CREATE INDEX notes_search_index ON notes USING gin ((setweight(to_tsvector('english', title), 'A') || setweight(to_tsvector('english', body), 'B')))",
        "CREATE INDEX notes_title_trgm_index ON notes USING gin (lower(title) gin_trgm_ops)",
    ] {
        tx.query(sql).statement().await?;
    }
    Ok(())
}
