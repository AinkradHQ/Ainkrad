use laravel::db::AnyTransaction;

/// `brain_pasted` holds every prompt Core sent, pasted into or not, so it is `brain_prompts`.
/// `remembered_at`: when the prompt's "remember: …" was saved. A sent prompt saves once, however
/// often a machine reports its row; sending it again clears the mark (`crate::brain::prompts`).
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.query("ALTER TABLE brain_pasted RENAME TO brain_prompts")
        .statement()
        .await?;
    tx.schema()
        .alter("brain_prompts", |table| {
            table.timestamp("remembered_at").nullable();
        })
        .await
}
