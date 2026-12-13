//! What Core asks of a session's machine and waits for: its files, diff, a rewind or revert, a
//! push and pull request, a branch name. Each is one request answered by one `reply`.

use std::time::Duration;

use ainkrad_protocol::api;
use ainkrad_protocol::link::{
    BranchesReply, Down, PUSH_WITHIN, PushReply, REPLY_WITHIN, ReplyError,
};
use laravel::db;
use serde_json::Value;

use crate::http::errors::problem;
use crate::hub::{Hub, NoReply, Reply};
use crate::models::{Project, Session};
use crate::session_state::{Action, Snapshot};
use crate::session_updates;
use crate::sessions::check;

/// Said when the agent is busy with the files, or hasn't started.
const BUSY: &str = "Stop it first: it's working on these files.";
/// Said before the session has a worktree.
const NOT_STARTED: &str = "The session hasn't started yet.";

/// The session's files from its machine, for `@` mentions: `{files: [...]}`.
pub async fn files(session: &Session) -> laravel::Result<Value> {
    check(session, Action::Diff, NOT_STARTED)?;
    let session_id = session.id.clone().into();
    let reply = request(session, REPLY_WITHIN, |req| Down::SessionFiles {
        req,
        session_id,
    })
    .await?;
    answered(
        session,
        reply,
        "list the files",
        "The machine couldn't list the files.",
    )
}

/// The session's changes against its base, computed by the machine.
pub async fn diff(session: &Session) -> laravel::Result<Value> {
    check(session, Action::Diff, NOT_STARTED)?;
    let session_id = session.id.clone().into();
    let reply = request(session, REPLY_WITHIN, |req| Down::SessionDiff {
        req,
        session_id,
        repo: None,
    })
    .await?;
    answered(
        session,
        reply,
        "compute a diff",
        "The machine couldn't compute the diff.",
    )
}

/// Puts the session's files back as a checkpoint holds them, on its machine.
pub async fn rewind(session: &Session, checkpoint: String) -> laravel::Result<()> {
    check(session, Action::Files, BUSY)?;
    let session_id = session.id.clone().into();
    let reply = request(session, REPLY_WITHIN, |req| Down::SessionRewind {
        req,
        session_id,
        checkpoint,
    })
    .await?;
    answered(
        session,
        reply,
        "rewind",
        "The machine couldn't put the files back.",
    )
    .map(drop)
}

/// Takes one hunk back in the session's worktree, on its machine.
pub async fn revert(session: &Session, patch: String) -> laravel::Result<()> {
    check(session, Action::Files, BUSY)?;
    let session_id = session.id.clone().into();
    let reply = request(session, REPLY_WITHIN, |req| Down::SessionRevert {
        req,
        session_id,
        patch,
        repo: None,
    })
    .await?;
    answered(
        session,
        reply,
        "revert a hunk",
        "The machine couldn't take the change back.",
    )
    .map(drop)
}

/// Pushes one of the session's branches (the one checked out when `branch` is `None`; in a
/// worktree with no branch yet, `branch` is made) and opens its pull request, or finds the one
/// already open. Its title is the branch's last commit, so each branch reads as its own change.
pub async fn open_pr(mut session: Session, branch: Option<String>) -> laravel::Result<Session> {
    check(&session, Action::Files, BUSY)?;
    let project = Project::find(&session.project_id)
        .await?
        .ok_or_else(|| problem(409, "This session's project was deleted."))?;
    let url = project
        .repo_url
        .clone()
        .ok_or_else(|| problem(409, "This project has no repo to open a pull request on."))?;
    let session_id = session.id.clone().into();
    let message = session.title.clone();
    let reply = request(&session, PUSH_WITHIN, |req| Down::SessionPush {
        req,
        session_id,
        branch,
        message,
        repo: None,
    })
    .await?;
    let data = answered(
        &session,
        reply,
        "push",
        "The machine couldn't push the branch.",
    )?;
    let pushed: PushReply = serde_json::from_value(data)
        .map_err(|_| problem(502, "The machine's answer couldn't be read."))?;
    // Saved before GitHub is asked, so a failed pull request still shows the pushed branch.
    save_branches(&mut session, pushed.branches, &pushed.branch, None).await?;
    let title = Some(pushed.subject)
        .filter(|subject| !subject.is_empty())
        .unwrap_or_else(|| session.title.clone());
    let base = (session.base != "HEAD").then(|| session.base.clone());
    let body = format!(
        "From an AI Session. Its task:\n\n> {}",
        session.prompt.replace('\n', "\n> ")
    );
    let pr = crate::github::open_pr(&url, &pushed.branch, base.as_deref(), &title, &body).await?;
    save_branches(&mut session, None, &pushed.branch, Some(pr)).await?;
    Ok(session)
}

/// Renames the branch the session is on (or makes one for changes made without), before its
/// pull request opens.
pub async fn name_branch(mut session: Session, name: String) -> laravel::Result<Session> {
    check(&session, Action::Files, BUSY)?;
    if session.pull_request_open() {
        return Err(problem(
            409,
            "Its pull request is open from this branch, so its name stays.",
        ));
    }
    let session_id = session.id.clone().into();
    // The machine refuses when another branch is checked out than the one renamed here.
    let from = session.branch.clone();
    let reply = request(&session, REPLY_WITHIN, |req| Down::SessionBranch {
        req,
        session_id,
        name,
        from,
        repo: None,
    })
    .await?;
    let data = answered(
        &session,
        reply,
        "name the branch",
        "The machine couldn't rename the branch.",
    )?;
    let branches: BranchesReply = serde_json::from_value(data)
        .map_err(|_| problem(502, "The machine's answer couldn't be read."))?;
    db::transaction(async |_| {
        let mut fresh = session_updates::locked(&session.id).await?;
        let mut snapshot = Snapshot::of(&fresh);
        snapshot.branches(branches.current.clone(), &branches.names);
        session_updates::save(&mut fresh, snapshot).await?;
        session = fresh;
        Ok(())
    })
    .await?;
    Ok(session)
}

/// Applies a push to the session as stored now (rows may have changed it while the machine
/// worked): the branches the machine reported, if any, and `pushed` with its pull request.
async fn save_branches(
    session: &mut Session,
    reported: Option<BranchesReply>,
    pushed: &str,
    pr: Option<String>,
) -> laravel::Result<()> {
    db::transaction(async |_| {
        let mut fresh = session_updates::locked(&session.id).await?;
        let mut snapshot = Snapshot::of(&fresh);
        if let Some(BranchesReply { current, names, .. }) = &reported {
            snapshot.branches(current.clone(), names);
        }
        match snapshot.branches.iter_mut().find(|b| b.name == pushed) {
            Some(entry) => entry.pr_url = pr.clone().or(entry.pr_url.take()),
            None => snapshot.branches.push(api::SessionBranch {
                name: pushed.to_owned(),
                pr_url: pr.clone(),
            }),
        }
        session_updates::save(&mut fresh, snapshot).await?;
        *session = fresh;
        Ok(())
    })
    .await
}

/// Sends a request to the session's machine and waits up to `within` for its reply.
async fn request(
    session: &Session,
    within: Duration,
    make: impl FnOnce(u64) -> Down,
) -> laravel::Result<Reply> {
    let hub = laravel::resolve::<Hub>().await?;
    hub.request_within(&session.runner_id, within, make)
        .await
        .map_err(|why| match why {
            NoReply::Offline => problem(503, "That machine isn't connected."),
            NoReply::Timeout => problem(503, "The machine didn't answer in time. Try again."),
        })
}

/// The reply's data, or a 409 that says why it failed. `what` finishes "the machine couldn't …"
/// in the log; `failed` is said for a failure Core doesn't tell apart.
fn answered(
    session: &Session,
    reply: Reply,
    what: &str,
    failed: &'static str,
) -> laravel::Result<Value> {
    if reply.ok {
        return Ok(reply.data.unwrap_or_default());
    }
    tracing::warn!(session = %session.id, error = ?reply.error, code = ?reply.code, "the machine couldn't {what}");
    Err(problem(409, said(reply.code).unwrap_or(failed)))
}

/// What the person is told for each failure the machine names, so they can fix it.
fn said(code: Option<ReplyError>) -> Option<&'static str> {
    Some(match code? {
        ReplyError::NoRepo => "This AI Session has no repo on its machine.",
        ReplyError::NoBranchName => "Name a branch for these changes first.",
        ReplyError::BranchExists => "A branch with that name already exists. Pick another.",
        ReplyError::BadBranchName => "Git doesn't accept that branch name.",
        ReplyError::NoSuchBranch => "This AI Session has no such branch.",
        ReplyError::BaseBranch => {
            "That's the branch this AI Session started from, so it stays as it is."
        }
        ReplyError::BranchMoved => {
            "The agent switched to another branch. Check the session's branches and try again."
        }
        ReplyError::PatchMismatch => {
            "That change no longer matches the file, so it was left as it is. Check the changes again."
        }
        ReplyError::RepoRequired => "Pick which of the session's repos this is for.",
        ReplyError::NoSuchRepo => "This AI Session has no such repo.",
        ReplyError::Other => return None,
    })
}
