//! The machine link (contracts §Runner link): JSON text frames over `GET /api/runner/link`,
//! `{"t": "<type>", ...}`. [`Up`] goes machine → Core, [`Down`] goes Core → machine.
//! Terminal frames (`term.*`, in [`term`]) carry their bytes as binary frames.
//!
//! A frame type this build does not know parses as `Unknown` and the receiver skips it, so a
//! newer peer never breaks the link. Frames are never relayed, so unlike the REST types they
//! don't keep the unknown content.

use std::collections::BTreeMap;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::api::{AgentInfo, RepoBranches, SessionState, SessionUpdateRow};
use crate::ids::{DeviceId, SessionId, TerminalId};

mod instructions;
mod start;
pub mod term;

pub use instructions::instructions;
pub use start::*;

/// How long Core waits for a machine's reply to a request; the machine answers within it.
pub const REPLY_WITHIN: Duration = Duration::from_secs(10);
/// How long Core waits for a push, which reaches the network; the machine answers within it.
pub const PUSH_WITHIN: Duration = Duration::from_secs(60);

/// Machine → Core.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "t")]
pub enum Up {
    /// The first frame after connecting; sent again on a live link when what it reports changed
    /// (its slots, or an agent's check: a machine links before it checks its agents).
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
        /// Its memory in MB; older machines leave it out. A small machine makes AI Sessions slow.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        memory_mb: Option<u64>,
        /// The command-line tools an AI Session finds on its `PATH` there, of the ones the machine
        /// looks for (`git`, `gh`); older machines leave it out. One that lacks `gh` opens no pull
        /// request and reads no CI.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        tools: Option<Vec<String>>,
        /// The terminals it runs; Core ends the ones it doesn't list (machine restarted).
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        terminals: Vec<term::Mark>,
        /// The API version it speaks, [`crate::API`]; older machines leave it out (API 1). Core
        /// gives no new AI Sessions to a machine whose API is older than its own.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        api: Option<u32>,
        /// The update this machine is on now, if any: each hello says it again, so Core never shows
        /// one a restart ended.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        update: Option<crate::api::MachineUpdate>,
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
    /// Terminal bytes; a binary frame, never JSON.
    #[serde(skip)]
    TermOutput(term::Output),
    /// The answer to [`Down::TermAttach`]; a binary frame, never JSON.
    #[serde(skip)]
    TermReplay(term::Replay),
    /// A terminal ended, or couldn't start.
    #[serde(rename = "term.exit")]
    TermExit(term::Exit),
    /// A terminal opened, in this folder.
    #[serde(rename = "term.opened")]
    TermOpened(term::Opened),
    /// A terminal's program logged in (see [`term::Connected`]).
    #[serde(rename = "term.connected")]
    TermConnected(term::Connected),
    /// A terminal's last printed line and the title its shell set; throttled.
    #[serde(rename = "term.line")]
    TermLine(term::Line),
    /// How the update Core asked for ([`Down::RunnerUpdate`]) is going. Once it is in, the
    /// machine restarts and says so with its next hello's version.
    #[serde(rename = "runner.update")]
    RunnerUpdate(crate::api::MachineUpdate),
    /// The answer to [`Down::Ping`], with the machine's memory right now; older machines send
    /// it bare.
    #[serde(rename = "pong")]
    Pong {
        /// The memory a new process could still get, in MB.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        free_memory_mb: Option<u64>,
        /// The machine is short of memory: macOS says so itself (memory pressure), Linux has
        /// under a tenth of its memory left.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        low_memory: Option<bool>,
    },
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
    /// A session across repos was asked to change one without naming which.
    RepoRequired,
    /// The session has no repo with that name.
    NoSuchRepo,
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
    /// The branch of the repo each of `names` grew from, where the machine could tell: its diff
    /// and its pull request are against that one. Older machines leave it out.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub bases: BTreeMap<String, String>,
    /// Per repo, for a session across repos (then `current`, `names` and `bases` stay empty).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub repos: Vec<RepoBranches>,
}

/// The reply to [`Down::SessionPush`].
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

/// The reply to [`Down::HostKeys`].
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
        /// The kind of the person's own rule that answered it, for the answer's row.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        rule: Option<String>,
    },
    /// From its next turn, run on another account: the agent restarts and loads its session.
    /// Either way the machine records `note` as a [`crate::api::Update::Note`] row.
    #[serde(rename = "session.login")]
    SessionLogin {
        /// The session.
        session_id: SessionId,
        /// The account to switch to; `None` only says `note`.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        login: Option<Login>,
        /// What the person reads, like "Switched to work@example.com".
        note: String,
    },
    /// Something Ainkrad did for the session that its agent should know, like the pull request it
    /// opened: the agent hears `text` at the start of its next turn. No reply, no row.
    #[serde(rename = "session.tell")]
    SessionTell {
        /// The session.
        session_id: SessionId,
        /// What the agent is told: a sentence, or the notes that bear on the next prompt.
        text: String,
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
        /// What the person reads once the agent took it, when Core changed it for them, like
        /// "Moved to Opus". Recorded as a [`crate::api::Update::Note`] row.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        note: Option<String>,
    },
    /// Compute the session's diff. Answered by [`Up::Reply`] with `{files: [...]}`.
    #[serde(rename = "session.diff")]
    SessionDiff {
        /// Echoed in the reply.
        req: u64,
        /// The session.
        session_id: SessionId,
        /// Only this repo's files; every repo's when absent.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        repo: Option<String>,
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
        /// The repo, by name, in a session across repos; a single-repo session leaves it out.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        repo: Option<String>,
        /// Core's GitHub token for the repo's owner, held for this push only: the session's own
        /// may be gone (an ended session).
        #[serde(default, skip_serializing_if = "Option::is_none")]
        github: Option<GitHub>,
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
        /// The repo, by name, in a session across repos; a single-repo session leaves it out.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        repo: Option<String>,
    },
    /// Put the session's files back as a checkpoint holds them. Answered by [`Up::Reply`].
    #[serde(rename = "session.rewind")]
    SessionRewind {
        /// Echoed in the reply.
        req: u64,
        /// The session.
        session_id: SessionId,
        /// A checkpoint from one of its `user` rows; one across repos restores each of them.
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
        /// The repo, by name, in a session across repos; a single-repo session leaves it out.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        repo: Option<String>,
    },
    /// Install a missing agent (one its hello marks `installable`) in the background. The machine
    /// says [`Up::Hello`] with it `installing`, answers with [`Up::Reply`], and says hello again
    /// once it is done.
    #[serde(rename = "agent.install")]
    AgentInstall {
        /// Echoed in the reply.
        req: u64,
        /// The agent's id, like `gemini`.
        agent: String,
    },
    /// Run `slots` sessions at once from now on, and keep it in `config.toml`. The machine says
    /// [`Up::Hello`] again with the new count, then answers with [`Up::Reply`].
    #[serde(rename = "runner.slots")]
    RunnerSlots {
        /// Echoed in the reply.
        req: u64,
        /// 1 to 16.
        slots: u32,
    },
    /// Try a TCP connection to `host:port` for at most 3 s. Answered by [`Up::Reply`] with
    /// `{reachable: bool}`.
    #[serde(rename = "host.check")]
    HostCheck {
        /// Echoed in the reply.
        req: u64,
        /// A host name or an IP address.
        host: String,
        /// 1 to 65535.
        port: u16,
    },
    /// The host's SSH keys as the machine sees them, before a first connect, answered by
    /// [`Up::Reply`] with a [`HostKeysReply`]. With `trust` empty: `{known: true}` when the
    /// machine's `known_hosts` has the host, else `{known: false, keys: [{type, fingerprint}]}`
    /// from a key scan. With `trust`: the keys scanned again whose SHA256 fingerprints are in it
    /// are added to `known_hosts`, then `{known: true}`; a key that changed since is not.
    #[serde(rename = "host.keys")]
    HostKeys {
        /// Echoed in the reply.
        req: u64,
        /// A host name or an IP address.
        host: String,
        /// 1 to 65535.
        port: u16,
        /// The fingerprints the person trusted (`SHA256:…`).
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        trust: Vec<String>,
    },
    /// Remove the workspaces of ended sessions whose work is all on their origin. Core sends it
    /// once a day, with its GitHub tokens, so a private repo's origin can be checked.
    #[serde(rename = "workspace.clean")]
    WorkspaceClean {
        /// Core's GitHub tokens, removed from the machine once the clean is done.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        github: Option<GitHub>,
    },
    /// Update to Core's version: the machine downloads its build of `version` from `url`, checks
    /// it against the release key, and swaps it in once no AI Session runs there (at once with
    /// `now`, which stops them). It reports with [`Up::RunnerUpdate`].
    #[serde(rename = "runner.update")]
    RunnerUpdate {
        /// The version to install: Core's.
        version: String,
        /// The release folder with `latest.json`, its signature and the builds.
        url: String,
        /// Don't wait for the AI Sessions running there to finish.
        #[serde(default, skip_serializing_if = "std::ops::Not::not")]
        now: bool,
    },
    /// Open a terminal.
    #[serde(rename = "term.open")]
    TermOpen(term::Open),
    /// Typed bytes; a binary frame, never JSON.
    #[serde(skip)]
    TermInput(term::Input),
    /// Resize a terminal.
    #[serde(rename = "term.resize")]
    TermResize(term::Resize),
    /// Signal a terminal's foreground process group.
    #[serde(rename = "term.signal")]
    TermSignal {
        /// The terminal.
        term_id: TerminalId,
        /// One of the allowed signals.
        signal: term::Signal,
    },
    /// End a terminal: its process group is killed.
    #[serde(rename = "term.close")]
    TermClose {
        /// The terminal.
        term_id: TerminalId,
    },
    /// A viewer attached: answer with a [`term::Replay`] for it.
    #[serde(rename = "term.attach")]
    TermAttach(term::Attach),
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

#[cfg(test)]
mod tests;
