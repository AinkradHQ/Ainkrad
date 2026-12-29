use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .alter("sessions", |table| {
            // The images and files sent with the first prompt, kept so a start can be sent again
            // when the machine relinks; cleared once the machine's first row arrives.
            table.jsonb("start_attachments").nullable();
        })
        .await
}
