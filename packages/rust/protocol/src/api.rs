//! REST and event bodies (contracts §REST API v1, §Events). Times are RFC 3339 UTC on the wire.
//!
//! Forward compatible, so a newer Core or machine never breaks an older reader: unknown fields
//! are ignored, and a value this build does not know lands in an `Unknown` variant that keeps
//! it, so Core relays it to clients unchanged. Optional fields are left out when empty.

use std::collections::BTreeMap;

use jiff::Timestamp;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::ids::{DeviceId, ProjectId, SessionId};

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

/// A project: one repo and the sessions run on it.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Project {
    /// Its id.
    pub id: ProjectId,
    /// Shown everywhere.
    pub name: String,
    /// The repo machines clone, if any.
    pub repo_url: Option<String>,
    /// The branch sessions start from; the repo's default when absent.
    pub default_branch: Option<String>,
    /// The machine sessions run on by default.
    pub runner_id: Option<DeviceId>,
    /// When it was created.
    pub created_at: Timestamp,
    /// When it last changed.
    pub updated_at: Timestamp,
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

/// Where a session is in its life.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SessionState {
    /// The machine is preparing the worktree and the agent.
    Starting,
    /// A turn is running.
    Working,
    /// The turn ended; ready for the next prompt.
    Waiting,
    /// A permission request is open.
    Asking,
    /// The machine restarted mid-turn; a prompt resumes it.
    Interrupted,
    /// Closed by the user.
    Ended,
    /// The agent could not start (see [`Session::error`]).
    Failed,
    /// A state this build does not know, kept as sent.
    #[serde(untagged)]
    Unknown(String),
}

/// An AI session.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Session {
    /// Its id.
    pub id: SessionId,
    /// The project it belongs to.
    pub project_id: ProjectId,
    /// The machine it runs on.
    pub runner_id: DeviceId,
    /// The agent's config key, like `claude`.
    pub agent: String,
    /// A short title, from the first prompt until the agent names it.
    pub title: String,
    /// Where it is now.
    pub state: SessionState,
    /// The git branch checked out now; `None` before the agent makes one.
    #[serde(default)]
    pub branch: Option<String>,
    /// Every branch the session made, oldest first, each with its pull request once opened.
    #[serde(default)]
    pub branches: Vec<SessionBranch>,
    /// The agent's ACP mode id, if one was set.
    pub mode: Option<String>,
    /// The open permission request, while [`SessionState::Asking`].
    pub pending_ask: Option<Ask>,
    /// Tokens and cost so far.
    pub usage: Usage,
    /// Why it failed, for [`SessionState::Failed`].
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
    /// The first prompt, as written: a session that failed before its agent saw it can be started again.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub prompt: Option<String>,
    /// Put away: lists leave it out, search still finds it.
    #[serde(default)]
    pub archived: bool,
    /// When it started.
    pub created_at: Timestamp,
    /// When it last changed.
    pub updated_at: Timestamp,
}

/// Tokens and cost of a session.
#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
pub struct Usage {
    /// Input tokens.
    pub input: u64,
    /// Output tokens.
    pub output: u64,
    /// Input tokens read from or written to the agent's prompt cache, counted apart from `input`.
    #[serde(default)]
    pub cached: u64,
    /// Cost in US dollars, when the agent reports it.
    pub cost_usd: Option<f64>,
}

/// A permission request the agent is waiting on.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Ask {
    /// Answer with this id.
    pub ask_id: String,
    /// The ACP tool call that needs permission, unchanged.
    pub tool_call: Value,
    /// The choices, in the agent's order.
    pub options: Vec<AskOption>,
}

/// One choice of an [`Ask`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AskOption {
    /// Send this back as the answer.
    pub option_id: String,
    /// Shown on the button.
    pub name: String,
    /// The ACP kind: `allow_once`, `allow_always`, `reject_once`, `reject_always`.
    pub kind: String,
}

/// One entry of a session's history. `seq` starts at 1 per session and has no holes except
/// where an [`Update::Gap`] says so. On the wire: `{seq, at, kind, data}`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SessionUpdateRow {
    /// Position in the session's history.
    pub seq: u64,
    /// When it happened.
    pub at: Timestamp,
    /// What happened.
    #[serde(flatten)]
    pub update: Update,
}

/// A branch an AI session made.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionBranch {
    /// Its name, like `fix/login-redirect`.
    pub name: String,
    /// The pull request opened from it, once there is one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pr_url: Option<String>,
}

/// What a [`SessionUpdateRow`] records: `kind` names the variant and `data` holds its fields.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", content = "data", rename_all = "snake_case")]
pub enum Update {
    /// The prompt the user sent.
    User {
        /// The prompt.
        text: String,
        /// Files and images sent with it.
        #[serde(default)]
        attachments: Vec<Value>,
        /// The snapshot of its files taken just before it, to rewind to.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        checkpoint: Option<String>,
    },
    /// One ACP `SessionUpdate`, unchanged. Core never reads inside it.
    Acp(Value),
    /// The agent asked for permission.
    Ask(Ask),
    /// The user answered an [`Update::Ask`].
    Answer {
        /// The ask answered.
        ask_id: String,
        /// The option chosen.
        option_id: String,
    },
    /// A turn ended.
    TurnEnd {
        /// The ACP stop reason, like `end_turn` or `cancelled`.
        stop_reason: String,
        /// The turn's ACP `usage` (`inputTokens`, `outputTokens`, …), unchanged, when the agent
        /// reports it.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        usage: Option<Value>,
    },
    /// The session changed state.
    State {
        /// The new state.
        state: SessionState,
        /// Why, for [`SessionState::Failed`].
        #[serde(default, skip_serializing_if = "Option::is_none")]
        error: Option<String>,
    },
    /// The session's branches after a turn or a push.
    Branches {
        /// The branch checked out; `None` while the worktree is detached.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        current: Option<String>,
        /// Every branch it made that still exists, oldest first.
        names: Vec<String>,
    },
    /// The machine dropped the rows from `from` to `to` (its buffer overflowed).
    Gap {
        /// First missing seq.
        from: u64,
        /// Last missing seq.
        to: u64,
    },
    /// A kind this build does not know, or a known kind whose data it cannot read. Kept as
    /// sent, so it is relayed unchanged and never lost.
    #[serde(untagged)]
    Unknown {
        /// The kind as sent.
        kind: String,
        /// The data as sent.
        data: Value,
    },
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
