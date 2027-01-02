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

mod backups;
mod brain;
mod decisions;
mod hosts;
mod logins;
mod lore;
mod project_page;
mod session;
mod terminal;
pub mod tools;
mod updates;
pub use backups::*;
pub use brain::*;
pub use decisions::*;
pub use hosts::*;
pub use logins::*;
pub use lore::*;
pub use project_page::*;
pub use session::*;
pub use terminal::*;
pub use updates::*;

/// `GET /api/health`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Health {
    /// Always `true`; the request failing is the "down" answer.
    pub ok: bool,
    /// The API version, [`crate::API`].
    pub api: u32,
    /// Core's own version.
    pub version: String,
    /// The git commit it was built from (`…-dirty`: with uncommitted changes), if the build said.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub commit: Option<String>,
    /// The name the owner gave this Core.
    pub name: String,
}

/// How a build is shown everywhere: `0.1.0 (9a14039f2c1b)`, or only the version when the build
/// didn't say its commit.
pub fn build_text(version: &str, commit: Option<&str>) -> String {
    match commit {
        Some(commit) => format!("{version} ({commit})"),
        None => version.to_owned(),
    }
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
    /// 403: this token may not do that now (a machine's notes tools when the owner turned them off).
    Forbidden,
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
    /// 504: the machine is connected but didn't answer in time.
    RunnerTimeout,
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

/// `GET` and `POST /api/runners/here`: whether the server Core runs on can join as a machine.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct RunnerHere {
    /// `ainkrad core install` set the server up to join (its own `ainkrad-machine` user).
    pub available: bool,
}

/// The ticket Core leaves for the server's join service (`MACHINE_HERE_FILE`): read by
/// `ainkrad core machine-here`, which joins the server as a machine with it.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MachineTicket {
    /// Core's address, as machines reach it.
    pub core: String,
    /// A one-time machine code.
    pub code: String,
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
    /// When it was created.
    pub created_at: Timestamp,
    /// When it last changed.
    pub updated_at: Timestamp,
    /// Its repos, in order. Empty in events stored before projects held several.
    #[serde(default)]
    pub repos: Vec<ProjectRepo>,
    /// The tools ([`tools::TOOLS`]) its AI Sessions need: the person's own list when
    /// `needs_own`, else what its repos say.
    #[serde(default)]
    pub needs: Vec<String>,
    /// What its repos' languages say it needs, as last read from GitHub.
    #[serde(default)]
    pub needs_read: Vec<String>,
    /// The person set `needs` themself, so it no longer follows the repos.
    #[serde(default)]
    pub needs_own: bool,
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
    /// Its memory in MB, from its last hello.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub memory_mb: Option<u64>,
    /// The tools it found on its `PATH`, of the ones it looks for (`git`, `gh`), from its last
    /// hello; older machines leave it out.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tools: Option<Vec<String>>,
    /// The memory a new process could still get there, in MB, from its last heartbeat (every 20
    /// seconds while online); older machines leave it out.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub free_memory_mb: Option<u64>,
    /// It is short of memory right now: AI Sessions there get slow, and new ones go elsewhere.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub low_memory: bool,
    /// Its API is older than Core's: it gets no new AI Sessions until it updates.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub outdated: bool,
    /// How its update is going, while one is under way or after one failed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub update: Option<MachineUpdate>,
}

/// An agent's `error` until its first check after the machine starts: the machine links before it
/// checks its agents. Core keeps what it knew of the agent meanwhile.
pub const AGENT_CHECKING: &str = "Checking…";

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
    /// Its program is missing, and the machine can install it.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub installable: bool,
    /// The machine is installing it now.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub installing: bool,
    /// A session needs one of Core's accounts for it (it has no free use).
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub needs_login: bool,
    /// The modes it offers (ACP `availableModes`), the one a new session starts in first. Empty when unknown.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub modes: Vec<Choice>,
    /// The models it offers (its `model` config option), the one a new session starts with first.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub models: Vec<Choice>,
    /// Whether it asks before it edits or runs a command, when the machine can tell: it offers
    /// modes, or its own ask setting is on there. `false`: it is started to run without asking.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub asks: Option<bool>,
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
