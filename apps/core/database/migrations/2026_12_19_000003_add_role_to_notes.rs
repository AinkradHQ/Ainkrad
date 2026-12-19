use laravel::db::AnyTransaction;

/// The seeded Daily template is found by its role, not its title, so renaming it keeps it the
/// Today note's template.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("notes", |table| {
            table.string("role").nullable();
        })
        .await?;
    tx.query(
        "UPDATE notes SET role = 'daily' WHERE title = 'Daily' AND deleted_at IS NULL
         AND folder_id = (SELECT id FROM note_folders WHERE kind = 'templates')",
    )
    .statement()
    .await?;
    Ok(())
}
