//! What Core asks of a session's machine and waits for: its files, diff, a rewind or revert, a
//! push and pull request, a branch name. Each is one request answered by one `reply`.

use std::time::Duration;

use ainkrad_protocol::api;
use ainkrad_protocol::link::{
    BranchesReply, Down, PUSH_WITHIN, PushReply, REPLY_WITHIN, ReplyError,
};
use laravel::db;
use laravel::validation::InvalidInput;
use serde_json::{Value, json};

use crate::event_log;
use crate::http::errors::problem;
use crate::hub::{Hub, NoReply, Reply};
use crate::models::{Session, SessionRepo};
use crate::project_timeline;
use crate::session_actions::check;
use crate::session_state::{Action, Snapshot};
use crate::session_updates;

/// Said when the agent is busy with the files, or hasn't started.
const BUSY: &str = "Stop it first: it's working on these files.";
/// Said before the session has a worktree.
const NOT_STARTED: &str = "The session hasn't started yet.";
/// Said when a session across repos is asked to change one without naming it.
const REPO_REQUIRED: &str = "Pick which of the session's repos this is for.";
const NO_SUCH_REPO: &str = "This AI Session has no such repo.";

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

/// Takes one hunk back in the session's worktree of `repo`, on its machine.
pub async fn revert(session: &Session, repo: Option<String>, patch: String) -> laravel::Result<()> {
    check(session, Action::Files, BUSY)?;
    let repo = to_machine(session, pick(session, repo.as_deref())?);
    let session_id = session.id.clone().into();
    let reply = request(session, REPLY_WITHIN, |req| Down::SessionRevert {
        req,
        session_id,
        patch,
        repo,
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

/// What the person chose for a pull request before it opens. What is left out, Core works out.
#[derive(Debug, Default)]
pub struct PrChoice {
    pub title: Option<String>,
    pub body: Option<String>,
    /// The branch it goes into.
    pub base: Option<String>,
    pub draft: bool,
    pub reviewers: Vec<String>,
}

/// Pushes one of the session's branches in `repo` (the one checked out when `branch` is `None`;
/// in a worktree with no branch yet, `branch` is made) and opens its pull request on that repo,
/// or finds the one already open. Left to Core, its title is the branch's last commit, so each
/// branch reads as its own change.
pub async fn open_pr(
    mut session: Session,
    repo: Option<String>,
    branch: Option<String>,
    choice: PrChoice,
) -> laravel::Result<Session> {
    check(&session, Action::Files, BUSY)?;
    let repo = pick(&session, repo.as_deref())?
        .cloned()
        .ok_or_else(|| problem(409, "This session has no repo to open a pull request on."))?;
    let session_id = session.id.clone().into();
    let message = session.title.clone();
    let on = to_machine(&session, Some(&repo));
    let owner = crate::github::github_repo(&repo.url).map(|(owner, _)| owner);
    let owners: Vec<String> = owner.into_iter().collect();
    let github = crate::github::for_push(&session, &owners).await?;
    let reply = request(&session, PUSH_WITHIN, |req| Down::SessionPush {
        req,
        session_id,
        branch,
        message,
        repo: on,
        github,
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
    let tag = Some(repo.name.clone());
    save_branches(&mut session, pushed.branches, (&tag, &pushed.branch), None).await?;
    let title = (choice.title.into_iter().chain([pushed.subject]))
        .find(|title| !title.trim().is_empty())
        .unwrap_or_else(|| session.title.clone());
    // The branch it grew from, as the machine found it: the agent may have cut its branch from
    // another than the session started on, and a pull request against that one would hold both.
    let grew_from = (session.branches.0.iter())
        .find(|b| b.repo == tag && b.name == pushed.branch)
        .and_then(|b| b.base.clone());
    let base = (choice.base.as_deref())
        .or(grew_from.as_deref())
        .or((repo.base != "HEAD").then_some(repo.base.as_str()));
    let siblings: Vec<String> = (session.branches.0.iter())
        .filter(|b| b.repo.is_some() && b.repo.as_deref() != Some(repo.name.as_str()))
        .filter_map(|b| b.pr_url.clone())
        .collect();
    let body = match choice.body.filter(|body| !body.trim().is_empty()) {
        Some(body) => body,
        None => pr_body(
            &session.prompt,
            &pushed.commits,
            &siblings,
            pushed.template.as_deref(),
        ),
    };
    // Resolved before GitHub is asked, so an opened pull request is never reported as an error.
    let hub = laravel::resolve::<Hub>().await?;
    let pr = crate::github::open_pr(
        &repo.url,
        &pushed.branch,
        base,
        (&title, &body),
        choice.draft,
        &choice.reviewers,
    )
    .await?;
    let known = (session.branches.0.iter()).any(|b| b.pr_url.as_ref() == Some(&pr));
    save_branches(&mut session, None, (&tag, &pushed.branch), Some(pr.clone())).await?;
    // For the project's timeline: a pull request found open again isn't news.
    if !known {
        // The machine pushed before GitHub was asked, so only Core has the link: the agent hears
        // it at its next turn (it looked for one with `gh` and found none, 2026-12-26).
        let text = format!(
            "the session's pull request for branch `{}` in `{}` is {pr}.",
            pushed.branch, repo.name
        );
        let frame = Down::SessionTell {
            session_id: session.id.clone().into(),
            text,
        };
        hub.send(&session.runner_id, frame).await;
        let number = pr.rsplit('/').next().and_then(|n| n.parse::<u64>().ok());
        let data = json!({ "repo": repo.name, "number": number, "url": pr });
        event_log::append(project_timeline::PR_OPENED, &session.id, data).await?;
    }
    Ok(session)
}

/// A pull request's description: what its commits say, the task it came from, the session's pull
/// requests in its other repos, then the repo's own template for the person to fill in. It was the
/// raw prompt alone, the same in every repo (2026-12-25 walk).
// ponytail: a pull request opened first doesn't link the ones opened after it; edit its body on
// GitHub if that matters.
fn pr_body(
    prompt: &str,
    commits: &[String],
    siblings: &[String],
    template: Option<&str>,
) -> String {
    let mut body = String::new();
    if !commits.is_empty() {
        body.push_str("## Summary\n\n");
        for subject in commits.iter().rev() {
            body.push_str(&format!("- {subject}\n"));
        }
        body.push('\n');
    }
    body.push_str(&format!(
        "## Task\n\n> {}\n",
        prompt.trim().replace('\n', "\n> ")
    ));
    if !siblings.is_empty() {
        body.push_str("\n## Related pull requests\n\n");
        for url in siblings {
            body.push_str(&format!("- {url}\n"));
        }
    }
    if let Some(template) = template.map(str::trim).filter(|t| !t.is_empty()) {
        body.push_str(&format!("\n---\n\n{template}\n"));
    }
    body
}

/// Renames the branch the session is on in `repo` (or makes one for changes made without),
/// before its pull request opens.
pub async fn name_branch(
    mut session: Session,
    repo: Option<String>,
    name: String,
) -> laravel::Result<Session> {
    check(&session, Action::Files, BUSY)?;
    let picked = pick(&session, repo.as_deref())?;
    if session.pull_request_open(picked) {
        return Err(problem(
            409,
            "Its pull request is open from this branch, so its name stays.",
        ));
    }
    let session_id = session.id.clone().into();
    // The machine refuses when another branch is checked out than the one renamed here.
    let from = session.current_in(picked).cloned();
    let repo = to_machine(&session, picked);
    let reply = request(&session, REPLY_WITHIN, |req| Down::SessionBranch {
        req,
        session_id,
        name,
        from,
        repo,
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
        snapshot.branches(
            branches.current,
            &branches.names,
            &branches.bases,
            &branches.repos,
        );
        session_updates::save(&mut fresh, snapshot).await?;
        session = fresh;
        Ok(())
    })
    .await?;
    Ok(session)
}

/// Applies a push to the session as stored now (rows may have changed it while the machine
/// worked): the branches the machine reported, if any, and `pushed` (its repo and name) with its
/// pull request.
async fn save_branches(
    session: &mut Session,
    reported: Option<BranchesReply>,
    (repo, pushed): (&Option<String>, &str),
    pr: Option<String>,
) -> laravel::Result<()> {
    db::transaction(async |_| {
        let mut fresh = session_updates::locked(&session.id).await?;
        let mut snapshot = Snapshot::of(&fresh);
        if let Some(BranchesReply {
            current,
            names,
            bases,
            repos,
        }) = &reported
        {
            snapshot.branches(current.clone(), names, bases, repos);
        }
        let found = (snapshot.branches.iter_mut()).find(|b| &b.repo == repo && b.name == pushed);
        match found {
            Some(entry) => entry.pr_url = pr.clone().or(entry.pr_url.take()),
            None => snapshot.branches.push(api::SessionBranch {
                repo: repo.clone(),
                name: pushed.to_owned(),
                pr_url: pr.clone(),
                base: None,
                checks: None,
            }),
        }
        session_updates::save(&mut fresh, snapshot).await?;
        *session = fresh;
        Ok(())
    })
    .await
}

/// The repo a request is for: `asked`, which must be one of the session's, else its only one.
/// Across repos one must be asked for. `None` for a session with no repo.
fn pick<'a>(session: &'a Session, asked: Option<&str>) -> laravel::Result<Option<&'a SessionRepo>> {
    let repos = &session.repos.0;
    match asked {
        Some(name) => match repos.iter().find(|repo| repo.name == name) {
            Some(repo) => Ok(Some(repo)),
            None => Err(invalid_repo(NO_SUCH_REPO)),
        },
        // Across repos, the one repo it made branches in, when there is just one (the app's menu
        // asks without a repo until a second repo has a branch).
        None if session.across_repos() => only_branched(repos, &session.branches.0)
            .map(Some)
            .ok_or_else(|| invalid_repo(REPO_REQUIRED)),
        None => Ok(repos.first()),
    }
}

/// The session's repo that all its branches are in, when they are all in one.
fn only_branched<'a>(
    repos: &'a [SessionRepo],
    branches: &[ainkrad_protocol::api::SessionBranch],
) -> Option<&'a SessionRepo> {
    let mut named = branches.iter().filter_map(|branch| branch.repo.as_deref());
    let first = named.next()?;
    if named.any(|other| other != first) {
        return None;
    }
    repos.iter().find(|repo| repo.name == first)
}

fn invalid_repo(message: &str) -> laravel::Error {
    let mut errors = InvalidInput::new();
    errors.add("repo", message);
    errors.into()
}

/// The repo as the machine names it: a single-repo session's one worktree has no name.
fn to_machine(session: &Session, repo: Option<&SessionRepo>) -> Option<String> {
    repo.filter(|_| session.across_repos())
        .map(|repo| repo.name.clone())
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
        ReplyError::RepoRequired => REPO_REQUIRED,
        ReplyError::NoSuchRepo => NO_SUCH_REPO,
        ReplyError::WorkflowRefused => {
            "GitHub refused this push because it changes a workflow file, which Ainkrad's one-hour \
             token may not do. Push that commit from your own computer."
        }
        ReplyError::Other => return None,
    })
}

#[cfg(test)]
mod pick_tests {
    use crate::models::SessionRepo;
    use ainkrad_protocol::api::SessionBranch;

    #[test]
    fn the_one_repo_with_branches_is_picked_and_two_still_ask() {
        let repo = |name: &str| SessionRepo {
            name: name.into(),
            url: String::new(),
            base: "main".into(),
            current: None,
            start: None,
        };
        let branch = |repo: &str| SessionBranch {
            repo: Some(repo.into()),
            name: "b".into(),
            pr_url: None,
            base: None,
            checks: None,
        };
        let repos = [repo("api"), repo("web")];
        let one = super::only_branched(&repos, &[branch("web"), branch("web")]);
        assert_eq!(one.map(|r| r.name.as_str()), Some("web"));
        assert!(super::only_branched(&repos, &[branch("api"), branch("web")]).is_none());
        assert!(super::only_branched(&repos, &[]).is_none());
    }
}

#[cfg(test)]
mod pr_body_tests {
    #[test]
    fn the_body_sums_up_commits_links_siblings_and_keeps_the_template() {
        let commits = ["feat: add shout".to_owned(), "test: cover shout".to_owned()];
        let siblings = ["https://github.com/o/web/pull/2".to_owned()];
        let body = super::pr_body(
            "Add shout\nwith tests",
            &commits,
            &siblings,
            Some("## Checklist\n- [ ] tests"),
        );
        assert!(
            body.starts_with("## Summary\n\n- test: cover shout\n- feat: add shout\n"),
            "{body}"
        );
        assert!(body.contains("> Add shout\n> with tests"));
        assert!(body.contains("## Related pull requests\n\n- https://github.com/o/web/pull/2"));
        assert!(body.ends_with("---\n\n## Checklist\n- [ ] tests\n"));
        assert!(!super::pr_body("Go", &[], &[], None).contains("Summary"));
    }
}
