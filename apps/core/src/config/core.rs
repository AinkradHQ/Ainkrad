use laravel::config::Section;

/// Settings of this Core.
#[derive(Debug, Clone, Section)]
pub struct Core {
    /// The name the owner gave this Core, shown in every app.
    #[env("CORE_NAME", default = "Ainkrad")]
    pub name: String,
    /// Announce this Core on the local network (Bonjour), so apps list it in Setup.
    #[env("CORE_DISCOVERABLE", default = true)]
    pub discoverable: bool,
    /// The pg_dump that backups run: a path, or a name on PATH. Match the server's major version.
    #[env("PG_DUMP", default = "pg_dump")]
    pub pg_dump: String,
    /// The pg_restore that `restore` runs, from the same install as `PG_DUMP`.
    #[env("PG_RESTORE", default = "pg_restore")]
    pub pg_restore: String,
    /// The psql that `restore` feeds, from the same install as `PG_DUMP`.
    #[env("PSQL", default = "psql")]
    pub psql: String,
    /// Where backups go. Empty: `storage/backups` under Core's folder.
    #[env("BACKUP_PATH", default = "")]
    pub backup_path: String,
    /// How many daily backups to keep (at least 1). Restore's safety copies are never deleted.
    #[env("BACKUP_KEEP", default = 7)]
    pub backup_keep: u32,
    /// The UTC hour (0-23) of the daily backup; 24 or more turns it off.
    #[env("BACKUP_HOUR", default = 3)]
    pub backup_hour: u32,
}
