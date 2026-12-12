//! The machine link (contracts §Runner link): JSON text frames over `GET /api/runner/link`,
//! `{"t": "<type>", ...}`. [`Up`] goes machine → Core, [`Down`] goes Core → machine.
//! Terminal frames (`term.*`) arrive in M3.
//!
//! A frame type this build does not know parses as `Unknown` and the receiver skips it, so a
//! newer peer never breaks the link. Frames are never relayed, so unlike the REST types they
//! don't keep the unknown content.

use std::collections::BTreeMap;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::api::{AgentInfo, SessionState, SessionUpdateRow};
use crate::ids::{DeviceId, SessionId};

/// How long Core waits for a machine's reply to a request; the machine answers within it.
pub const REPLY_WITHIN: Duration = Duration::from_secs(10);
/// How long Core waits for a push, which reaches the network; the machine answers within it.
pub const PUSH_WITHIN: Duration = Duration::from_secs(60);

/// Machine → Core.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "t")]
pub enum Up {
    /// The first frame after connecting.
    #[serde(rename = "hello")]
    Hello {
        /// The machine's `ainkrad` version.
        version: String,
        /// OS and architecture, like `linux-x86_64`.
        platform: String,
        /// Its configured agents and whether each is ready.
        agents: Vec<AgentInfo>,
        /// Where its copy of each live session stands.
        sessions: Vec<SessionMark>,
        /// How many sessions it runs at once (`max_sessions`); older machines leave it out.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        slots: Option<u32>,
    },
    /// New history rows: batches of up to 64, or every 100 ms.
    #[serde(rename = "session.events")]
    SessionEvents {
        /// The session they belong to.
        session_id: SessionId,
        /// The rows, in `seq` order.
        events: Vec<SessionUpdateRow>,
    },
    /// The session changed state.
    #[serde(rename = "session.state")]
    SessionState {
        /// The session.
        session_id: SessionId,
        /// Its new state.
        state: SessionState,
        /// Why, for a failure.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        error: Option<String>,
    },
    /// The answer to a [`Down`] frame that carried `req`.
    #[serde(rename = "reply")]
    Reply {
        /// The `req` being answered.
        req: u64,
        /// Whether it worked.
        ok: bool,
        /// The result, when it worked.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        data: Option<Value>,
        /// Why not, when it didn't.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        error: Option<String>,
        /// What went wrong, for the cases Core tells the person apart; older machines leave it out.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        code: Option<ReplyError>,
    },
    /// The answer to [`Down::Ping`].
    #[serde(rename = "pong")]
    Pong,
    /// A frame type this build does not know. Skip it.
    #[serde(other)]
    Unknown,
}

/// Why a request failed, in [`Up::Reply`]: Core turns each into its own sentence.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ReplyError {
    /// The session has no repo (or no worktree) on this machine.
    NoRepo,
    /// A push from a worktree with no branch, and none was named.
    NoBranchName,
    /// A branch with that name is there already.
    BranchExists,
    /// A name git doesn't accept as a branch.
    BadBranchName,
    /// The session has no branch with that name.
    NoSuchBranch,
    /// The branch the session started from, which a push or rename never touches.
    BaseBranch,
    /// The branch checked out isn't the one Core expected.
    BranchMoved,
    /// A patch to take back no longer matches the files.
    PatchMismatch,
    /// Anything else, or a code this build does not know.
    #[serde(other)]
    Other,
}

/// The session's branches, as a machine reports them in a reply.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct BranchesReply {
    /// The branch checked out; `None` while the worktree is detached.
    #[serde(default)]
    pub current: Option<String>,
    /// Every branch it made that still exists, oldest first.
    #[serde(default)]
    pub names: Vec<String>,
}

/// The reply to [`Down::SessionPush`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PushReply {
    /// The branch pushed.
    pub branch: String,
    /// Its last commit's subject.
    pub subject: String,
    /// The session's branches after the push; left out when they couldn't be read, and Core
    /// keeps the list it has.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub branches: Option<BranchesReply>,
}

/// Where a machine's copy of a session stands, sent in [`Up::Hello`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionMark {
    /// The session.
    pub id: SessionId,
    /// The last `seq` the machine holds.
    pub last_seq: u64,
    /// Its state on the machine.
    pub state: SessionState,
}

/// Core → machine.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "t")]
pub enum Down {
    /// The answer to [`Up::Hello`].
    #[serde(rename = "welcome")]
    Welcome {
        /// The machine's device id.
        runner_id: DeviceId,
        /// The last seq Core stored per session; the machine resends anything after it.
        ack: Vec<Ack>,
    },
    /// Core stored up to `seq`; the machine may drop older buffered rows.
    #[serde(rename = "ack")]
    Ack(Ack),
    /// Start a session.
    #[serde(rename = "session.start")]
    SessionStart(Box<SessionStart>),
    /// The user's next turn.
    #[serde(rename = "session.prompt")]
    SessionPrompt {
        /// The session.
        session_id: SessionId,
        /// The prompt.
        text: String,
        /// Files and images sent with it.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        attachments: Option<Vec<Value>>,
    },
    /// The user answered a permission request.
    #[serde(rename = "session.answer")]
    SessionAnswer {
        /// The session.
        session_id: SessionId,
        /// The ask answered.
        ask_id: String,
        /// The option chosen.
        option_id: String,
    },
    /// Stop the current turn.
    #[serde(rename = "session.cancel")]
    SessionCancel {
        /// The session.
        session_id: SessionId,
    },
    /// End the session and free the agent.
    #[serde(rename = "session.end")]
    SessionEnd {
        /// The session.
        session_id: SessionId,
    },
    /// Switch the agent's mode.
    #[serde(rename = "session.mode")]
    SessionMode {
        /// The session.
        session_id: SessionId,
        /// An ACP mode id.
        mode: String,
    },
    /// Change one of the agent's settings, like its model or effort (ACP `session/set_config_option`).
    #[serde(rename = "session.config")]
    SessionConfig {
        /// The session.
        session_id: SessionId,
        /// The setting's id, as the agent reported it (`model`, `effort`).
        config_id: String,
        /// One of its values.
        value: String,
    },
    /// Compute the session's diff. Answered by [`Up::Reply`] with `{files: [...]}`.
    #[serde(rename = "session.diff")]
    SessionDiff {
        /// Echoed in the reply.
        req: u64,
        /// The session.
        session_id: SessionId,
    },
    /// Push one of the session's branches to the repo; on the branch checked out, commit what is
    /// left uncommitted (with `message`) first. Answered by [`Up::Reply`] with a [`PushReply`],
    /// within [`PUSH_WITHIN`].
    #[serde(rename = "session.push")]
    SessionPush {
        /// Echoed in the reply.
        req: u64,
        /// The session.
        session_id: SessionId,
        /// The branch; the one checked out when absent. In a detached worktree, it is made.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        branch: Option<String>,
        /// The commit message, for changes not yet committed.
        message: String,
    },
    /// Name the branch checked out `name`, or make it there when the worktree has no branch yet.
    /// Answered by [`Up::Reply`] with a [`BranchesReply`].
    #[serde(rename = "session.branch")]
    SessionBranch {
        /// Echoed in the reply.
        req: u64,
        /// The session.
        session_id: SessionId,
        /// The new name.
        name: String,
        /// The branch Core expects checked out (`None`: detached); a different one is refused.
        #[serde(default)]
        from: Option<String>,
    },
    /// Put the session's files back as a checkpoint holds them. Answered by [`Up::Reply`].
    #[serde(rename = "session.rewind")]
    SessionRewind {
        /// Echoed in the reply.
        req: u64,
        /// The session.
        session_id: SessionId,
        /// A checkpoint from one of its `user` rows.
        checkpoint: String,
    },
    /// List the files in the session's worktree, tracked and new (ignored ones left out).
    /// Answered by [`Up::Reply`] with `{files: [...]}`.
    #[serde(rename = "session.files")]
    SessionFiles {
        /// Echoed in the reply.
        req: u64,
        /// The session.
        session_id: SessionId,
    },
    /// Undo one hunk in the session's worktree: `patch` (a file header and one hunk) is applied
    /// in reverse. Answered by [`Up::Reply`].
    #[serde(rename = "session.revert")]
    SessionRevert {
        /// Echoed in the reply.
        req: u64,
        /// The session.
        session_id: SessionId,
        /// The unified diff to take back.
        patch: String,
    },
    /// Are you there? Answered by [`Up::Pong`].
    #[serde(rename = "ping")]
    Ping,
    /// A frame type this build does not know. Skip it.
    #[serde(other)]
    Unknown,
}

/// Core stored a session's rows up to `seq`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Ack {
    /// The session.
    pub session_id: SessionId,
    /// The last stored seq.
    pub seq: u64,
}

/// Everything a machine needs to start a session.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SessionStart {
    /// The new session.
    pub session_id: SessionId,
    /// The agent's config key, like `claude`.
    pub agent: String,
    /// The repo to clone, if the project has one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub repo_url: Option<String>,
    /// A branch to start on; without one the worktree starts detached at `base` and the agent
    /// makes its own branches.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub branch: Option<String>,
    /// The branch it starts from.
    pub base: String,
    /// The first prompt.
    pub prompt: String,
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
}

/// A stored agent login: env vars (Claude's token) and/or files (Codex's `auth.json`, base64).
/// `Debug` never prints values.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct Login {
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
            .field("version", &self.version)
            .field("env", &self.env.keys().collect::<Vec<_>>())
            .field("files", &self.files.keys().collect::<Vec<_>>())
            .finish()
    }
}

/// The GitHub token held on Core. `Debug` never prints it.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct GitHub {
    /// An OAuth token with `repo` scope.
    pub token: String,
}

impl std::fmt::Debug for GitHub {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("GitHub { token: [redacted] }")
    }
}

/// Which ACP session to load.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Resume {
    /// The agent's own session id.
    pub acp_session_id: String,
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn round_trip<T>(value: Value) -> T
    where
        T: Serialize + for<'de> Deserialize<'de> + PartialEq + std::fmt::Debug,
    {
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
        let failed: Up = round_trip(
            json!({ "t": "reply", "req": 8, "ok": false, "error": "taken", "code": "branch_exists" }),
        );
        assert!(matches!(
            failed,
            Up::Reply {
                code: Some(ReplyError::BranchExists),
                ..
            }
        ));
        let newer: Up = serde_json::from_value(
            json!({ "t": "reply", "req": 9, "ok": false, "code": "disk_full" }),
        )
        .unwrap();
        assert!(matches!(
            newer,
            Up::Reply {
                code: Some(ReplyError::Other),
                ..
            }
        ));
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
            panic!("not session.start")
        };
        assert!(start.env.is_empty() && start.login.is_none() && start.github.is_none());
    }
}
