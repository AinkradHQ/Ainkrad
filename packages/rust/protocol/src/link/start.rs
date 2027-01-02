//! What `session.start` carries: everything a machine needs to start a session, with the
//! logins and the GitHub token Core holds. `Debug` never prints a secret.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::ids::{LoginId, SessionId};

/// Everything a machine needs to start a session.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SessionStart {
    /// The new session.
    pub session_id: SessionId,
    /// The agent's config key, like `claude`.
    pub agent: String,
    /// The repo to clone, if the project has one; ignored when `repos` is set.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub repo_url: Option<String>,
    /// Every repo of the project. Two or more: the session folder holds a worktree per repo,
    /// each detached at its base. One: the same as `repo_url`. Empty: `repo_url` is used.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub repos: Vec<StartRepo>,
    /// The repo the work is about, by name: only said in the agent's instructions.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub focus: Option<String>,
    /// A branch to start on (single repo only); without one the worktree starts detached at
    /// `base` and the agent makes its own branches.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub branch: Option<String>,
    /// The branch it starts from.
    pub base: String,
    /// The first prompt.
    pub prompt: String,
    /// The images and files sent with it (`{type: "image" | "file", mime_type, data, name}`).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub attachments: Vec<serde_json::Value>,
    /// An ACP mode id; the machine's ask mode when absent.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mode: Option<String>,
    /// The model to start with, one the agent offers; its own default when absent.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    /// Extra environment for the agent.
    #[serde(default)]
    pub env: BTreeMap<String, String>,
    /// The agent's login held on Core, if any.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub login: Option<Login>,
    /// The GitHub token held on Core, if any.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub github: Option<GitHub>,
    /// Resume an earlier ACP session instead of starting a new one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub resume: Option<Resume>,
    /// Put before every branch name the agent makes, like `ahmed/`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub branch_prefix: Option<String>,
    /// The owner lets AI Sessions use their notes: the machine gives the agent the notes tools
    /// (`ainkrad mcp`) in `session/new`.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub notes: bool,
    /// What the Brain tells the agent before the first prompt: the person's rules and what was
    /// saved about the project. The machine puts it in front of the first prompt of a new
    /// session, never as something the person said.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub brief: Option<String>,
}

/// One repo of a session across repos.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct StartRepo {
    /// Its name in the project: its folder in the session.
    pub name: String,
    /// The URL to clone.
    pub url: String,
    /// The branch it starts from; the session's `base` when absent.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub base: Option<String>,
    /// A branch origin already has, to go on with: it is checked out, instead of nothing (the
    /// agent then makes its own branches). `base` stays what its changes are measured against.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub start: Option<String>,
}

/// A stored agent login: env vars (Claude's token) and/or files (Codex's `auth.json`, base64).
/// `Debug` never prints values.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct Login {
    /// The account; a machine sends a refreshed copy back to it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub id: Option<LoginId>,
    /// Bumped on every change, so a machine knows when its copy is stale.
    pub version: u64,
    /// Variables to set for the agent.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub env: BTreeMap<String, String>,
    /// Files to write in the agent's home, by name, base64.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub files: BTreeMap<String, String>,
}

impl std::fmt::Debug for Login {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Login")
            .field("id", &self.id)
            .field("version", &self.version)
            .field("env", &self.env.keys().collect::<Vec<_>>())
            .field("files", &self.files.keys().collect::<Vec<_>>())
            .finish()
    }
}

/// Core's GitHub tokens for a job. `Debug` never prints them.
#[derive(Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct GitHub {
    /// For `gh`, and for any repo whose owner `owners` lacks: a GitHub App's token for the
    /// session's repos (see `expires_at`), else the person's own, with `repo` scope.
    /// Empty for a session with no GitHub repo under a GitHub App: a name and email, no login.
    pub token: String,
    /// The token for each repo owner (lowercase) Core has a connection for, when a job's repos
    /// have different owners.
    #[serde(default, skip_serializing_if = "std::collections::BTreeMap::is_empty")]
    pub owners: std::collections::BTreeMap<String, String>,
    /// Who the job commits as: the GitHub account of `token`. Older Cores leave it out, and the
    /// machine falls back to its own git identity, or Ainkrad.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub identity: Option<GitIdentity>,
    /// When `token` ends, in unix seconds, for one that does (a GitHub App's): the machine asks
    /// for another ten minutes before. A time, not what is left, so a start that waits for a slot
    /// doesn't read as fresher than it is.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub expires_at: Option<u64>,
}

/// A git author: the account's name (its login when it has none) and an email GitHub links to it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GitIdentity {
    /// Like `Ada Lovelace`.
    pub name: String,
    /// Like `1234+ada@users.noreply.github.com`.
    pub email: String,
}

impl std::fmt::Debug for GitHub {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("GitHub { token: [redacted], owners: [redacted] }")
    }
}

/// Which ACP session to load.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Resume {
    /// The agent's own session id.
    pub acp_session_id: String,
}
