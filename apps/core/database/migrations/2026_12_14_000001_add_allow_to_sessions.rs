use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("sessions", |table| {
            // Tool kinds Core allows without asking: ["read", "edit", "execute"].
            table.jsonb("allow").default("[]");
        })
        .await
}
