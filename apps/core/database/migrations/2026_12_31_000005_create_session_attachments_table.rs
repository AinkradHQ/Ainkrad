use laravel::db::AnyTransaction;

/// The images and files a new session's first prompt carries (`crate::session_attachments`): a
/// JSON list of `{type, mime_type, data, name}`, the data in base64. Kept apart from `sessions`,
/// so reading a session never loads them, and only until the session's machine has started it.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("session_attachments", |table| {
            table.string("session_id").primary();
            table.foreign(["session_id"]).references("sessions", ["id"]).cascade_on_delete();
            table.jsonb("items");
        })
        .await
}
