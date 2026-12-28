use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("devices", |table| {
            // The API a machine speaks, from its last hello: an older one gets no new AI Sessions.
            table.integer("api").nullable();
            // How its update is going (`MachineUpdate`), from the machine.
            table.jsonb("update_state").nullable();
        })
        .await
}
