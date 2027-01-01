//! Agent accounts and GitHub connections as the REST API and events show them, and the logins
//! sent to store them.

use std::collections::BTreeMap;

use jiff::Timestamp;
use serde::{Deserialize, Serialize};

use crate::ids::{DeviceId, LoginId};

/// An agent account Core holds, without its value (`GET /api/logins`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct LoginInfo {
    /// Its id.
    pub id: LoginId,
    /// The agent, like `claude`.
    pub agent: String,
    /// Shown in lists, like an email.
    pub label: String,
    /// 1 is tried first, per agent.
    pub priority: u32,
    /// Whether sessions may use it.
    pub state: LoginState,
    /// Until when a `limited` account waits.
    #[serde(default)]
    pub limited_until: Option<Timestamp>,
    /// `subscription` or `api_key`.
    pub kind: String,
    /// Bumped on every change.
    pub version: u64,
    /// When it last changed.
    pub updated_at: Timestamp,
    /// The device that stored it.
    pub updated_by: DeviceId,
}

/// Whether an account may run sessions.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum LoginState {
    /// Usable.
    Ready,
    /// The agent reported a usage limit; usable again after `limited_until`.
    Limited,
    /// The agent refused the login: it must be added again.
    Expired,
    /// A state this build does not know, kept as sent.
    #[serde(untagged)]
    Unknown(String),
}

/// An account's value to store: `POST /api/logins` and `PUT /api/logins/{id}` (apps),
/// `POST /api/runner/logins` and `PUT /api/runner/logins/{id}` (machines). `Debug` never prints
/// values.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum LoginValue {
    /// What the agent's own login left: env vars and/or files (base64, by path).
    Subscription {
        /// Variables to set for the agent.
        #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
        env: BTreeMap<String, String>,
        /// Files to write in the agent's login folder.
        #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
        files: BTreeMap<String, String>,
    },
    /// A key pasted by the owner, sent as the agent's key variable.
    ApiKey {
        /// The key.
        value: String,
    },
}

impl std::fmt::Debug for LoginValue {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Subscription { env, files } => f
                .debug_struct("Subscription")
                .field("env", &env.keys().collect::<Vec<_>>())
                .field("files", &files.keys().collect::<Vec<_>>())
                .finish(),
            Self::ApiKey { .. } => f.write_str("ApiKey([redacted])"),
        }
    }
}

/// A GitHub device code to show (`POST /api/github/login`). Core polls GitHub itself.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GitHubCode {
    /// What the owner types at `verification_uri`.
    pub user_code: String,
    /// Where the owner types it.
    pub verification_uri: String,
    /// Seconds until the code expires.
    pub expires_in: u64,
}

/// A GitHub connection (`GET /api/github`): one GitHub account Core holds a token for. Each repo
/// uses the first usable one that reaches its owner.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GitHubConnection {
    /// Its id.
    pub id: LoginId,
    /// The GitHub account.
    pub login: String,
    /// `user` for a device login.
    pub kind: String,
    /// 1 is tried first.
    pub priority: u32,
    /// `ready`, or `expired` once GitHub refused its token.
    pub state: LoginState,
    /// How many repos it reaches, from its last login or refresh.
    pub repos: u64,
    /// The account and its organizations: the repo owners it reaches.
    #[serde(default)]
    pub owners: Vec<String>,
    /// What the token may do, such as `repo`.
    #[serde(default)]
    pub scopes: Vec<String>,
}

/// A repo the GitHub login reaches (`GET /api/github/repos`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GitHubRepo {
    /// `owner/name`.
    pub full_name: String,
    /// The HTTPS clone URL.
    pub clone_url: String,
    /// The branch new sessions start from.
    pub default_branch: String,
    /// Only people with access can see it.
    pub private: bool,
    /// Its main language, when GitHub knows one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub language: Option<String>,
    /// When it was last pushed to (RFC 3339).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pushed_at: Option<String>,
    /// Its size on GitHub in kilobytes: 0 for a repo nobody pushed to.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub size: Option<u64>,
}

/// A repo's branches for the branch picker (`GET /api/github/repos/{owner}/{repo}/branches`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GitHubBranches {
    /// The branch new sessions start from unless told otherwise.
    pub default_branch: String,
    /// The default branch first, then the rest by name.
    pub branches: Vec<GitHubBranch>,
}

/// One branch of a GitHub repo.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GitHubBranch {
    /// The branch name, such as `main` or `feat/x`.
    pub name: String,
    /// GitHub's branch protection is on.
    #[serde(default)]
    pub protected: bool,
}

/// The version a stored login got.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct LoginVersion {
    /// Bumped on every change.
    pub version: u64,
}
