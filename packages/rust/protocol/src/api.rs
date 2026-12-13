//! REST and event bodies (contracts §REST API v1, §Events). Times are RFC 3339 UTC on the wire.
//!
//! Forward compatible, so a newer Core or machine never breaks an older reader: unknown fields
//! are ignored, and a value this build does not know lands in an `Unknown` variant that keeps
//! it, so Core relays it to clients unchanged. Optional fields are left out when empty.

use std::collections::BTreeMap;

use jiff::Timestamp;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::ids::{DeviceId, ProjectId, ProjectRepoId};

mod project_page;
mod session;
pub use project_page::*;
pub use session::*;

/// `GET /api/health`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Health {
    /// Always `true`; the request failing is the "down" answer.
    pub ok: bool,
    /// The API version, [`crate::API`].
    pub api: u32,
    /// Core's own version.
    pub version: String,
    /// The name the owner gave this Core.
    pub name: String,
}

/// Every non-2xx body: `{"error": {...}}`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ApiError {
    /// What went wrong.
    pub error: ErrorBody,
}

/// The inside of an [`ApiError`].
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ErrorBody {
    /// Machine-readable reason.
    pub code: ErrorCode,
    /// One sentence for a person, saying what to do next.
    pub message: String,
    /// Only for [`ErrorCode::Invalid`]: field name → messages.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fields: Option<BTreeMap<String, Vec<String>>>,
}

/// Why a request failed.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ErrorCode {
    /// 400: a malformed body.
    BadRequest,
    /// 401: missing or revoked token.
    Unauthenticated,
    /// 404.
    NotFound,
    /// 409: the current state does not allow it.
    Conflict,
    /// 410: the event cursor is older than retention.
    CursorExpired,
    /// 422: validation failed; see [`ErrorBody::fields`].
    Invalid,
    /// 429: too many tries; wait for `Retry-After`.
    RateLimited,
    /// 503: the session's machine is not connected.
    RunnerOffline,
    /// A code this build does not know, kept as sent.
    #[serde(untagged)]
    Unknown(String),
}

/// What a device is.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DeviceKind {
    /// An app or a laptop's CLI.
    App,
    /// A machine that runs AI sessions.
    Runner,
    /// A kind this build does not know, kept as sent.
    #[serde(untagged)]
    Unknown(String),
}

/// An agent login Core holds, without its value (`GET /api/logins`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct LoginInfo {
    /// The agent, like `claude`.
    pub agent: String,
    /// `subscription` or `api_key`.
    pub kind: String,
    /// Bumped on every change.
    pub version: u64,
    /// When it last changed.
    pub updated_at: Timestamp,
    /// The device that stored it.
    pub updated_by: DeviceId,
}

/// A login to store (`PUT /api/logins/{agent}`, `PUT /api/runner/logins/{agent}`). `Debug`
/// never prints values.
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

/// Whether Core holds a GitHub login (`GET /api/github`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GitHubStatus {
    /// Core holds a token GitHub accepted.
    pub logged_in: bool,
    /// The GitHub username.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub login: Option<String>,
    /// What the token may do, such as `repo`.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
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

/// An app, a laptop or a machine that holds a token.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Device {
    /// Its id.
    pub id: DeviceId,
    /// The name it was paired with, or renamed to.
    pub name: String,
    /// App or machine.
    pub kind: DeviceKind,
    /// OS and architecture, like `macos-arm64`.
    pub platform: String,
    /// When it was paired.
    pub created_at: Timestamp,
    /// When Core last heard from it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_seen_at: Option<Timestamp>,
}

/// `POST /api/pair/claim`: trade a one-time code for a token.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Claim {
    /// The code, as `XXXX-XXXX`; case and the dash do not matter.
    pub code: String,
    /// What to call this device.
    pub name: String,
    /// Must match the kind the code was made for.
    pub kind: DeviceKind,
    /// OS and architecture, like `macos-arm64`.
    pub platform: String,
}

/// The answer to [`Claim`]. The token is shown this once.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Paired {
    /// `ak_app_…` or `ak_run_…`; send it as `Authorization: Bearer`.
    pub token: String,
    /// The new device.
    pub device: Device,
}

/// `POST /api/pair/codes`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct NewPairCode {
    /// What the code will pair.
    pub kind: DeviceKind,
}

/// A one-time pairing code.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PairCode {
    /// `XXXX-XXXX`.
    pub code: String,
    /// It stops working after this, 10 minutes from now.
    pub expires_at: Timestamp,
    /// For a machine code: the one-line install that pairs it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub install: Option<String>,
}

/// `PATCH /api/devices/{id}`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Rename {
    /// The new name.
    pub name: String,
}

/// `GET /api/me`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Me {
    /// The device whose token was sent.
    pub device: Device,
    /// The Core it talks to.
    pub core: CoreInfo,
}

/// Which Core answered.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CoreInfo {
    /// The name the owner gave it.
    pub name: String,
    /// Its version.
    pub version: String,
    /// The API version, [`crate::API`].
    pub api: u32,
}

/// A project: its repos and the sessions run on them.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Project {
    /// Its id.
    pub id: ProjectId,
    /// Shown everywhere.
    pub name: String,
    /// Deprecated: the first repo's URL, if any; use `repos`.
    #[serde(default)]
    pub repo_url: Option<String>,
    /// Deprecated: the first repo's branch; use `repos`.
    #[serde(default)]
    pub default_branch: Option<String>,
    /// The machine sessions run on by default.
    pub runner_id: Option<DeviceId>,
    /// When it was created.
    pub created_at: Timestamp,
    /// When it last changed.
    pub updated_at: Timestamp,
    /// Its repos, in order. Empty in events stored before projects held several.
    #[serde(default)]
    pub repos: Vec<ProjectRepo>,
}

/// One repo of a [`Project`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProjectRepo {
    /// Its id.
    pub id: ProjectRepoId,
    /// Short and unique in the project, like `api`; a session's folder for it gets this name.
    pub name: String,
    /// The repo machines clone.
    pub repo_url: String,
    /// The branch sessions start from; the repo's default when absent.
    pub default_branch: Option<String>,
    /// Its place in the project, from 0; the first is the project's `repo_url`.
    pub position: u32,
}

impl ProjectRepo {
    /// The name a repo gets when none is given: the last part of its URL without `.git`, so
    /// `https://github.com/example/lanterna-api.git` and `git@host:example/lanterna-api` are
    /// both `lanterna-api`.
    #[must_use]
    pub fn name_from_url(url: &str) -> &str {
        let url = url.trim_end_matches('/');
        let last = url.rsplit(['/', ':']).next().unwrap_or(url);
        last.strip_suffix(".git").unwrap_or(last)
    }
}

/// A machine as apps see it (`GET /runners`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Runner {
    /// Its device id.
    pub id: DeviceId,
    /// Its name.
    pub name: String,
    /// OS and architecture.
    pub platform: String,
    /// Whether its link is connected now.
    pub online: bool,
    /// The agents it has configured, from its last hello.
    pub agents: Vec<AgentInfo>,
    /// Its `ainkrad` version, from its last hello.
    pub version: Option<String>,
    /// When Core last heard from it.
    pub last_seen_at: Option<Timestamp>,
    /// How many sessions it runs at once, from its last hello.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub slots: Option<u32>,
}

/// An agent a machine has configured, from its hello.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AgentInfo {
    /// The config key, like `claude`.
    pub id: String,
    /// Shown to people, like `Claude Code`.
    pub name: String,
    /// It starts and is logged in.
    pub ready: bool,
    /// Why it is not ready, in one sentence.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
    /// The modes it offers (ACP `availableModes`), the one a new session starts in first. Empty when unknown.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub modes: Vec<Choice>,
    /// The models it offers (its `model` config option), the one a new session starts with first.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub models: Vec<Choice>,
}

/// One of an agent's choices, like a mode or a model.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Choice {
    /// What the agent calls it, like `acceptEdits`.
    pub id: String,
    /// Shown to people, like `Accept edits`.
    pub name: String,
}

/// `GET /events`, `GET /events/stream`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Event {
    /// Position in the event log; the SSE `id`.
    pub seq: i64,
    /// When it happened.
    pub at: Timestamp,
    /// Like `project.created` or `session.update`. A string, so clients skip kinds they don't
    /// know.
    pub kind: String,
    /// The id of what changed.
    pub subject: String,
    /// The changed object.
    pub data: Value,
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn error_matches_contract() {
        let body = json!({ "error": { "code": "not_found", "message": "Project not found." } });
        let error: ApiError = serde_json::from_value(body.clone()).unwrap();
        assert_eq!(error.error.code, ErrorCode::NotFound);
        assert_eq!(serde_json::to_value(&error).unwrap(), body);
    }

    #[test]
    fn session_matches_contract_example() {
        let body = json!({
            "id": "ses_01JF8Z5Q7K3M9N2P4R6T8V0W1X", "project_id": "prj_01JF8Z5Q7K3M9N2P4R6T8V0W1X",
            "runner_id": "dev_01JF8Z5Q7K3M9N2P4R6T8V0W1X",
            "agent": "claude", "title": "Fix the login redirect", "state": "asking",
            "branch": "fix/login-redirect", "branches": [{ "name": "fix/login-redirect" }], "mode": "default",
            "pending_ask": { "ask_id": "a1", "tool_call": { "title": "Edit README.md" },
                             "options": [{ "option_id": "allow", "name": "Allow", "kind": "allow_once" }] },
            "usage": { "input": 0, "output": 0, "cost_usd": null },
            "created_at": "2026-12-04T10:00:00Z", "updated_at": "2026-12-04T10:00:00Z",
            "unknown_later_field": true
        });
        let session: Session = serde_json::from_value(body).unwrap();
        assert_eq!(session.state, SessionState::Asking);
        let back = serde_json::to_value(&session).unwrap();
        assert!(back.get("error").is_none());
        assert!(back.get("unknown_later_field").is_none());
    }

    #[test]
    fn a_repo_is_named_after_its_url() {
        for url in [
            "https://github.com/example/lanterna-api.git",
            "https://github.com/example/lanterna-api/",
            "git@github.com:example/lanterna-api.git",
            "git@host:lanterna-api",
            "ssh://git@host/example/lanterna-api",
        ] {
            assert_eq!(ProjectRepo::name_from_url(url), "lanterna-api", "{url}");
        }
    }

    #[test]
    fn a_project_stored_before_repos_still_reads() {
        let body = json!({
            "id": "prj_01JF8Z5Q7K3M9N2P4R6T8V0W1X", "name": "demo", "repo_url": null,
            "default_branch": null, "runner_id": null,
            "created_at": "2026-12-04T10:00:00Z", "updated_at": "2026-12-04T10:00:00Z"
        });
        let project: Project = serde_json::from_value(body).unwrap();
        assert!(project.repos.is_empty());
    }

    #[test]
    fn every_update_kind_round_trips() {
        let rows = [
            json!({ "kind": "user", "data": { "text": "Fix it", "attachments": [] } }),
            json!({ "kind": "acp", "data": { "sessionUpdate": "plan", "entries": [] } }),
            json!({ "kind": "ask", "data": { "ask_id": "a1", "tool_call": {}, "options": [] } }),
            json!({ "kind": "answer", "data": { "ask_id": "a1", "option_id": "allow" } }),
            json!({ "kind": "turn_end", "data": { "stop_reason": "end_turn" } }),
            json!({ "kind": "state", "data": { "state": "failed", "error": "spawn failed" } }),
            json!({ "kind": "gap", "data": { "from": 4, "to": 9 } }),
        ];
        for mut row in rows {
            row["seq"] = json!(3);
            row["at"] = json!("2026-12-04T10:00:00Z");
            let parsed: SessionUpdateRow = serde_json::from_value(row.clone()).unwrap();
            assert!(
                !matches!(parsed.update, Update::Unknown { .. }),
                "{row} parsed as Unknown"
            );
            assert_eq!(serde_json::to_value(&parsed).unwrap(), row);
        }
    }

    #[test]
    fn values_from_a_newer_core_are_kept_as_sent() {
        let state: SessionState = serde_json::from_value(json!("paused")).unwrap();
        assert_eq!(state, SessionState::Unknown("paused".into()));
        assert_eq!(serde_json::to_value(&state).unwrap(), json!("paused"));

        let code: ErrorCode = serde_json::from_value(json!("payment_required")).unwrap();
        assert_eq!(code, ErrorCode::Unknown("payment_required".into()));
        let kind: DeviceKind = serde_json::from_value(json!("phone")).unwrap();
        assert_eq!(kind, DeviceKind::Unknown("phone".into()));

        let row = json!({ "seq": 5, "at": "2026-12-04T10:00:00Z", "kind": "summary", "data": { "text": "Done" } });
        let parsed: SessionUpdateRow = serde_json::from_value(row.clone()).unwrap();
        assert!(matches!(&parsed.update, Update::Unknown { kind, .. } if kind == "summary"));
        assert_eq!(
            serde_json::to_value(&parsed).unwrap(),
            row,
            "relayed unchanged"
        );
    }
}
