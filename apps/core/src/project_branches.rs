//! A project's branches on GitHub (M2 E3-5 P4): which ones its live sessions have, and deleting
//! stale ones (`DELETE /projects/{id}/repos/{repo}/branches`) — never one a live session has,
//! the repo's default branch or a protected one — and making one again at its last commit (Undo).
//! Also the first commit of a repo nobody pushed to, which has no branch at all.

use std::collections::{BTreeMap, HashSet};

use ainkrad_protocol::api::{BranchRef, DeletedBranches};
use base64::Engine;
use laravel::cache;
use laravel::http::client;

use crate::github::{self, API};
use crate::http::errors::problem;
use crate::models::{Project, ProjectRepo, Session, State};
use crate::project_facts;

const NOT_FOUND: &str = "GitHub has no such repo, or the login can't see it.";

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

/// [`live_sessions`] of every project: a machine keeps one clone per repo address, whichever
/// project its sessions belong to.
pub async fn all_live_sessions() -> laravel::Result<Vec<Session>> {
    Session::query()
        .filter(
            Session::state.is_not_in([State::Ended, State::Failed]) & Session::deleted_at.is_null(),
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
    let token = github::require_token_for(Some(&owner)).await?;
    let used = used_in(&live_sessions(&repo.project_id).await?, &repo.repo_url);
    let (default, protected) = kept(&owner, &name, &token).await?;
    let project = Project::find(&repo.project_id).await?;
    let base = repo.starts_from(project.as_ref().and_then(|p| p.base_branch.as_deref()));
    let refused: Vec<String> = (names.iter())
        .filter_map(|branch| {
            let why = if used.contains(branch) {
                "an AI Session of this project uses it"
            } else if Some(branch) == default.as_ref()
                || Some(branch) == repo.default_branch.as_ref()
            {
                "it's the repo's default branch"
            } else if Some(branch.as_str()) == base {
                "it's the base branch in Project Settings"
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
        // 422 for a branch GitHub didn't show: gone already, which is what was asked. For one it
        // did show, GitHub refused (a protected branch past the first page, say).
        let gone = response.status() == 422 && sha.is_none();
        if response.successful() || gone {
            if let Some(sha) = sha {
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
    let token = github::require_token_for(Some(&owner)).await?;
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
        404 => return Err(problem(409, NOT_FOUND)),
        status => {
            tracing::warn!(%status, "GitHub didn't make a branch");
            return Err(problem(502, "GitHub didn't answer. Try again."));
        }
    }
    cache::forget(&project_facts::cache_key(&owner, &name)).await?;
    Ok(branch)
}

/// Makes the first commit of a repo nobody pushed to: a README that names it, on the repo's default
/// branch, which GitHub makes with it. An empty repo in a project stopped every all-repos session
/// and terminal, with no way out inside Ainkrad (2027-01-01 walk). A repo with a branch is refused.
pub async fn first_commit(repo: &ProjectRepo) -> laravel::Result<()> {
    let (owner, name) = github::github_repo(&repo.repo_url)
        .ok_or_else(|| problem(409, "A first commit can be made on GitHub repos only."))?;
    let token = github::require_token_for(Some(&owner)).await?;
    let has_commits = || problem(409, format!("{name} has commits already."));
    let branches = github::get_json(
        &token,
        format!("{API}/repos/{owner}/{name}/branches"),
        vec![("per_page", "1".to_owned())],
        || problem(409, NOT_FOUND),
    )
    .await?;
    if branches != serde_json::json!([]) {
        return Err(has_commits());
    }
    let content = base64::engine::general_purpose::STANDARD.encode(format!("# {name}\n"));
    let response = client::put(format!("{API}/repos/{owner}/{name}/contents/README.md"))
        .token(&token)
        .accept_json()
        .json(serde_json::json!({ "message": "Initial commit", "content": content }))
        .await?;
    match response.status().as_u16() {
        200..300 => {}
        // GitHub wants the file's id to replace it: someone pushed meanwhile.
        409 | 422 => return Err(has_commits()),
        404 => return Err(problem(409, NOT_FOUND)),
        status => {
            tracing::warn!(%status, "GitHub didn't make a first commit");
            return Err(problem(502, "GitHub didn't answer. Try again."));
        }
    }
    cache::forget(&project_facts::cache_key(&owner, &name)).await?;
    Ok(())
}

/// The repo's default branch and its protected branches (the first 100), from GitHub.
async fn kept(
    owner: &str,
    name: &str,
    token: &str,
) -> laravel::Result<(Option<String>, HashSet<String>)> {
    let missing = || problem(409, NOT_FOUND);
    let repo = github::get_json(
        token,
        format!("{API}/repos/{owner}/{name}"),
        Vec::new(),
        missing,
    )
    .await?;
    let protected = github::get_json(
        token,
        format!("{API}/repos/{owner}/{name}/branches"),
        vec![("protected", "true".into()), ("per_page", "100".into())],
        missing,
    )
    .await?;
    let default = repo["default_branch"].as_str().map(str::to_owned);
    let protected = (protected.as_array().into_iter().flatten())
        .filter_map(|branch| branch["name"].as_str().map(str::to_owned))
        .collect();
    Ok((default, protected))
}
