//! What a machine answers with inside [`Up::Reply`](super::Up::Reply), and what its hello says
//! of its sessions.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::api::{RepoBranches, SessionState};
use crate::ids::SessionId;

/// The session's branches, as a machine reports them in a reply.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct BranchesReply {
    /// The branch checked out; `None` while the worktree is detached.
    #[serde(default)]
    pub current: Option<String>,
    /// Every branch it made that still exists, oldest first.
    #[serde(default)]
    pub names: Vec<String>,
    /// The branch of the repo each of `names` grew from, where the machine could tell: its diff
    /// and its pull request are against that one. Older machines leave it out.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub bases: BTreeMap<String, String>,
    /// Per repo, for a session across repos (then `current`, `names` and `bases` stay empty).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub repos: Vec<RepoBranches>,
}

/// The reply to [`Down::SessionPush`](super::Down::SessionPush).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PushReply {
    /// The branch pushed.
    pub branch: String,
    /// Its last commit's subject.
    pub subject: String,
    /// The subjects of the commits this push sent that no remote branch had, newest first (at most
    /// 20): the pull request's summary. Older machines leave it out.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub commits: Vec<String>,
    /// The repo's pull request template, when it has one (at most 8 KB).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub template: Option<String>,
    /// The session's branches after the push; left out when they couldn't be read, and Core
    /// keeps the list it has.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub branches: Option<BranchesReply>,
}

/// The reply to [`Down::HostKeys`](super::Down::HostKeys).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HostKeysReply {
    /// The machine's `known_hosts` has the host (or, with `trust`, now has it).
    pub known: bool,
    /// The keys a scan found, when not `known`.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub keys: Vec<HostKey>,
}

/// One SSH key of a host, as the fingerprint card shows it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HostKey {
    /// The key type, like `ED25519`.
    #[serde(rename = "type")]
    pub kind: String,
    /// Its SHA256 fingerprint (`SHA256:…`).
    pub fingerprint: String,
}

/// Where a machine's copy of a session stands, sent in [`Up::Hello`](super::Up::Hello).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionMark {
    /// The session.
    pub id: SessionId,
    /// The last `seq` the machine holds.
    pub last_seq: u64,
    /// Its state on the machine.
    pub state: SessionState,
}

/// Why a request failed, in [`Up::Reply`](super::Up::Reply): Core turns each into its own sentence.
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
    /// A session across repos was asked to change one without naming which.
    RepoRequired,
    /// The session has no repo with that name.
    NoSuchRepo,
    /// GitHub refused a push that changes a workflow file: the token may not write workflows.
    WorkflowRefused,
    /// Anything else, or a code this build does not know.
    #[serde(other)]
    Other,
}
