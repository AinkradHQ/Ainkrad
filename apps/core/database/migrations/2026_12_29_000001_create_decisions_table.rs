use laravel::db::AnyTransaction;

/// The decision record: every choice Core made by itself, with the facts it had and each option's
/// fate, so a choice can be explained, compared with the code from before, and replayed.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("decisions", |table| {
            table.string("id").primary();
            table.string("kind").index();
            // What it was made for, like a session's id.
            table.string("subject").nullable().index();
            table.string("mode");
            table.string("decider");
            // The version of the kind's rules that decided: a replay knows what it compares with.
            table.integer("rules");
            // What the decision was given, enough to make it again.
            table.jsonb("facts");
            // Every option in the order considered, each rejected with a reason or scored.
            table.jsonb("candidates");
            table.string("chosen").nullable();
            table.text("blocked").nullable();
            // Shadow only: what the code from before chose, and whether the two agree.
            table.string("expected").nullable();
            table.boolean("agrees").nullable();
            table.timestamps();
        })
        .await
}
