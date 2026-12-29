use std::collections::BTreeMap;

use ainkrad_protocol::api;
use laravel::crypt::Encrypted;
use laravel::db;
use laravel::model::model;
use laravel::prelude::*;
use laravel::time::Timestamp;
use serde::{Deserialize, Serialize};

/// Whether an account may run sessions.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Enum)]
#[serde(rename_all = "snake_case")]
pub enum AccountState {
    Ready,
    /// The agent reported a usage limit; usable again after `limited_until`.
    Limited,
    /// The agent refused the login.
    Expired,
}

impl From<AccountState> for api::LoginState {
    fn from(state: AccountState) -> Self {
        match state {
            AccountState::Ready => Self::Ready,
            AccountState::Limited => Self::Limited,
            AccountState::Expired => Self::Expired,
        }
    }
}

/// One account of an agent (or of GitHub, `agent` = `github`), held for every machine: env vars
/// (Claude's token, an API key) and files (Codex's `auth.json`). Never serialized: `Encrypted`
/// keeps it out of every response.
#[model]
pub struct Login {
    pub id: String,
    pub agent: String,
    pub label: String,
    /// 1 is tried first, per agent.
    pub priority: i32,
    pub state: AccountState,
    pub limited_until: Option<Timestamp>,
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

impl Login {
    /// Usable now: ready, or limited until a time that has passed.
    pub fn usable(&self) -> bool {
        self.unusable().is_none()
    }

    /// Why it can't be used now; `None` when it can.
    pub fn unusable(&self) -> Option<&'static str> {
        match self.state {
            AccountState::Ready => None,
            AccountState::Limited => self
                .limited_until
                .is_some_and(|until| until > laravel::now().timestamp())
                .then_some("It is at its usage limit"),
            AccountState::Expired => Some("It was refused: log in again"),
        }
    }

    /// The account as the API shows it, never its value. A limit that has passed shows as ready.
    pub fn to_api(&self) -> api::LoginInfo {
        let passed = self.state == AccountState::Limited && self.usable();
        api::LoginInfo {
            id: self.id.clone().into(),
            agent: self.agent.clone(),
            label: self.label.clone(),
            priority: u32::try_from(self.priority).unwrap_or_default(),
            state: if passed {
                AccountState::Ready
            } else {
                self.state
            }
            .into(),
            limited_until: self.limited_until.filter(|_| !passed),
            kind: self.kind.clone(),
            version: u64::try_from(self.version).unwrap_or_default(),
            updated_at: self.updated_at,
            updated_by: self.updated_by.clone().into(),
        }
    }
}

/// What `value` holds. `agent` repeats the row's agent inside the ciphertext, so a value copied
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
