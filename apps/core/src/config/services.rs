use laravel::config::Section;

#[derive(Debug, Clone, Section)]
pub struct Sentry {
    #[env("SENTRY_DSN")]
    pub dsn: Option<String>,
}

/// GitHub, logged in once on Core with the device flow.
#[derive(Debug, Clone, Section)]
pub struct GitHub {
    /// The Ainkrad OAuth app's client id: public, and the device flow needs no secret.
    #[env("GITHUB_CLIENT_ID", default = "Ov23litUTAjReYNz80Fy")]
    pub client_id: String,
}
