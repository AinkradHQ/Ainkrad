//! What Core asks GitHub about repos with the stored login: the repos it reaches, a repo's
//! branches, checking a project's branch, and opening a pull request.

use ainkrad_protocol::api::{GitHubBranch, GitHubBranches, GitHubRepo};
use laravel::http::client;
use percent_encoding::{AsciiSet, NON_ALPHANUMERIC, utf8_percent_encode};
use serde_json::{Value, json};

use super::connections::{expire, token_for, tokens};
use super::{API, NAME, github_repo, plain};
use crate::http::errors::problem;
use crate::{branch_names, event_log};

/// The most repos a search looks through, and the most branches `branches` lists: GitHub pages
/// both by [`PER_PAGE`].
const MOST: usize = 1000;
const PER_PAGE: usize = 100;
const REFUSED: &str = "GitHub no longer accepts the login. Log in again.";
const NO_ANSWER: &str = "GitHub didn't answer. Try again.";
const UNREADABLE: &str = "GitHub's answer couldn't be read. Try again.";

/// The token of the connection that reaches `owner`'s repos, or 409 asking to log in.
pub(crate) async fn require_token_for(owner: Option<&str>) -> laravel::Result<String> {
    token_for(owner)
        .await
        .ok_or_else(|| problem(409, "Log in to GitHub first."))
}

/// GETs `url` from GitHub's API as JSON. A refused token is dropped (see [`refused`]), a 404
/// becomes `missing()`, and any other failure a 502.
pub(crate) async fn get_json(
    token: &str,
    url: String,
    query: Vec<(&'static str, String)>,
    missing: impl FnOnce() -> laravel::Error,
) -> laravel::Result<Value> {
    let response = client::get(url)
        .query(query)
        .token(token)
        .accept_json()
        .await?;
    match response.status().as_u16() {
        200..=299 => response.json::<Value>().map_err(|error| {
            tracing::warn!(%error, "GitHub answered in a shape Core doesn't know");
            problem(502, UNREADABLE)
        }),
        401 => Err(refused(token).await?),
        404 => Err(missing()),
        status => {
            tracing::warn!(status, "GitHub didn't answer a request");
            Err(problem(502, NO_ANSWER))
        }
    }
}

/// Marks the connection whose token GitHub refuses expired, so sessions stop carrying it and the
/// app asks to connect it again.
pub(super) async fn refused(token: &str) -> laravel::Result<laravel::Error> {
    let id = expire(token).await?;
    let data = json!({ "reason": REFUSED, "id": id });
    event_log::append("github.login_failed", NAME, data).await?;
    Ok(problem(409, REFUSED))
}

/// Every page of `url` (up to [`MOST`] items), read as `T`.
async fn all_pages<T: serde::de::DeserializeOwned>(
    token: &str,
    url: &str,
    query: &[(&'static str, &str)],
    missing: impl Fn() -> laravel::Error,
) -> laravel::Result<Vec<T>> {
    let mut all = Vec::new();
    for page in 1..=MOST / PER_PAGE {
        let batch = one_page(token, url, query, page, &missing).await?;
        let last = batch.len() < PER_PAGE;
        all.extend(batch);
        if last {
            break;
        }
    }
    Ok(all)
}

async fn one_page<T: serde::de::DeserializeOwned>(
    token: &str,
    url: &str,
    query: &[(&'static str, &str)],
    page: usize,
    missing: impl FnOnce() -> laravel::Error,
) -> laravel::Result<Vec<T>> {
    let mut query: Vec<_> = (query.iter())
        .map(|(key, value)| (*key, (*value).to_owned()))
        .collect();
    query.extend([
        ("per_page", PER_PAGE.to_string()),
        ("page", page.to_string()),
    ]);
    let body = get_json(token, url.to_owned(), query, missing).await?;
    serde_json::from_value(body).map_err(|error| {
        tracing::warn!(%error, "GitHub listed items in a shape Core doesn't know");
        problem(502, UNREADABLE)
    })
}

/// `GET /github/repos?q=`: the repos the login reaches, most recently pushed first. With `q`, only
/// those whose `owner/name` holds it: GitHub's own search would also find strangers' public repos.
pub async fn repos(q: Option<&str>) -> laravel::Result<Vec<GitHubRepo>> {
    let tokens = tokens().await;
    if tokens.is_empty() {
        return Err(problem(409, "Log in to GitHub first."));
    }
    let url = format!("{API}/user/repos");
    let sort = [("sort", "pushed")];
    let no_list = || problem(502, NO_ANSWER);
    let q = (q.map(str::trim))
        .filter(|q| !q.is_empty())
        .map(str::to_lowercase);
    // Every connection's, each repo once (the first connection's copy), most recently pushed first.
    let mut merged: Vec<GitHubRepo> = Vec::new();
    let mut refused = None;
    for token in &tokens {
        let found: laravel::Result<Vec<GitHubRepo>> = match &q {
            None => one_page(token, &url, &sort, 1, no_list).await,
            Some(q) => all_pages(token, &url, &sort, no_list).await.map(|all| {
                (all.into_iter())
                    .filter(|r: &GitHubRepo| r.full_name.to_lowercase().contains(q))
                    .collect()
            }),
        };
        let found = match found {
            Ok(found) => found,
            // A token GitHub refused is expired by now: the other connections still answer.
            Err(error) if !super::connections::tokens().await.contains(token) => {
                refused = Some(error);
                continue;
            }
            Err(error) => return Err(error),
        };
        for repo in found {
            if !(merged.iter()).any(|r| r.full_name.eq_ignore_ascii_case(&repo.full_name)) {
                merged.push(repo);
            }
        }
    }
    if let Some(error) = refused.filter(|_| merged.is_empty()) {
        return Err(error);
    }
    merged.sort_by(|a, b| b.pushed_at.cmp(&a.pushed_at));
    Ok(merged)
}

/// `GET /github/repos/{owner}/{repo}/branches`: the repo's default branch and its branches, the
/// default first, then by name, for the New Project branch picker.
pub async fn branches(owner: &str, repo: &str) -> laravel::Result<GitHubBranches> {
    let missing = || {
        problem(
            404,
            "Can't find that repo, or your GitHub account can't open it.",
        )
    };
    let token = require_token_for(Some(owner)).await?;
    if !plain(owner, false) || !plain(repo, false) {
        return Err(missing());
    }
    let about = get_json(
        &token,
        format!("{API}/repos/{owner}/{repo}"),
        Vec::new(),
        missing,
    )
    .await?;
    let default_branch = about["default_branch"]
        .as_str()
        .ok_or_else(|| problem(502, "GitHub didn't say the repo's default branch."))?
        .to_owned();
    let url = format!("{API}/repos/{owner}/{repo}/branches");
    let mut branches: Vec<GitHubBranch> = all_pages(&token, &url, &[], missing).await?;
    branches.sort_by(|a, b| {
        (a.name != default_branch)
            .cmp(&(b.name != default_branch))
            .then_with(|| a.name.cmp(&b.name))
    });
    Ok(GitHubBranches {
        default_branch,
        branches,
    })
}

/// What a branch name keeps as it is in a URL's path.
const IN_PATH: &AsciiSet = &NON_ALPHANUMERIC
    .remove(b'-')
    .remove(b'.')
    .remove(b'_')
    .remove(b'/');

/// The branch a project on `url` should store (E2-11): GitHub's default branch when `given` is
/// `None`, or `given` once GitHub confirms the repo has it (422 when it doesn't; a repo nobody
/// pushed to has no branch yet, and keeps its default branch's name). `None` means
/// "leave it as it is": not a `https://github.com/<owner>/<repo>` URL, no GitHub login, or
/// GitHub didn't answer. Sessions then use the repo's default branch, as before.
pub async fn branch_for(url: &str, given: Option<&str>) -> laravel::Result<Option<String>> {
    let Some((owner, repo)) = github_repo(url) else {
        return Ok(None);
    };
    let Some(token) = token_for(Some(&owner)).await else {
        return Ok(None);
    };
    let path = match given {
        Some(branch) => {
            // Encoded but for the `/` branch names hold, so `#` or `?` stays part of the name.
            let branch = utf8_percent_encode(branch, IN_PATH);
            format!("{API}/repos/{owner}/{repo}/branches/{branch}")
        }
        None => format!("{API}/repos/{owner}/{repo}"),
    };
    let response = match client::get(path).token(&token).accept_json().await {
        Ok(response) => response,
        Err(error) => {
            tracing::warn!(%error, "couldn't ask GitHub about a project's branch");
            return Ok(None);
        }
    };
    match (given, response.status().as_u16()) {
        (Some(branch), 200) => Ok(Some(branch.to_owned())),
        (Some(branch), 404) => {
            // Not visible to this account, or GitHub didn't answer: the branch stays as it is.
            let Some(about) = answer(&token, format!("{API}/repos/{owner}/{repo}")).await else {
                return Ok(None);
            };
            // A repo nobody pushed to has its default branch's name and no branch yet: keep the name.
            let branches = format!("{API}/repos/{owner}/{repo}/branches");
            if about["default_branch"] == branch {
                match answer(&token, branches).await {
                    Some(list) if list == json!([]) => return Ok(Some(branch.to_owned())),
                    Some(_) => {}
                    None => return Ok(None),
                }
            }
            Err(problem(
                422,
                format!(
                    "{owner}/{repo} has no branch `{branch}`. Give the repo a base branch it has \
                     (Project Settings)."
                ),
            ))
        }
        (None, 200) => {
            let about = response.json::<Value>()?;
            let found = about["default_branch"].as_str();
            // GitHub's word is no more trusted than a typed one: it reaches a session too.
            if let Some(name) = found.filter(|name| !branch_names::ok(name)) {
                return Err(problem(
                    422,
                    format!(
                        "{owner}/{repo}'s default branch `{name}` has characters Ainkrad doesn't \
                         take in a branch name. Rename it on GitHub, then try again."
                    ),
                ));
            }
            Ok(found.map(str::to_owned))
        }
        // Signed in, and GitHub says no such repo: a project on it would never fetch, branch or open a pull request.
        (None, 404) => Err(problem(
            422,
            format!("Can't find {owner}/{repo} on GitHub, or your GitHub account can't open it."),
        )),
        _ => Ok(None),
    }
}

/// Opens a pull request from `head` into `base` on the project's GitHub repo, or finds the one
/// already open. Returns its web address.
/// Opens a pull request from `head` (a draft when `draft`) and asks `reviewers` (logins, or
/// teams as `org/team`) to review it. A review request GitHub refuses is logged, never failed:
/// the pull request is open either way.
pub async fn open_pr(
    url: &str,
    head: &str,
    base: Option<&str>,
    (title, body): (&str, &str),
    draft: bool,
    reviewers: &[String],
) -> laravel::Result<String> {
    let (owner, repo) = github_repo(url)
        .ok_or_else(|| problem(409, "Pull requests work for GitHub repos only."))?;
    let token = require_token_for(Some(&owner)).await?;
    let base = match base {
        Some(base) => base.to_owned(),
        None => branch_for(url, None)
            .await?
            .ok_or_else(|| problem(502, "GitHub didn't say the repo's default branch."))?,
    };
    let response = client::post(format!("{API}/repos/{owner}/{repo}/pulls"))
        .token(&token)
        .accept_json()
        .json(json!({ "title": title, "head": head, "base": base, "body": body, "draft": draft }))
        .await?;
    if response.status() == 401 {
        return Err(refused(&token).await?);
    }
    // The project page's facts list open pull requests: drop the cached ones so it shows this one at once.
    let facts = crate::project_facts::cache_key(&owner, &repo);
    if response.successful() {
        laravel::cache::forget(&facts).await?;
        let pr: Value = response.json()?;
        let html_url = pr["html_url"]
            .as_str()
            .ok_or_else(|| problem(502, UNREADABLE))?;
        if let Some(number) = pr["number"].as_u64() {
            request_reviews(&token, (&owner, &repo), number, reviewers).await;
        }
        return Ok(html_url.to_owned());
    }
    // 422: most often, one is open already for this branch.
    let open = client::get(format!("{API}/repos/{owner}/{repo}/pulls"))
        .query([
            ("head", format!("{owner}:{head}")),
            ("state", "open".into()),
        ])
        .token(&token)
        .accept_json()
        .await?;
    let found: Value = open.json().unwrap_or_default();
    if let Some(url) = found[0]["html_url"].as_str() {
        laravel::cache::forget(&facts).await?;
        return Ok(url.to_owned());
    }
    tracing::warn!(status = %response.status(), "GitHub didn't open a pull request");
    let said: Value = response.json().unwrap_or_default();
    let nothing_new = (said["errors"][0]["message"].as_str())
        .is_some_and(|message| message.starts_with("No commits between"));
    if nothing_new {
        return Err(problem(
            409,
            format!("`{head}` has nothing new for `{base}`, so there is no pull request to open."),
        ));
    }
    Err(problem(
        502,
        "GitHub didn't open the pull request. Try again.",
    ))
}

/// Asks `reviewers` to review pull request `number`; logs, never fails.
async fn request_reviews(
    token: &str,
    (owner, repo): (&str, &str),
    number: u64,
    reviewers: &[String],
) {
    if reviewers.is_empty() {
        return;
    }
    // GitHub takes a team by its slug, in the repo owner's org.
    let (teams, people): (Vec<&String>, Vec<&String>) =
        reviewers.iter().partition(|name| name.contains('/'));
    let teams: Vec<&str> = (teams.iter())
        .filter_map(|team| team.split_once('/').map(|(_, slug)| slug))
        .collect();
    let asked = client::post(format!(
        "{API}/repos/{owner}/{repo}/pulls/{number}/requested_reviewers"
    ))
    .token(token)
    .accept_json()
    .json(json!({ "reviewers": people, "team_reviewers": teams }))
    .await;
    match asked {
        Ok(response) if response.successful() => {}
        Ok(response) => {
            tracing::warn!(status = %response.status(), %owner, %repo, number, "GitHub refused the review request")
        }
        Err(error) => tracing::warn!(%error, %owner, %repo, number, "couldn't ask for reviews"),
    }
}

/// GitHub's JSON answer to a GET of `url`: `None` when it refused, or didn't answer.
async fn answer(token: &str, url: String) -> Option<Value> {
    let response = client::get(url).token(token).accept_json().await.ok()?;
    response.successful().then(|| response.json().ok())?
}
