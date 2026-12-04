//! The machine link (contracts §Runner link): JSON text frames over `GET /api/runner/link`,
//! `{"t": "<type>", ...}`. `Up` goes machine → Core, `Down` goes Core → machine.
//! Terminal frames (`term.*`) arrive in M3. A frame type this build does not know parses as
//! `Unknown`; the receiver skips it, so a newer peer never breaks the link.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::api::{AgentInfo, SessionState, SessionUpdateRow};
use crate::ids::{DeviceId, SessionId};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "t")]
pub enum Up {
    /// The first frame after connecting.
    #[serde(rename = "hello")]
    Hello {
        version: String,
        platform: String,
        agents: Vec<AgentInfo>,
        sessions: Vec<SessionMark>,
    },
    /// Batches of up to 64 rows, or every 100 ms.
    #[serde(rename = "session.events")]
    SessionEvents {
        session_id: SessionId,
        events: Vec<SessionUpdateRow>,
    },
    #[serde(rename = "session.state")]
    SessionState {
        session_id: SessionId,
        state: SessionState,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        error: Option<String>,
    },
    /// The answer to a `Down` that carried `req`.
    #[serde(rename = "reply")]
    Reply {
        req: u64,
        ok: bool,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        data: Option<Value>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        error: Option<String>,
    },
    #[serde(rename = "pong")]
    Pong,
    #[serde(other)]
    Unknown,
}

/// Where a machine's copy of a session stands, sent in `hello`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionMark {
    pub id: SessionId,
    pub last_seq: u64,
    pub state: SessionState,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "t")]
pub enum Down {
    /// `ack`: the last seq Core stored per session, so the machine resends anything after it.
    #[serde(rename = "welcome")]
    Welcome { runner_id: DeviceId, ack: Vec<Ack> },
    /// Core stored up to `seq`; the machine may drop older buffered rows.
    #[serde(rename = "ack")]
    Ack(Ack),
    #[serde(rename = "session.start")]
    SessionStart(Box<SessionStart>),
    #[serde(rename = "session.prompt")]
    SessionPrompt {
        session_id: SessionId,
        text: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        attachments: Option<Vec<Value>>,
    },
    #[serde(rename = "session.answer")]
    SessionAnswer {
        session_id: SessionId,
        ask_id: String,
        option_id: String,
    },
    #[serde(rename = "session.cancel")]
    SessionCancel { session_id: SessionId },
    #[serde(rename = "session.end")]
    SessionEnd { session_id: SessionId },
    #[serde(rename = "session.mode")]
    SessionMode { session_id: SessionId, mode: String },
    /// Reply: `Up::Reply { data: {files: [...]} }`.
    #[serde(rename = "session.diff")]
    SessionDiff { req: u64, session_id: SessionId },
    #[serde(rename = "ping")]
    Ping,
    #[serde(other)]
    Unknown,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Ack {
    pub session_id: SessionId,
    pub seq: u64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SessionStart {
    pub session_id: SessionId,
    pub agent: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub repo_url: Option<String>,
    pub branch: String,
    pub base: String,
    pub prompt: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mode: Option<String>,
    #[serde(default)]
    pub env: BTreeMap<String, String>,
    /// The agent's login held on Core, if any.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub login: Option<Login>,
    /// The GitHub token held on Core, if any.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub github: Option<GitHub>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub resume: Option<Resume>,
}

/// A stored agent login: env vars (Claude's token) and/or files (Codex's `auth.json`, base64).
/// `Debug` never prints values.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct Login {
    pub version: u64,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub env: BTreeMap<String, String>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub files: BTreeMap<String, String>,
}

impl std::fmt::Debug for Login {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Login")
            .field("version", &self.version)
            .field("env", &self.env.keys().collect::<Vec<_>>())
            .field("files", &self.files.keys().collect::<Vec<_>>())
            .finish()
    }
}

#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct GitHub {
    pub token: String,
}

impl std::fmt::Debug for GitHub {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("GitHub { token: [redacted] }")
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Resume {
    pub acp_session_id: SessionId,
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn round_trip<T: Serialize + for<'de> Deserialize<'de> + PartialEq + std::fmt::Debug>(
        value: Value,
    ) -> T {
        let parsed: T = serde_json::from_value(value.clone()).unwrap();
        assert_eq!(
            serde_json::to_value(&parsed).unwrap(),
            value,
            "round trip changed the frame"
        );
        parsed
    }

    #[test]
    fn up_frames_match_contract() {
        let hello: Up = round_trip(json!({
            "t": "hello", "version": "0.1.0", "platform": "linux-x86_64",
            "agents": [{ "id": "claude", "name": "Claude Code", "ready": true },
                       { "id": "codex", "name": "Codex", "ready": false, "error": "not logged in" }],
            "sessions": [{ "id": "ses_1", "last_seq": 12, "state": "working" }]
        }));
        assert!(matches!(hello, Up::Hello { .. }));
        round_trip::<Up>(json!({ "t": "session.events", "session_id": "ses_1",
            "events": [{ "seq": 13, "at": "2026-12-04T10:00:00Z", "kind": "acp", "data": { "sessionUpdate": "plan" } }] }));
        round_trip::<Up>(
            json!({ "t": "session.state", "session_id": "ses_1", "state": "failed", "error": "spawn failed" }),
        );
        round_trip::<Up>(json!({ "t": "reply", "req": 7, "ok": true, "data": { "files": [] } }));
        round_trip::<Up>(json!({ "t": "pong" }));
    }

    #[test]
    fn down_frames_match_contract() {
        round_trip::<Down>(
            json!({ "t": "welcome", "runner_id": "dev_1", "ack": [{ "session_id": "ses_1", "seq": 12 }] }),
        );
        round_trip::<Down>(json!({ "t": "ack", "session_id": "ses_1", "seq": 13 }));
        let start: Down = round_trip(json!({
            "t": "session.start", "session_id": "ses_1", "agent": "codex",
            "repo_url": "https://github.com/example/demo.git", "branch": "ainkrad/demo", "base": "main",
            "prompt": "Add a README line", "mode": "default", "env": { "CI": "1" },
            "login": { "version": 3, "files": { "auth.json": "e30=" } },
            "github": { "token": "gho_example" },
            "resume": { "acp_session_id": "acp-1" }
        }));
        let Down::SessionStart(start) = start else {
            panic!("not session.start")
        };
        let debug = format!("{start:?}");
        assert!(
            !debug.contains("gho_example") && !debug.contains("e30="),
            "secrets leaked into Debug: {debug}"
        );
        round_trip::<Down>(
            json!({ "t": "session.prompt", "session_id": "ses_1", "text": "continue" }),
        );
        round_trip::<Down>(
            json!({ "t": "session.answer", "session_id": "ses_1", "ask_id": "a1", "option_id": "allow" }),
        );
        round_trip::<Down>(json!({ "t": "session.cancel", "session_id": "ses_1" }));
        round_trip::<Down>(json!({ "t": "session.end", "session_id": "ses_1" }));
        round_trip::<Down>(
            json!({ "t": "session.mode", "session_id": "ses_1", "mode": "default" }),
        );
        round_trip::<Down>(json!({ "t": "session.diff", "req": 8, "session_id": "ses_1" }));
        round_trip::<Down>(json!({ "t": "ping" }));
    }

    #[test]
    fn unknown_frames_parse_as_unknown() {
        let up: Up = serde_json::from_value(
            json!({ "t": "term.output", "term_id": "t1", "seq": 1, "data_b64": "" }),
        )
        .unwrap();
        assert_eq!(up, Up::Unknown);
        let down: Down =
            serde_json::from_value(json!({ "t": "session.fork", "session_id": "ses_1" })).unwrap();
        assert_eq!(down, Down::Unknown);
    }

    #[test]
    fn minimal_session_start_fills_defaults() {
        let start: Down = serde_json::from_value(json!({
            "t": "session.start", "session_id": "ses_1", "agent": "claude",
            "branch": "b", "base": "main", "prompt": "hi"
        }))
        .unwrap();
        let Down::SessionStart(start) = start else {
            panic!()
        };
        assert!(start.env.is_empty() && start.login.is_none() && start.github.is_none());
    }
}
