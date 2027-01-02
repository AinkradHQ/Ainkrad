//! AI sessions as the REST API and the event log show them, and the rows of their history.

use std::collections::BTreeMap;

use jiff::Timestamp;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::ids::{DeviceId, LoginId, PermissionRuleId, ProjectId, SessionId};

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
    /// The agent account it runs on; `None` when Core holds none for its agent.
    #[serde(default)]
    pub login_id: Option<LoginId>,
    /// Core chose its model and may move it to a stronger one; false once the person chose one.
    #[serde(default)]
    pub model_auto: bool,
    /// The open permission request, while [`SessionState::Asking`].
    pub pending_ask: Option<Ask>,
    /// Tokens and cost so far.
    pub usage: Usage,
    /// Why it failed, for [`SessionState::Failed`].
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
    /// What it is doing right now (its latest tool call's title), while it works or asks.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub step: Option<String>,
    /// The first prompt, as written: a session that failed before its agent saw it can be started again.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub prompt: Option<String>,
    /// Put away: lists leave it out, search still finds it.
    #[serde(default)]
    pub archived: bool,
    /// Why none of its requests is answered for the person any more, away or not.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub answers_stopped: Option<AnswersStopped>,
    /// What it needs from the person before it can go on, once it stopped without finishing.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub needs: Option<Needs>,
    /// Since when it has been working without a pause; absent unless it is working.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub working_since: Option<Timestamp>,
    /// What it reaches GitHub with, in a sentence; absent unless Core has a GitHub App.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub github_access: Option<String>,
    /// When it started.
    pub created_at: Timestamp,
    /// When it last changed.
    pub updated_at: Timestamp,
}

/// Why a session that stopped isn't simply done, in one line for the person.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Needs {
    /// What kind of stop it is.
    pub kind: NeedsKind,
    /// The line: its question, what blocks it, or what broke.
    pub text: String,
}

/// The ways a session stops without finishing.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum NeedsKind {
    /// Its answer ended with a question for the person.
    Question,
    /// It can't go on until something outside it changes: a limit, a login, a missing tool.
    Blocked,
    /// Its agent or provider broke.
    Failed,
    /// A kind this build does not know, kept as sent.
    #[serde(untagged)]
    Unknown(String),
}

/// Why a session's requests all wait for the person.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AnswersStopped {
    /// The person refused its requests several times in a row, or twenty times in all.
    Refused,
    /// It took something in from outside its folder: a web page, or a file elsewhere.
    Outside,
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
    /// The step only edits files inside the session's own folder, none of them one that runs
    /// by itself (git hooks, CI, agent instructions, package scripts) or holds secrets. Only
    /// the machine can tell: it knows where the folder is.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub edits_inside: bool,
    /// A command: it is given the session's own folder to run in, or none. Only the machine can
    /// tell.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub runs_inside: bool,
    /// A command made of several: each one, in order. Said by the machine; empty for a single
    /// command and for one a shell would read more into.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub parts: Vec<AskPart>,
    /// The command's kind, when the person can always allow it ([`PermissionRule`]). Said by
    /// Core, whatever a machine sends.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub always: Option<String>,
}

/// One command of a request that runs several.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AskPart {
    /// Its words.
    pub command: String,
    /// It only reads inside the session's folder.
    pub reads: bool,
}

/// A kind of command the person always allows in a project.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PermissionRule {
    /// The rule.
    pub id: PermissionRuleId,
    /// The project it holds in.
    pub project_id: ProjectId,
    /// The kind of command it allows: `gh run view --log`.
    pub kind: String,
    /// The session whose request it was made from, while that session exists.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub session_id: Option<SessionId>,
    /// How many requests it has answered.
    pub used: u32,
    /// When it last answered one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub used_at: Option<Timestamp>,
    /// When the person made it.
    pub created_at: Timestamp,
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
    /// The repo it is in, by name in the project; left out in events stored before sessions
    /// spanned repos.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub repo: Option<String>,
    /// Its name, like `fix/login-redirect`.
    pub name: String,
    /// The pull request opened from it, once there is one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pr_url: Option<String>,
    /// The branch of the repo it grew from, which its pull request targets; left out while only
    /// the session's own base is known.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub base: Option<String>,
    /// What the checks say about its pull request's last commit; left out until Core read them,
    /// and once the pull request is merged or closed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub checks: Option<super::Checks>,
}

/// A pull request's own words on GitHub.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PullRequestText {
    /// Its number in the repo.
    pub number: u64,
    /// Its web address.
    pub url: String,
    /// Its title.
    pub title: String,
    /// Its description (markdown); empty when it has none.
    pub body: String,
    /// It is a draft: not yet up for review.
    pub draft: bool,
}

/// One repo's branches in a session across repos.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct RepoBranches {
    /// The repo's name in the project: its folder in the session.
    pub repo: String,
    /// The branch checked out; `None` while its worktree is detached.
    #[serde(default)]
    pub current: Option<String>,
    /// Every branch the session made in it that still exists, oldest first.
    #[serde(default)]
    pub names: Vec<String>,
    /// The branch of the repo each of `names` grew from, where the machine could tell.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub bases: BTreeMap<String, String>,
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
        /// The kind of the person's own rule ([`PermissionRule`]) that answered it.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        rule: Option<String>,
    },
    /// A turn ended.
    TurnEnd {
        /// The ACP stop reason, like `end_turn` or `cancelled`.
        stop_reason: String,
        /// The turn's ACP `usage` (`inputTokens`, `outputTokens`, …), unchanged, when the agent
        /// reports it.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        usage: Option<Value>,
        /// The agent's refusal, for `stop_reason` `error`: a usage limit, a rejected login.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        error: Option<String>,
        /// With `error`: the Core account the agent ran on, when it had one. Only the agent's own
        /// refusals carry it, so only they can mark an account limited or expired.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        login_id: Option<LoginId>,
        /// Work of its own goes on after the turn (a command in the background, a turn the agent
        /// started itself): the session keeps working until the machine says it waits.
        #[serde(default, skip_serializing_if = "std::ops::Not::not")]
        busy: bool,
        /// What the agent's last words ask of the person, when it stopped with a question or blocked.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        needs: Option<Needs>,
    },
    /// The session changed state.
    State {
        /// The new state.
        state: SessionState,
        /// Why, for [`SessionState::Failed`].
        #[serde(default, skip_serializing_if = "Option::is_none")]
        error: Option<String>,
        /// When the agent itself refused to open or load the session: the Core account it ran on.
        /// A workspace or git failure never carries it.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        login_id: Option<LoginId>,
    },
    /// The session's branches after a turn or a push.
    Branches {
        /// The branch checked out; `None` while the worktree is detached.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        current: Option<String>,
        /// Every branch it made that still exists, oldest first.
        names: Vec<String>,
        /// The branch of the repo each of `names` grew from, where the machine could tell.
        #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
        bases: BTreeMap<String, String>,
        /// Per repo, for a session across repos (then `current`, `names` and `bases` stay
        /// empty); left out for a single repo.
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        repos: Vec<RepoBranches>,
    },
    /// A quiet line for the person, like "Switched to work@example.com".
    Note {
        /// The line.
        text: String,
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
