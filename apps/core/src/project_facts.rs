//! A project's facts from GitHub (M2 E3-5 P4): per repo its languages, commits, last commit, open
//! pull requests and branches. Two GitHub calls per repo — one GraphQL query for everything it
//! can answer (REST has no branch dates), and REST's weekly commit counts — cached per repo for
//! [`FRESH`], so a page open costs nothing while the cache holds. A refusal or an outage becomes
//! the repo's `fetch_state`, never an error of the whole answer.

use ainkrad_protocol::api::{
    Checks, ChecksState, FetchState, Language, LastCommit, MergedPullRequest, OpenPullRequest,
    ProjectFacts, RepoBranch, RepoFacts,
};
use laravel::cache;
use laravel::http::client;
use laravel::prelude::*;
use laravel::time::Timestamp;
use serde::Deserialize;
use serde_json::json;

use crate::github::{self, API};
use crate::models::{Project, ProjectRepo};
use crate::project_branches;

mod ahead;

/// How long a repo's facts are reused.
const FRESH: i64 = 10;
/// The weeks of commit counts a card draws.
const WEEKS: usize = 12;

const NOT_GITHUB: &str = "Facts come from GitHub repos only.";
const NO_LOGIN: &str = "Log in to GitHub to see this repo's facts.";
const LOGIN_REFUSED: &str = "GitHub no longer accepts the login. Log in again.";
const NOT_FOUND: &str = "GitHub has no such repo, or the login can't see it.";
const RATE_LIMITED: &str = "GitHub asked Core to slow down. Try again in a few minutes.";
const GITHUB_DOWN: &str = "GitHub didn't answer. Try again later.";

/// Everything but the weekly counts, in one query. Branches come newest commit first, so the
/// first 100 hold any that are still in use.
const QUERY: &str = r#"query($owner: String!, $name: String!, $since: GitTimestamp!) {
  repository(owner: $owner, name: $name) {
    languages(first: 20, orderBy: {field: SIZE, direction: DESC}) { edges { size node { name } } }
    defaultBranchRef { name target { ... on Commit {
      latest: history(first: 1) { nodes { oid messageHeadline committedDate } }
      month: history(since: $since) { totalCount }
    } } }
    pullRequests(states: OPEN, first: 100, orderBy: {field: CREATED_AT, direction: DESC}) {
      nodes {
        number title url headRefName baseRefName isDraft isCrossRepository createdAt author { login }
        commits(last: 1) { nodes { commit { committedDate statusCheckRollup { state } } } }
      }
    }
    merged: pullRequests(states: MERGED, last: 30) { nodes { number url headRefName mergedAt } }
    refs(refPrefix: "refs/heads/", first: 100, orderBy: {field: TAG_COMMIT_DATE, direction: DESC}) {
      nodes { name target { ... on Commit { committedDate } } }
    }
  }
}"#;

/// `GET /projects/{id}/facts`: each repo's facts, from the cache unless it is older than
/// [`FRESH`] minutes or `refresh` asks (at most once a minute per repo). Which branches a live
/// session has is read fresh, never cached.
pub async fn facts(project: &Project, refresh: bool) -> laravel::Result<ProjectFacts> {
    let sessions = project_branches::live_sessions(&project.id).await?;
    let mut repos = Vec::with_capacity(project.repos.len());
    for repo in &project.repos {
        let mut facts = repo_facts(repo, refresh).await?;
        let used = project_branches::used_in(&sessions, &repo.repo_url);
        for branch in &mut facts.branches {
            branch.in_session = used.contains(&branch.name);
        }
        repos.push(facts);
    }
    Ok(ProjectFacts {
        repos,
        fetched_at: laravel::now().timestamp(),
    })
}

/// The cache key of a GitHub repo's facts: projects on the same repo share them.
pub fn cache_key(owner: &str, name: &str) -> String {
    format!(
        "project-facts:{}/{}",
        owner.to_lowercase(),
        name.to_lowercase()
    )
}

/// The open pull requests of the repo at `url`, with their checks; `None` when GitHub can't be
/// asked (not a GitHub repo, no login, an outage). Shares the facts' cache, so following a
/// session's pull request costs GitHub nothing more than the project page does.
pub async fn open_pulls(url: &str, refresh: bool) -> laravel::Result<Option<Vec<OpenPullRequest>>> {
    let facts = facts_at(url, "", refresh).await?;
    Ok((facts.fetch_state == FetchState::Ok).then_some(facts.open_pull_requests))
}

async fn repo_facts(repo: &ProjectRepo, refresh: bool) -> laravel::Result<RepoFacts> {
    facts_at(&repo.repo_url, &repo.name, refresh).await
}

/// The facts of the repo at `url`, named `label` in its project.
async fn facts_at(url: &str, label: &str, refresh: bool) -> laravel::Result<RepoFacts> {
    let Some((owner, name)) = github::github_repo(url) else {
        return Ok(cant_fetch(label, NOT_GITHUB));
    };
    let Some(token) = github::connections::token_for(Some(&owner)).await else {
        return Ok(cant_fetch(label, NO_LOGIN));
    };
    let key = cache_key(&owner, &name);
    let refetch = refresh && cache::add(&format!("{key}:refreshed"), true, 1.minute()).await?;
    // A value in an older shape reads as a miss.
    let cached = if refetch {
        None
    } else {
        cache::get::<RepoFacts>(&key).await.ok().flatten()
    };
    let mut facts = match cached {
        Some(facts) => facts,
        None => {
            let facts = fetch(&owner, &name, &token).await;
            // Only whole facts are kept: a pending count or a failure is asked again next time.
            if facts.fetch_state == FetchState::Ok && !facts.pending {
                cache::put(&key, &facts, FRESH.minutes()).await?;
            }
            facts
        }
    };
    facts.repo = label.to_owned();
    Ok(facts)
}

/// Asks GitHub; the repo's name is filled in by the caller.
async fn fetch(owner: &str, name: &str, token: &str) -> RepoFacts {
    let repository = match query(owner, name, token).await {
        Ok(repository) => repository,
        Err(reason) => return cant_fetch("", reason),
    };
    let (weekly_commits, pending) = weekly(owner, name, token).await;
    let total: u64 = repository.languages.edges.iter().map(|e| e.size).sum();
    let languages = (repository.languages.edges.into_iter())
        .filter(|_| total > 0)
        .map(|edge| Language {
            name: edge.node.name,
            share: edge.size as f64 / total as f64,
        })
        .collect();
    let default_branch = (repository.default_branch_ref.as_ref()).map(|r| r.name.clone());
    let history = repository.default_branch_ref.map(|r| r.target);
    let last_commit = (history.as_ref())
        .and_then(|h| h.latest.as_ref()?.nodes.first())
        .map(|commit| LastCommit {
            sha: commit.oid.clone(),
            message: commit.message_headline.clone(),
            at: commit.committed_date,
        });
    let commits_this_month = history.and_then(|h| h.month).map_or(0, |m| m.total_count);
    let open_pull_requests: Vec<OpenPullRequest> = (repository.pull_requests.nodes.into_iter())
        .map(|pr| OpenPullRequest {
            number: pr.number,
            title: pr.title,
            url: pr.url,
            branch: pr.head_ref_name,
            author: pr.author.map(|a| a.login),
            created_at: pr.created_at,
            draft: pr.is_draft,
            base: pr.base_ref_name,
            from_fork: pr.is_cross_repository,
            checks: pr.commits.nodes.into_iter().next().map(|last| Checks {
                state: match last
                    .commit
                    .status_check_rollup
                    .as_ref()
                    .map(|r| r.state.as_str())
                {
                    None => ChecksState::None,
                    Some("SUCCESS") => ChecksState::Passed,
                    Some("FAILURE" | "ERROR") => ChecksState::Failed,
                    // PENDING, EXPECTED, and any state GitHub adds later: not over yet.
                    Some(_) => ChecksState::Running,
                },
                since: last.commit.committed_date,
            }),
        })
        .collect();
    let mut merged_pull_requests: Vec<MergedPullRequest> = (repository.merged.nodes.into_iter())
        .map(|pr| MergedPullRequest {
            number: pr.number,
            url: pr.url,
            branch: pr.head_ref_name,
            merged_at: pr.merged_at,
        })
        .collect();
    merged_pull_requests.sort_by_key(|pr| std::cmp::Reverse(pr.merged_at));
    let mut branches: Vec<RepoBranch> = (repository.refs.nodes.into_iter())
        .map(|head| RepoBranch {
            name: head.name,
            last_commit_at: head.target.and_then(|t| t.committed_date),
            in_session: false,
            ahead: None,
        })
        .collect();
    // A branch nobody asked to merge: whether its commits are anywhere else is only known by asking.
    if let Some(base) = default_branch.filter(|base| !base.is_empty()) {
        let loose: Vec<&str> = (branches.iter().map(|b| b.name.as_str()))
            .filter(|b| *b != base)
            .filter(|b| !open_pull_requests.iter().any(|pr| pr.branch == *b))
            .filter(|b| !merged_pull_requests.iter().any(|pr| pr.branch == *b))
            .collect();
        let only = ahead::of(owner, name, token, &base, &loose).await;
        for branch in &mut branches {
            branch.ahead = only.get(&branch.name).copied();
        }
    }
    RepoFacts {
        repo: String::new(),
        fetch_state: FetchState::Ok,
        reason: None,
        languages,
        commits_this_month,
        weekly_commits,
        pending,
        last_commit,
        open_pull_requests,
        branches,
        merged_pull_requests,
    }
}

async fn query(owner: &str, name: &str, token: &str) -> Result<Repository, &'static str> {
    let since = laravel::now()
        .first_of_month()
        .and_then(|day| day.start_of_day())
        .map_err(|_| GITHUB_DOWN)?
        .timestamp();
    let body = json!({
        "query": QUERY,
        "variables": { "owner": owner, "name": name, "since": since.to_string() },
    });
    let response = client::post(format!("{API}/graphql"))
        .token(token)
        .accept_json()
        .json(body)
        .await
        .map_err(|_| GITHUB_DOWN)?;
    if !response.successful() {
        tracing::warn!(status = %response.status(), "GitHub didn't send a repo's facts");
        return Err(refused(response.status().as_u16()));
    }
    let answer: Answer = response.json().map_err(|error| {
        tracing::warn!(%error, "GitHub sent a repo's facts in a shape Core doesn't know");
        GITHUB_DOWN
    })?;
    match answer.data.and_then(|data| data.repository) {
        Some(repository) => Ok(repository),
        None if answer
            .errors
            .iter()
            .any(|e| e.kind.as_deref() == Some("NOT_FOUND")) =>
        {
            Err(NOT_FOUND)
        }
        None if answer
            .errors
            .iter()
            .any(|e| e.kind.as_deref() == Some("RATE_LIMITED")) =>
        {
            Err(RATE_LIMITED)
        }
        None => Err(GITHUB_DOWN),
    }
}

/// The last [`WEEKS`] weekly commit counts, oldest first, and whether GitHub is still counting
/// (its `202`). Counts that can't be read are left out rather than failing the facts.
async fn weekly(owner: &str, name: &str, token: &str) -> (Vec<u32>, bool) {
    let response = client::get(format!("{API}/repos/{owner}/{name}/stats/commit_activity"))
        .token(token)
        .accept_json()
        .await;
    let response = match response {
        Ok(response) if response.status() == 202 => return (Vec::new(), true),
        Ok(response) if response.successful() => response,
        _ => return (Vec::new(), false),
    };
    let weeks: Vec<Week> = response.json().unwrap_or_default();
    let start = weeks.len().saturating_sub(WEEKS);
    (
        weeks[start..].iter().map(|week| week.total).collect(),
        false,
    )
}

/// What a refusing HTTP status means for the person.
fn refused(status: u16) -> &'static str {
    match status {
        401 => LOGIN_REFUSED,
        403 | 429 => RATE_LIMITED,
        404 => NOT_FOUND,
        _ => GITHUB_DOWN,
    }
}

fn cant_fetch(repo: &str, reason: &'static str) -> RepoFacts {
    RepoFacts {
        repo: repo.to_owned(),
        fetch_state: FetchState::CantFetch,
        reason: Some(reason.to_owned()),
        languages: Vec::new(),
        commits_this_month: 0,
        weekly_commits: Vec::new(),
        pending: false,
        last_commit: None,
        open_pull_requests: Vec::new(),
        branches: Vec::new(),
        merged_pull_requests: Vec::new(),
    }
}

#[derive(Deserialize)]
struct Answer {
    data: Option<Data>,
    #[serde(default)]
    errors: Vec<GraphError>,
}

#[derive(Deserialize)]
struct GraphError {
    #[serde(rename = "type")]
    kind: Option<String>,
}

#[derive(Deserialize)]
struct Data {
    repository: Option<Repository>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Repository {
    languages: Edges,
    default_branch_ref: Option<Head<History>>,
    pull_requests: Nodes<Pull>,
    #[serde(default = "no_merges")]
    merged: Nodes<Merged>,
    refs: Nodes<Branch>,
}

fn no_merges() -> Nodes<Merged> {
    Nodes { nodes: Vec::new() }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Merged {
    number: u64,
    url: String,
    head_ref_name: String,
    merged_at: Timestamp,
}

#[derive(Deserialize)]
struct Edges {
    edges: Vec<LanguageEdge>,
}

#[derive(Deserialize)]
struct LanguageEdge {
    size: u64,
    node: Named,
}

#[derive(Deserialize)]
struct Named {
    name: String,
}

#[derive(Deserialize)]
struct Nodes<T> {
    nodes: Vec<T>,
}

#[derive(Deserialize)]
struct Head<T> {
    /// The branch's name; GitHub always sends it.
    #[serde(default)]
    name: String,
    target: T,
}

/// The default branch's commit; both fields are absent if it isn't one (a tag, say).
#[derive(Deserialize)]
struct History {
    latest: Option<Nodes<Commit>>,
    month: Option<Count>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Commit {
    oid: String,
    message_headline: String,
    committed_date: Timestamp,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Count {
    total_count: u32,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Pull {
    number: u64,
    title: String,
    url: String,
    head_ref_name: String,
    base_ref_name: String,
    is_draft: bool,
    is_cross_repository: bool,
    created_at: Timestamp,
    author: Option<Login>,
    commits: Nodes<PullCommit>,
}

#[derive(Deserialize)]
struct PullCommit {
    commit: Checked,
}

/// A pull request's last commit: when it was made and what its checks say, if any started.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Checked {
    committed_date: Timestamp,
    status_check_rollup: Option<Rollup>,
}

#[derive(Deserialize)]
struct Rollup {
    state: String,
}

#[derive(Deserialize)]
struct Login {
    login: String,
}

#[derive(Deserialize)]
struct Branch {
    name: String,
    target: Option<BranchTip>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct BranchTip {
    committed_date: Option<Timestamp>,
}

#[derive(Deserialize)]
struct Week {
    total: u32,
}
