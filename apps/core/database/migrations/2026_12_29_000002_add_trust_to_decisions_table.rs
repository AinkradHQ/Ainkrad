use laravel::db::{self, AnyTransaction};

/// Trust: a decision's kind has a level (watch, suggest, act) in place of a mode, and a decision
/// can be put to the person, answered, and checked against what the rules picked.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("decisions", |table| {
            table.rename_column("mode", "level");
            // What the kind's own rules picked; `chosen` is what happened.
            table.string("pick").nullable();
            // How it was put to the person: suggest, blind or spot.
            table.string("asked").nullable();
            // It waits for the person's answer.
            table.boolean("open").default(false).index();
            table.string("answer").nullable();
            table.timestamp("answered_at").nullable();
            // Checked: whether the person chose the same as `pick`.
            table.boolean("correct").nullable();
        })
        .await?;
    db::query!("UPDATE decisions SET level = 'watch', pick = chosen WHERE level = 'shadow'")
        .update()
        .await?;
    db::query!("UPDATE decisions SET level = 'act', pick = chosen WHERE level = 'live'")
        .update()
        .await?;
    Ok(())
}
