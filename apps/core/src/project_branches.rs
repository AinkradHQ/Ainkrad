//! A project's branches on GitHub (M2 E3-5 P4): which ones its live sessions have, and deleting
//! stale ones (`DELETE /projects/{id}/repos/{repo}/branches`) — never one a live session has,
//! the repo's default branch or a protected one — and making one again at its last commit (Undo).

use std::collections::{BTreeMap, HashSet};

use ainkrad_protocol::api::{BranchRef, DeletedBranches};
use laravel::cache;
use laravel::http::client;

use crate::github::{self, API};
use crate::http::errors::problem;
use crate::models::{ProjectRepo, Session, State};
use crate::project_facts;

/// The project's sessions that may still use their branches: not ended, failed or deleted.
pub async fn live_sessions(project_id: &str) -> laravel::Result<Vec<Session>> {
    Session::query()
        .filter(
            Session::project_id.eq(project_id)
                & Session::state.is_not_in([State::Ended, State::Failed])
                & Session::deleted_at.is_null(),
        )
        .get()
        .await
}

/// Every branch `sessions` made or have checked out in the repo at `url`.
pub fn used_in(sessions: &[Session], url: &str) -> HashSet<String> {
    let mut used = HashSet::new();
    for session in sessions {
        let repos = &session.repos.0;
        // A branch from before sessions spanned repos names no repo: it is the only one's.
        let url_of = |name: Option<&String>| match name {
            Some(name) => repos.iter().find(|r| &r.name == name).map(|r| &r.url),
            None => repos.first().filter(|_| repos.len() == 1).map(|r| &r.url),
        };
        let made = session.branches.0.iter();
        used.extend(
            made.filter(|b| url_of(b.repo.as_ref()).is_some_and(|u| u == url))
                .map(|b| b.name.clone()),
        );
        for repo in repos.iter().filter(|r| r.url == url) {
            used.extend(session.current_in(Some(repo)).cloned());
        }
    }
    used
}

/// Deletes `names` from the repo on GitHub. Refuses them all (409, naming each) if any is one a
/// live session of the project has, the default branch or a protected one.
pub async fn delete(repo: &ProjectRepo, names: Vec<String>) -> laravel::Result<DeletedBranches> {
    let (owner, name) = github::github_repo(&repo.repo_url)
        .ok_or_else(|| problem(409, "Branches can be deleted on GitHub repos only."))?;
    if names.iter().any(|branch| !github::plain(branch, true)) {
        return Err(problem(
            422,
            "Git doesn't accept one of those branch names.",
        ));
    }
    let token = github::token()
        .await
        .ok_or_else(|| problem(409, "Log in to GitHub first."))?;
    let used = used_in(&live_sessions(&repo.project_id).await?, &repo.repo_url);
    let (default, protected) = kept(&owner, &name, &token).await?;
    let refused: Vec<String> = (names.iter())
        .filter_map(|branch| {
            let why = if used.contains(branch) {
                "an AI Session of this project uses it"
            } else if Some(branch) == default.as_ref()
                || Some(branch) == repo.default_branch.as_ref()
            {
                "it's the repo's default branch"
            } else if protected.contains(branch) {
                "it's protected"
            } else {
                return None;
            };
            Some(format!("{branch} ({why})"))
        })
        .collect();
    if !refused.is_empty() {
        return Err(problem(
            409,
            format!("Nothing was deleted. These stay: {}.", refused.join(", ")),
        ));
    }
    let mut deleted = Vec::new();
    let mut shas = BTreeMap::new();
    for branch in names {
        // Its last commit first, so Undo can make it again; a branch GitHub doesn't show has none.
        let sha = last_commit(&owner, &name, &branch, &token).await;
        let response = client::delete(format!(
            "{API}/repos/{owner}/{name}/git/refs/heads/{branch}"
        ))
        .token(&token)
        .accept_json()
        .await?;
        // 422: the branch is gone already, which is what was asked.
        if response.successful() || response.status() == 422 {
            if response.successful()
                && let Some(sha) = sha
            {
                shas.insert(branch.clone(), sha);
            }
            deleted.push(branch);
        } else {
            tracing::warn!(status = %response.status(), %branch, "GitHub didn't delete a branch");
        }
    }
    cache::forget(&project_facts::cache_key(&owner, &name)).await?;
    Ok(DeletedBranches { deleted, shas })
}

/// The commit `branch` points at, or `None` when GitHub doesn't say.
async fn last_commit(owner: &str, name: &str, branch: &str, token: &str) -> Option<String> {
    let response = client::get(format!("{API}/repos/{owner}/{name}/git/ref/heads/{branch}"))
        .token(token)
        .accept_json()
        .await
        .ok()?;
    if !response.successful() {
        return None;
    }
    let body = response.json::<serde_json::Value>().ok()?;
    body["object"]["sha"].as_str().map(str::to_owned)
}

/// Makes `branch.name` again in the repo, pointing at `branch.sha`: Undo of a delete.
pub async fn create(repo: &ProjectRepo, branch: BranchRef) -> laravel::Result<BranchRef> {
    let (owner, name) = github::github_repo(&repo.repo_url)
        .ok_or_else(|| problem(409, "Branches can be made on GitHub repos only."))?;
    if !github::plain(&branch.name, true) || !branch.sha.chars().all(|c| c.is_ascii_hexdigit()) {
        return Err(problem(
            422,
            "Git doesn't accept that branch name or commit.",
        ));
    }
    let token = github::token()
        .await
        .ok_or_else(|| problem(409, "Log in to GitHub first."))?;
    let response = client::post(format!("{API}/repos/{owner}/{name}/git/refs"))
        .token(&token)
        .accept_json()
        .json(
            serde_json::json!({ "ref": format!("refs/heads/{}", branch.name), "sha": branch.sha }),
        )
        .await?;
    match response.status().as_u16() {
        200..300 => {}
        422 => {
            return Err(problem(
                409,
                format!(
                    "{} is a branch already, or GitHub no longer has its commit.",
                    branch.name
                ),
            ));
        }
        404 => {
            return Err(problem(
                409,
                "GitHub has no such repo, or the login can't see it.",
            ));
        }
        status => {
            tracing::warn!(%status, "GitHub didn't make a branch");
            return Err(problem(502, "GitHub didn't answer. Try again."));
        }
    }
    cache::forget(&project_facts::cache_key(&owner, &name)).await?;
    Ok(branch)
}

/// The repo's default branch and its protected branches, from GitHub.
async fn kept(
    owner: &str,
    name: &str,
    token: &str,
) -> laravel::Result<(Option<String>, HashSet<String>)> {
    let repo = client::get(format!("{API}/repos/{owner}/{name}"))
        .token(token)
        .accept_json()
        .await?;
    let protected = client::get(format!("{API}/repos/{owner}/{name}/branches"))
        .query([("protected", "true"), ("per_page", "100")])
        .token(token)
        .accept_json()
        .await?;
    if repo.status() == 404 {
        return Err(problem(
            409,
            "GitHub has no such repo, or the login can't see it.",
        ));
    }
    if !repo.successful() || !protected.successful() {
        tracing::warn!(status = %repo.status(), "GitHub didn't say which branches to keep");
        return Err(problem(502, "GitHub didn't answer. Try again."));
    }
    let default = repo.json::<serde_json::Value>()?["default_branch"]
        .as_str()
        .map(str::to_owned);
    let protected: Vec<serde_json::Value> = protected.json()?;
    let protected = (protected.iter())
        .filter_map(|branch| branch["name"].as_str().map(str::to_owned))
        .collect();
    Ok((default, protected))
}
