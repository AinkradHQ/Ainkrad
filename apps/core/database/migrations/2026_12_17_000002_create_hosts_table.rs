use laravel::db::AnyTransaction;

/// Hosts: places you SSH into, and the projects each belongs to. No password is ever stored.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("hosts", |table| {
            table.string("id").primary();
            table.string("name").unique();
            table.string("group_name").nullable();
            table.string("user").nullable();
            table.string("hostname");
            table.integer("port");
            // agent, key or password.
            table.string("auth");
            table.string("key_id").nullable();
            table.foreign(["key_id"]).references("ssh_keys", ["id"]).restrict_on_delete();
            table.string("jump_host_id").nullable();
            table.foreign(["jump_host_id"]).references("hosts", ["id"]).restrict_on_delete();
            table.jsonb("forwards");
            table.jsonb("options");
            table.text("notes").nullable();
            table.string("os").nullable();
            table.timestamp("last_connected_at").nullable();
            table.timestamps();
        })
        .await?;
    tx.schema()
        .create("host_projects", |table| {
            table.string("host_id");
            table.foreign(["host_id"]).references("hosts", ["id"]).cascade_on_delete();
            table.string("project_id").index();
            table.foreign(["project_id"]).references("projects", ["id"]);
            table.primary(["host_id", "project_id"]);
        })
        .await
}
