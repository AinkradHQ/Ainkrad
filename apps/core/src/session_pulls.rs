//! A session's pull requests as GitHub has them. One the agent opened itself (`gh pr create`) is
//! found by its branch and tied to the session, with the branch it really goes into; and what
//! each one's checks say is kept on its branch, so the apps can say "checks failed" or "no checks
//! ran" wherever the session shows (2027-01-01 walk: neither was said anywhere).

use ainkrad_protocol::api::{OpenPullRequest, SessionBranch};
use laravel::db;
use laravel::prelude::*;

use crate::models::Session;
use crate::session_state::Snapshot;
use crate::{project_facts, session_updates};

/// A session quiet for longer than this is no longer followed.
const FOLLOWED_DAYS: i64 = 30;

/// Brings the session's branches up to date with its repos' open pull requests. `refresh` asks
/// GitHub again (at most once a minute per repo): after a turn, when the agent may just have
/// opened one.
pub async fn follow(session_id: &str, refresh: bool) -> laravel::Result<()> {
    let Some(session) = Session::find(session_id).await? else {
        return Ok(());
    };
    // No branch, no pull request: GitHub isn't asked for a session that only talked.
    if session.branches.0.is_empty() {
        return Ok(());
    }
    let mut open = Vec::new();
    for repo in &session.repos.0 {
        // A repo GitHub can't be asked about keeps what is known of it.
        if let Some(pulls) = project_facts::open_pulls(&repo.url, refresh).await? {
            open.push((repo.name.clone(), pulls));
        }
    }
    if open.is_empty() {
        return Ok(());
    }
    db::transaction(async |_| {
        let mut fresh = session_updates::locked(session_id).await?;
        let mut snapshot = Snapshot::of(&fresh);
        if apply(&mut snapshot.branches, &open) {
            session_updates::save(&mut fresh, snapshot).await?;
        }
        Ok(())
    })
    .await
}

/// Every session with a pull request that worked lately: its checks may have moved while nobody
/// looked. The facts' cache decides how often GitHub is really asked.
pub async fn tick() -> laravel::Result<()> {
    let since = laravel::now().timestamp() - (FOLLOWED_DAYS * 24).hours();
    let sessions = Session::query()
        .filter(
            Session::archived_at.is_null()
                & Session::deleted_at.is_null()
                & Session::updated_at.gt(since),
        )
        .get()
        .await?;
    for session in &sessions {
        if session.branches.0.iter().all(|b| b.pr_url.is_none()) {
            continue;
        }
        if let Err(error) = follow(&session.id, false).await {
            tracing::warn!(session = %session.id, %error, "couldn't read a session's pull requests");
        }
    }
    Ok(())
}

/// Ties each branch to its open pull request in `open` (each repo's, by the repo's name) and
/// takes that one's checks. True when something changed.
fn apply(branches: &mut [SessionBranch], open: &[(String, Vec<OpenPullRequest>)]) -> bool {
    let mut changed = false;
    for branch in branches {
        // A branch from before sessions spanned repos names no repo: it is the only one's.
        let pulls = match &branch.repo {
            Some(name) => open.iter().find(|(repo, _)| repo == name),
            None => open.first().filter(|_| open.len() == 1),
        };
        let Some((_, pulls)) = pulls else { continue };
        let tied = (pulls.iter()).find(|pull| branch.pr_url.as_ref() == Some(&pull.url));
        // The tied one merged or closed, the agent may have opened another from the same branch.
        // A fork's pull request may carry that name too: it is not this session's.
        let pull = tied
            .or_else(|| (pulls.iter()).find(|pull| pull.branch == branch.name && !pull.from_fork));
        let before = branch.clone();
        match pull {
            Some(pull) => {
                if branch.pr_url.as_ref() != Some(&pull.url) {
                    // The agent opened it: it goes where the agent sent it.
                    branch.pr_url = Some(pull.url.clone());
                    branch.base = Some(pull.base.clone());
                }
                branch.checks = pull.checks.clone();
            }
            // Merged, closed or never opened: nothing is checking it.
            None => branch.checks = None,
        }
        changed |= *branch != before;
    }
    changed
}

#[cfg(test)]
mod tests {
    use ainkrad_protocol::api::{Checks, ChecksState};

    use super::*;

    fn branch(name: &str, pr: Option<&str>) -> SessionBranch {
        SessionBranch {
            repo: Some("api".into()),
            name: name.into(),
            pr_url: pr.map(str::to_owned),
            base: Some("main".into()),
            checks: None,
        }
    }

    fn pull(number: u64, branch: &str, state: ChecksState) -> OpenPullRequest {
        let at = laravel::time::Timestamp::UNIX_EPOCH;
        OpenPullRequest {
            number,
            title: "Fix".into(),
            url: format!("https://github.com/o/api/pull/{number}"),
            branch: branch.into(),
            author: None,
            created_at: at,
            draft: false,
            base: "release/2".into(),
            from_fork: false,
            checks: Some(Checks { state, since: at }),
        }
    }

    #[test]
    fn a_pull_request_the_agent_opened_is_tied_by_its_branch_and_checks_follow() {
        let mut branches = [
            branch("fix/a", None),
            branch("fix/b", Some("https://github.com/o/api/pull/7")),
            branch("fix/c", None),
        ];
        let mut fork = pull(9, "fix/c", ChecksState::Passed);
        fork.from_fork = true;
        let open = [(
            "api".to_owned(),
            vec![
                pull(2, "fix/a", ChecksState::Running),
                pull(7, "fix/b", ChecksState::Failed),
                fork,
            ],
        )];
        assert!(apply(&mut branches, &open));
        // Found by its branch: its link, and the branch it really goes into.
        assert_eq!(
            branches[0].pr_url.as_deref(),
            Some("https://github.com/o/api/pull/2")
        );
        assert_eq!(branches[0].base.as_deref(), Some("release/2"));
        assert_eq!(
            branches[0].checks.as_ref().map(|c| c.state),
            Some(ChecksState::Running)
        );
        // One Ainkrad opened keeps its base and takes its checks.
        assert_eq!(branches[1].base.as_deref(), Some("main"));
        assert_eq!(
            branches[1].checks.as_ref().map(|c| c.state),
            Some(ChecksState::Failed)
        );
        // A fork's pull request on a branch of the same name is somebody else's.
        assert_eq!(branches[2].pr_url, None);
        // Nothing new: nothing to save.
        assert!(!apply(&mut branches, &open));
        // Closed, and another opened from the same branch: that one is tied.
        let next = [(
            "api".to_owned(),
            vec![pull(8, "fix/b", ChecksState::Passed)],
        )];
        assert!(apply(&mut branches, &next));
        assert_eq!(
            branches[1].pr_url.as_deref(),
            Some("https://github.com/o/api/pull/8")
        );
        assert_eq!(branches[1].base.as_deref(), Some("release/2"));
        // Merged or closed: its link stays, its checks go.
        assert!(apply(&mut branches, &[("api".to_owned(), Vec::new())]));
        assert!(branches[0].pr_url.is_some() && branches.iter().all(|b| b.checks.is_none()));
        // A repo GitHub couldn't be asked about changes nothing.
        assert!(!apply(&mut branches, &[("web".to_owned(), Vec::new())]));
    }
}
