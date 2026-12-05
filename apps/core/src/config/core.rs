use laravel::config::Section;

/// Settings of this Core.
#[derive(Debug, Clone, Section)]
pub struct Core {
    /// The name the owner gave this Core, shown in every app.
    #[env("CORE_NAME", default = "Ainkrad")]
    pub name: String,
}
