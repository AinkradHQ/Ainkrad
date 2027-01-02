//! What a project's page and card show beside its sessions: facts from GitHub about each repo
//! (`GET /api/projects/{id}/facts`) and what its sessions did (`GET /api/projects/{id}/timeline`).

use std::collections::BTreeMap;

use jiff::Timestamp;
use serde::{Deserialize, Serialize};

use crate::ids::SessionId;

/// `GET /api/projects/{id}/facts`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ProjectFacts {
    /// One per repo of the project, in its order.
    pub repos: Vec<RepoFacts>,
    /// When this answer was put together; each repo's facts may be up to 10 minutes older.
    pub fetched_at: Timestamp,
}

/// What GitHub says about one repo of a project.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct RepoFacts {
    /// The repo's name in the project.
    pub repo: String,
    /// Whether the facts could be fetched; when not, the lists are empty and `reason` says why.
    pub fetch_state: FetchState,
    /// Why they couldn't, as a sentence to show.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
    /// Its languages by share of code, largest first; the shares add up to 1.
    #[serde(default)]
    pub languages: Vec<Language>,
    /// Commits on the default branch since the first of this month.
    #[serde(default)]
    pub commits_this_month: u32,
    /// Commits per week for the last 12 weeks, oldest first. Empty while `pending`.
    #[serde(default)]
    pub weekly_commits: Vec<u32>,
    /// GitHub is still counting the weekly commits: ask again in a moment.
    #[serde(default)]
    pub pending: bool,
    /// The newest commit on the default branch.
    #[serde(default)]
    pub last_commit: Option<LastCommit>,
    /// Every open pull request, not only the sessions' own; newest first.
    #[serde(default)]
    pub open_pull_requests: Vec<OpenPullRequest>,
    /// Its branches, most recently committed to first.
    #[serde(default)]
    pub branches: Vec<RepoBranch>,
    /// Its most recently merged pull requests (up to 30), for the timeline's "Merged #N".
    #[serde(default)]
    pub merged_pull_requests: Vec<MergedPullRequest>,
}

/// A merged pull request of a repo.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MergedPullRequest {
    /// Its number in the repo.
    pub number: u64,
    /// Its page on GitHub.
    pub url: String,
    /// The branch it merged.
    pub branch: String,
    /// When it was merged.
    pub merged_at: Timestamp,
}

/// Whether a repo's facts could be fetched.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FetchState {
    /// Fetched.
    Ok,
    /// Not fetched: not a GitHub repo, no GitHub login, no access, or GitHub is down.
    CantFetch,
    /// A state this build does not know, kept as sent.
    #[serde(untagged)]
    Unknown(String),
}

/// One language of a repo.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Language {
    /// Like `Rust`.
    pub name: String,
    /// Its share of the repo's code, from 0 to 1.
    pub share: f64,
}

/// A commit, shortly.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LastCommit {
    /// Its full id.
    pub sha: String,
    /// The first line of its message.
    pub message: String,
    /// When it was committed.
    pub at: Timestamp,
}

/// An open pull request.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct OpenPullRequest {
    /// Its number in the repo.
    pub number: u64,
    /// Its title.
    pub title: String,
    /// Its page on GitHub.
    pub url: String,
    /// The branch it would merge.
    pub branch: String,
    /// Who opened it; absent for a deleted account.
    #[serde(default)]
    pub author: Option<String>,
    /// When it was opened.
    pub created_at: Timestamp,
    /// It is a draft.
    pub draft: bool,
    /// The branch it goes into. Empty in a copy kept before Core read it.
    #[serde(default)]
    pub base: String,
    /// Its branch lives in a fork, not in this repo.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub from_fork: bool,
    /// What the checks say about its last commit.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub checks: Option<Checks>,
}

/// What GitHub's checks (CI) say about a pull request's last commit, as Core last read it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Checks {
    /// Where they stand.
    pub state: ChecksState,
    /// When that commit was made: how long they have run, or how long none has started.
    pub since: Timestamp,
}

/// Where a commit's checks stand.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ChecksState {
    /// No check has started for it.
    None,
    /// Some are still running or waiting.
    Running,
    /// One failed.
    Failed,
    /// All passed.
    Passed,
}

/// A branch of a repo.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RepoBranch {
    /// Its name.
    pub name: String,
    /// When its newest commit was made.
    #[serde(default)]
    pub last_commit_at: Option<Timestamp>,
    /// A live AI Session of the project has it, so it can't be deleted.
    #[serde(default)]
    pub in_session: bool,
    /// The commits that exist only on it, not on the repo's default branch: what deleting it would
    /// lose. Absent for a branch with a pull request, open or merged, and when GitHub didn't say.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ahead: Option<u32>,
}

/// `GET /api/projects/{id}/timeline`: a page of what the project's sessions did, oldest first.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Timeline {
    /// Oldest first; the newest is last.
    pub events: Vec<TimelineEvent>,
    /// Pass as `before` for the page of earlier events; `None` when there are none.
    pub next: Option<String>,
}

/// One thing a session did.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct TimelineEvent {
    /// When.
    pub at: Timestamp,
    /// What.
    pub kind: TimelineKind,
    /// The session.
    pub session_id: SessionId,
    /// The session's title now.
    pub session_title: String,
    /// The repo it was about, by name in the project (for `pr_opened`).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub repo: Option<String>,
    /// A line to show: the prompt, the question, the error, the pull request's address.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    /// The pull request's number, for `pr_opened`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub number: Option<u64>,
}

/// The kinds of [`TimelineEvent`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TimelineKind {
    /// The session was created.
    Started,
    /// A prompt started a turn.
    Working,
    /// The agent asked for permission.
    Asked,
    /// The question was answered.
    Answered,
    /// A turn ended; it waits for the next prompt.
    Ready,
    /// A pull request was opened from it.
    PrOpened,
    /// One of its pull requests was merged.
    PrMerged,
    /// It was ended.
    Done,
    /// It failed.
    Failed,
    /// A kind this build does not know, kept as sent.
    #[serde(untagged)]
    Unknown(String),
}

/// `DELETE /api/projects/{id}/repos/{repo}/branches`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeletedBranches {
    /// The branches that are gone now, deleted here or before; one GitHub refused isn't listed.
    pub deleted: Vec<String>,
    /// Each branch deleted here and the commit it pointed at, for Undo; empty when GitHub didn't say.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub shas: BTreeMap<String, String>,
}

/// `POST /api/projects/{id}/repos/{repo}/branches`: a branch made again at a commit (Undo of a delete).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BranchRef {
    /// The branch's name.
    pub name: String,
    /// The commit the branch points at.
    pub sha: String,
}
