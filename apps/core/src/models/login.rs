use std::collections::BTreeMap;

use laravel::crypt::Encrypted;
use laravel::db;
use laravel::model::model;
use laravel::time::Timestamp;
use serde::{Deserialize, Serialize};

/// An agent's login, held for every machine: env vars (Claude's token, an API key) and files
/// (Codex's `auth.json`). Never serialized: `Encrypted` keeps it out of every response.
#[model]
pub struct Login {
    #[key]
    pub name: String,
    pub kind: String,
    #[serde(skip)]
    pub value: Encrypted<Secret>,
    pub version: i64,
    pub updated_by: String,
    /// Facts that aren't secret: GitHub's username and scopes.
    pub meta: Option<serde_json::Value>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

/// What `value` holds. `agent` repeats the row's name inside the ciphertext, so a value copied
/// into another agent's row is refused instead of used.
#[derive(Clone, Serialize, Deserialize, db::Json)]
pub struct Secret {
    pub agent: String,
    #[serde(default)]
    pub env: BTreeMap<String, String>,
    /// Base64, by path under the agent's login folder.
    #[serde(default)]
    pub files: BTreeMap<String, String>,
}

/// Never prints values.
impl std::fmt::Debug for Secret {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Secret")
            .field("agent", &self.agent)
            .field("env", &self.env.keys().collect::<Vec<_>>())
            .field("files", &self.files.keys().collect::<Vec<_>>())
            .finish()
    }
}
