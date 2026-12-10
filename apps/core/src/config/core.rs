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
    /// The pg_dump that `backup` runs: a path, or a name on PATH.
    #[env("PG_DUMP", default = "pg_dump")]
    pub pg_dump: String,
}
