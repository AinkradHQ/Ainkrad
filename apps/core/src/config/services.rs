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
    /// Ainkrad's GitHub App: its id. With this and the key, a session's job gets a one-hour token
    /// for its own repos (`github::app_token`). Both empty: the person's token, as before.
    #[env("GITHUB_APP_ID")]
    pub app_id: Option<String>,
    /// Where the App's private key (the PEM file GitHub hands out) is. Only Core reads it.
    #[env("GITHUB_APP_PRIVATE_KEY_PATH")]
    pub app_key_path: Option<String>,
}
