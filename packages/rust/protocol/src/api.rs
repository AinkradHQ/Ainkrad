//! REST and event bodies (contracts §REST API v1, §Events). Times are RFC 3339 UTC strings.
//! Readers ignore unknown fields; optional fields are left out when empty.

use serde::{Deserialize, Serialize};
use serde_json::Value;

/// `GET /api/health`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Health {
    pub ok: bool,
    pub api: u32,
    pub version: String,
    pub name: String,
}

/// Every non-2xx body: `{"error": {...}}`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ApiError {
    pub error: ErrorBody,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ErrorBody {
    pub code: ErrorCode,
    pub message: String,
    /// Only for `invalid`: field name → messages.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fields: Option<std::collections::BTreeMap<String, Vec<String>>>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ErrorCode {
    BadRequest,
    Unauthenticated,
    NotFound,
    Conflict,
    CursorExpired,
    Invalid,
    RunnerOffline,
    /// A code this build does not know yet.
    #[serde(other)]
    Unknown,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DeviceKind {
    App,
    Runner,
}

/// An app, a laptop or a machine that holds a token.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Device {
    pub id: String,
    pub name: String,
    pub kind: DeviceKind,
    pub platform: String,
    pub created_at: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_seen_at: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Project {
    pub id: String,
    pub name: String,
    pub repo_url: Option<String>,
    pub default_branch: Option<String>,
    pub runner_id: Option<String>,
    pub created_at: String,
    pub updated_at: String,
}

/// A machine as apps see it (`GET /runners`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Runner {
    pub id: String,
    pub name: String,
    pub platform: String,
    pub online: bool,
    pub agents: Vec<AgentInfo>,
    pub version: Option<String>,
    pub last_seen_at: Option<String>,
}

/// An agent a machine has configured, from its hello.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AgentInfo {
    pub id: String,
    pub name: String,
    pub ready: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SessionState {
    Starting,
    /// A turn is running.
    Working,
    /// The turn ended; ready for the next prompt.
    Waiting,
    /// A permission request is open.
    Asking,
    /// The machine restarted mid-turn; a prompt resumes it.
    Interrupted,
    Ended,
    /// The agent could not start (see `error`).
    Failed,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Session {
    pub id: String,
    pub project_id: String,
    pub runner_id: String,
    pub agent: String,
    pub title: String,
    pub state: SessionState,
    pub branch: String,
    pub mode: Option<String>,
    pub pending_ask: Option<Value>,
    pub usage: Usage,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
    pub created_at: String,
    pub updated_at: String,
}

#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
pub struct Usage {
    pub input: u64,
    pub output: u64,
    pub cost_usd: Option<f64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum UpdateKind {
    /// `{text, attachments}`: the prompt the user sent.
    User,
    /// One ACP `SessionUpdate`, unchanged.
    Acp,
    /// `{ask_id, tool_call, options}`.
    Ask,
    /// `{ask_id, option_id}`.
    Answer,
    /// `{stop_reason}`.
    TurnEnd,
    /// `{state, error?}`.
    State,
    /// `{from, to}`: the machine dropped updates.
    Gap,
}

/// One entry of a session's history. `seq` starts at 1 per session and has no holes except
/// where a `gap` row says so.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SessionUpdateRow {
    pub seq: u64,
    pub at: String,
    pub kind: UpdateKind,
    pub data: Value,
}

/// `GET /events`, `GET /events/stream`. `kind` stays a string: clients skip kinds they don't
/// know (`project.created`, `session.update`, `github.logged_in`, …).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Event {
    pub seq: i64,
    pub at: String,
    pub kind: String,
    pub subject: String,
    pub data: Value,
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn error_matches_contract_and_tolerates_new_codes() {
        let body = json!({ "error": { "code": "not_found", "message": "Project not found." } });
        let error: ApiError = serde_json::from_value(body.clone()).unwrap();
        assert_eq!(error.error.code, ErrorCode::NotFound);
        assert_eq!(serde_json::to_value(&error).unwrap(), body);

        let later = json!({ "error": { "code": "rate_limited", "message": "Slow down." } });
        let error: ApiError = serde_json::from_value(later).unwrap();
        assert_eq!(error.error.code, ErrorCode::Unknown);
    }

    #[test]
    fn session_matches_contract_example() {
        let body = json!({
            "id": "ses_01J", "project_id": "prj_01J", "runner_id": "dev_01J",
            "agent": "claude", "title": "Fix the login redirect", "state": "asking",
            "branch": "ainkrad/fix-login-redirect", "mode": "default",
            "pending_ask": null, "usage": { "input": 0, "output": 0, "cost_usd": null },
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
    fn update_rows_round_trip() {
        for kind in ["user", "acp", "ask", "answer", "turn_end", "state", "gap"] {
            let row = json!({ "seq": 3, "at": "2026-12-04T10:00:00Z", "kind": kind, "data": {} });
            let parsed: SessionUpdateRow = serde_json::from_value(row.clone()).unwrap();
            assert_eq!(serde_json::to_value(&parsed).unwrap(), row);
        }
    }
}
