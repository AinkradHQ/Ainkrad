use laravel::db::AnyTransaction;

/// Lore: notes, their one-level folders, every saved version (with the device that saved it) and
/// each note's wikilinks, re-read on every save. Search is a stored `tsvector` over the title
/// (weight A) and the body's first 100 000 characters (weight B; a tsvector holds at most 1 MB),
/// with a GIN index; `pg_trgm` finds titles by likeness.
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
            // `daily` for the seeded Daily template, which today's note starts from, renamed or not.
            table.string("role").nullable();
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
            // As written; `title_key` (below) is Postgres's lower() of it, so matching a title and
            // storing a key lowercase the same way.
            table.string("title").length(200);
            // The line that links, for Linked.
            table.text("line");
            table.integer("position");
            table.primary(["from_id", "position"]);
        })
        .await?;
    for sql in [
        "CREATE UNIQUE INDEX note_folders_live_name_unique ON note_folders (lower(name)) WHERE deleted_at IS NULL",
        "CREATE UNIQUE INDEX notes_live_day_unique ON notes (day) WHERE day IS NOT NULL AND deleted_at IS NULL",
        "ALTER TABLE notes ADD COLUMN search tsvector GENERATED ALWAYS AS (setweight(to_tsvector('english', title), 'A') || setweight(to_tsvector('english', left(body, 100000)), 'B')) STORED",
        "CREATE INDEX notes_search_index ON notes USING gin (search)",
        "ALTER TABLE note_links ADD COLUMN title_key varchar(200) GENERATED ALWAYS AS (lower(title)) STORED",
        "CREATE UNIQUE INDEX note_links_from_key_unique ON note_links (from_id, title_key)",
        "CREATE INDEX note_links_title_key_index ON note_links (title_key)",
        "CREATE UNIQUE INDEX notes_live_role_unique ON notes (role) WHERE role IS NOT NULL AND deleted_at IS NULL",
        "CREATE INDEX notes_title_trgm_index ON notes USING gin (lower(title) gin_trgm_ops)",
    ] {
        tx.query(sql).statement().await?;
    }
    Ok(())
}
