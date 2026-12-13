//! GitHub, logged in once on Core (E2-10). `POST /github/login` starts GitHub's device flow and a
//! background task polls it until the owner approves, denies or the code expires. The token is
//! the `github` row in `logins` (kind `oauth`, encrypted like agent logins), and each
//! `session.start` carries it so machines can clone and push.

use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use ainkrad_protocol::api::{GitHubBranch, GitHubBranches, GitHubCode, GitHubRepo, GitHubStatus};
use ainkrad_protocol::link::GitHub as StartGitHub;
use laravel::container::singleton;
use laravel::db;
use laravel::http::client;
use laravel::model::{create, update};
use serde::Deserialize;
use serde_json::json;

use crate::config::services::GitHub;
use crate::event_log;
use crate::http::errors::problem;
use crate::models::{Device, Login, Secret};

const NAME: &str = "github";
const SCOPES: &str = "repo read:org workflow";
pub(crate) const API: &str = "https://api.github.com";

/// Counts device flows started: a poll whose flow was replaced by a newer one stops quietly.
pub struct Flows(AtomicU64);

#[singleton]
async fn flows() -> laravel::Result<Flows> {
    Ok(Flows(AtomicU64::new(0)))
}

#[derive(Deserialize)]
struct DeviceCode {
    device_code: String,
    user_code: String,
    verification_uri: String,
    expires_in: u64,
    interval: u64,
}

#[derive(Deserialize)]
struct Poll {
    access_token: Option<String>,
    scope: Option<String>,
    error: Option<String>,
    interval: Option<u64>,
}

/// Asks GitHub for a device code and polls it in the background.
pub async fn start(by: &Device) -> laravel::Result<GitHubCode> {
    let client_id = laravel::config().section::<GitHub>().client_id.clone();
    let response = client::post("https://github.com/login/device/code")
        .accept_json()
        .form([("client_id", client_id.as_str()), ("scope", SCOPES)])
        .await?;
    let code: DeviceCode = response.json().map_err(|_| {
        tracing::warn!(status = %response.status(), "GitHub sent no device code");
        problem(
            502,
            "GitHub didn't give a login code. Is Device Flow enabled for the app?",
        )
    })?;
    let flow = laravel::resolve::<Flows>()
        .await?
        .0
        .fetch_add(1, Ordering::SeqCst)
        + 1;
    let shown = GitHubCode {
        user_code: code.user_code.clone(),
        verification_uri: code.verification_uri.clone(),
        expires_in: code.expires_in,
    };
    let device = by.id.clone();
    laravel::task::spawn(async move {
        if let Err(error) = poll(flow, client_id, code, device).await {
            tracing::warn!(%error, "GitHub login failed");
            let _ = event_log::append(
                "github.login_failed",
                NAME,
                json!({ "reason": "Core couldn't finish the GitHub login." }),
            )
            .await;
        }
    });
    Ok(shown)
}

async fn poll(
    flow: u64,
    client_id: String,
    code: DeviceCode,
    device: String,
) -> laravel::Result<()> {
    let flows = laravel::resolve::<Flows>().await?;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(code.expires_in);
    let mut interval = code.interval;
    loop {
        tokio::time::sleep(Duration::from_secs(interval)).await;
        if flows.0.load(Ordering::SeqCst) != flow {
            return Ok(());
        }
        if tokio::time::Instant::now() >= deadline {
            return failed("The code expired before it was approved. Start the login again.").await;
        }
        let answer: Poll = client::post("https://github.com/login/oauth/access_token")
            .accept_json()
            .form([
                ("client_id", client_id.as_str()),
                ("device_code", code.device_code.as_str()),
                ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
            ])
            .await?
            .json()?;
        match (answer.access_token, answer.error.as_deref()) {
            // Signed out or restarted while this request was out: drop the token.
            (Some(_), _) if flows.0.load(Ordering::SeqCst) != flow => return Ok(()),
            (Some(token), _) => return logged_in(token, answer.scope, device).await,
            (None, Some("authorization_pending")) => {}
            (None, Some("slow_down")) => interval = answer.interval.unwrap_or(interval + 5),
            (None, Some("expired_token")) => {
                return failed("The code expired before it was approved. Start the login again.")
                    .await;
            }
            (None, Some("access_denied")) => {
                return failed("The login was denied on GitHub.").await;
            }
            (None, error) => {
                tracing::warn!(?error, "GitHub refused the device flow");
                return failed("GitHub refused the login.").await;
            }
        }
    }
}

async fn failed(reason: &str) -> laravel::Result<()> {
    event_log::append("github.login_failed", NAME, json!({ "reason": reason })).await?;
    Ok(())
}

async fn logged_in(token: String, scope: Option<String>, device: String) -> laravel::Result<()> {
    let user: serde_json::Value = client::get(format!("{API}/user"))
        .token(&token)
        .accept_json()
        .ensure_successful()
        .await?
        .json()?;
    let login = user["login"].as_str().unwrap_or_default().to_owned();
    let scopes: Vec<String> = scope
        .unwrap_or_default()
        .split(',')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect();
    let secret = Secret {
        agent: NAME.to_owned(),
        env: [("GH_TOKEN".to_owned(), token)].into(),
        files: Default::default(),
    };
    let meta = json!({ "login": login, "scopes": scopes });
    db::transaction(async |_| {
        match Login::find(NAME).await.ok().flatten() {
            Some(mut row) => {
                let next = row.version + 1;
                update!(row {
                    kind: "oauth".to_owned(),
                    value: secret,
                    version: next,
                    updated_by: device.clone(),
                    meta: Some(meta.clone())
                })
                .await?;
            }
            None => {
                // A row that no longer decrypts can't load: clear it first.
                db::table("logins")
                    .filter(db::col("name").eq(NAME))
                    .delete()
                    .await?;
                create!(Login {
                    name: NAME.to_owned(),
                    kind: "oauth".to_owned(),
                    value: secret,
                    version: 1,
                    updated_by: device.clone(),
                    meta: Some(meta.clone()),
                })
                .await?;
            }
        }
        event_log::append("github.logged_in", NAME, json!({ "login": login })).await?;
        Ok(())
    })
    .await
}

/// `GET /github`.
pub async fn status() -> laravel::Result<GitHubStatus> {
    // A row that no longer decrypts counts as logged out.
    let Some(row) = Login::find(NAME).await.ok().flatten() else {
        return Ok(GitHubStatus {
            logged_in: false,
            login: None,
            scopes: Vec::new(),
        });
    };
    let meta = row.meta.unwrap_or_default();
    Ok(GitHubStatus {
        logged_in: true,
        login: meta["login"].as_str().map(str::to_owned),
        scopes: serde_json::from_value(meta["scopes"].clone()).unwrap_or_default(),
    })
}

/// `DELETE /github`: always succeeds, so a stale app can sign out twice. A login still waiting
/// for approval is dropped too, so it can't log Core back in afterwards.
pub async fn logout() -> laravel::Result<()> {
    laravel::resolve::<Flows>()
        .await?
        .0
        .fetch_add(1, Ordering::SeqCst);
    db::table("logins")
        .filter(db::col("name").eq(NAME))
        .delete()
        .await?;
    Ok(())
}

/// The token for a `session.start`, if Core holds one it can read.
pub async fn for_start() -> laravel::Result<Option<StartGitHub>> {
    Ok(token().await.map(|token| StartGitHub { token }))
}

/// The stored login's token, if Core holds one it can read.
pub(crate) async fn token() -> Option<String> {
    let row = Login::find(NAME).await.ok().flatten()?;
    (row.value.agent == NAME)
        .then(|| row.value.env.get("GH_TOKEN").cloned())
        .flatten()
}

/// The most repos a search looks through: GitHub pages `/user/repos` by 100.
const MOST_REPOS: usize = 1000;

/// `GET /github/repos?q=`: the repos the login reaches, most recently pushed first. With `q`, only
/// those whose `owner/name` holds it: GitHub's own search would also find strangers' public repos.
/// A token GitHub refuses is deleted, so sessions stop carrying it and the app asks to log in.
pub async fn repos(q: Option<&str>) -> laravel::Result<Vec<GitHubRepo>> {
    let token = token()
        .await
        .ok_or_else(|| problem(409, "Log in to GitHub first."))?;
    let Some(q) = q
        .map(str::trim)
        .filter(|q| !q.is_empty())
        .map(str::to_lowercase)
    else {
        return repo_page(&token, 1).await;
    };
    let mut found = Vec::new();
    for page in 1..=(MOST_REPOS / 100) {
        let repos = repo_page(&token, page).await?;
        let last = repos.len() < 100;
        found.extend(
            repos
                .into_iter()
                .filter(|r| r.full_name.to_lowercase().contains(&q)),
        );
        if last {
            break;
        }
    }
    Ok(found)
}

/// One page (100) of the repos the login reaches, most recently pushed first.
async fn repo_page(token: &str, page: usize) -> laravel::Result<Vec<GitHubRepo>> {
    let response = client::get(format!("{API}/user/repos"))
        .query([
            ("per_page", "100".to_owned()),
            ("sort", "pushed".to_owned()),
            ("page", page.to_string()),
        ])
        .token(token)
        .accept_json()
        .await?;
    if response.status() == 401 {
        return Err(refused().await?);
    }
    if !response.successful() {
        tracing::warn!(status = %response.status(), "GitHub didn't list repos");
        return Err(problem(502, "GitHub didn't answer. Try again."));
    }
    response.json::<Vec<GitHubRepo>>().map_err(|error| {
        tracing::warn!(%error, "GitHub listed repos in a shape Core doesn't know");
        problem(502, "GitHub's answer couldn't be read. Try again.")
    })
}

/// Drops a token GitHub refuses, so sessions stop carrying it and the app asks to log in again.
async fn refused() -> laravel::Result<laravel::Error> {
    logout().await?;
    event_log::append(
        "github.login_failed",
        NAME,
        json!({ "reason": "GitHub no longer accepts the login. Log in again." }),
    )
    .await?;
    Ok(problem(
        409,
        "GitHub no longer accepts the login. Log in again.",
    ))
}

/// The most branches `branches` lists: GitHub pages them by 100.
const MOST_BRANCHES: usize = 1000;

/// `GET /github/repos/{owner}/{repo}/branches`: the repo's default branch and its branches, the
/// default first, then by name, for the New Project branch picker.
pub async fn branches(owner: &str, repo: &str) -> laravel::Result<GitHubBranches> {
    let token = token()
        .await
        .ok_or_else(|| problem(409, "Log in to GitHub first."))?;
    let missing = || {
        problem(
            404,
            "Can't find that repo, or your GitHub account can't open it.",
        )
    };
    if !plain(owner, false) || !plain(repo, false) {
        return Err(missing());
    }
    let get = async |url: String, query: Vec<(&str, String)>| {
        let response = client::get(url)
            .query(query)
            .token(&token)
            .accept_json()
            .await?;
        match response.status().as_u16() {
            200..=299 => Ok(response.json::<serde_json::Value>()?),
            401 => Err(refused().await?),
            404 => Err(missing()),
            status => {
                tracing::warn!(status, "GitHub didn't list branches");
                Err(problem(502, "GitHub didn't answer. Try again."))
            }
        }
    };
    let about = get(format!("{API}/repos/{owner}/{repo}"), Vec::new()).await?;
    let default_branch = about["default_branch"]
        .as_str()
        .ok_or_else(|| problem(502, "GitHub didn't say the repo's default branch."))?
        .to_owned();
    let mut branches: Vec<GitHubBranch> = Vec::new();
    for page in 1..=MOST_BRANCHES / 100 {
        let body = get(
            format!("{API}/repos/{owner}/{repo}/branches"),
            vec![("per_page", "100".into()), ("page", page.to_string())],
        )
        .await?;
        let batch: Vec<GitHubBranch> = serde_json::from_value(body).map_err(|error| {
            tracing::warn!(%error, "GitHub listed branches in a shape Core doesn't know");
            problem(502, "GitHub's answer couldn't be read. Try again.")
        })?;
        let last = batch.len() < 100;
        branches.extend(batch);
        if last {
            break;
        }
    }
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

/// The branch a project on `url` should store (E2-11): GitHub's default branch when `given` is
/// `None`, or `given` once GitHub confirms the repo has it (422 when it doesn't). `None` means
/// "leave it as it is": not a `https://github.com/<owner>/<repo>` URL, no GitHub login, or
/// GitHub didn't answer. Sessions then use the repo's default branch, as before.
pub async fn branch_for(url: &str, given: Option<&str>) -> laravel::Result<Option<String>> {
    let Some((owner, repo)) = github_repo(url) else {
        return Ok(None);
    };
    let Some(token) = token().await else {
        return Ok(None);
    };
    let path = match given {
        // Branch names hold `/`; anything git wouldn't allow isn't checked, only stored.
        Some(branch) if !plain(branch, true) => return Ok(Some(branch.to_owned())),
        Some(branch) => format!("{API}/repos/{owner}/{repo}/branches/{branch}"),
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
        (Some(_), 404) if repo_visible(&owner, &repo, &token).await => Err(problem(
            422,
            "The repo has no branch with that name. Leave the branch empty to use its default.",
        )),
        (None, 200) => Ok(response.json::<serde_json::Value>()?["default_branch"]
            .as_str()
            .map(str::to_owned)),
        // Signed in, and GitHub says no such repo: a project on it would never fetch, branch or open a pull request.
        (None, 404) => Err(problem(
            422,
            format!("Can't find {owner}/{repo} on GitHub, or your GitHub account can't open it."),
        )),
        _ => Ok(None),
    }
}

/// Opens a pull request from `head` into `base` on the project's GitHub repo, or finds the one
/// already open for `head`. Returns its web address.
pub async fn open_pr(
    url: &str,
    head: &str,
    base: Option<&str>,
    title: &str,
    body: &str,
) -> laravel::Result<String> {
    let (owner, repo) = github_repo(url)
        .ok_or_else(|| problem(409, "Pull requests work for GitHub repos only."))?;
    let token = token()
        .await
        .ok_or_else(|| problem(409, "Log in to GitHub first."))?;
    let base = match base {
        Some(base) => base.to_owned(),
        None => branch_for(url, None)
            .await?
            .ok_or_else(|| problem(502, "GitHub didn't say the repo's default branch."))?,
    };
    let response = client::post(format!("{API}/repos/{owner}/{repo}/pulls"))
        .token(&token)
        .accept_json()
        .json(json!({ "title": title, "head": head, "base": base, "body": body }))
        .await?;
    // The project page's facts list open pull requests: drop the cached ones so it shows this one at once.
    let facts = crate::project_facts::cache_key(&owner, &repo);
    if response.successful() {
        laravel::cache::forget(&facts).await?;
        let pr: serde_json::Value = response.json()?;
        return pr["html_url"]
            .as_str()
            .map(str::to_owned)
            .ok_or_else(|| problem(502, "GitHub's answer couldn't be read."));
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
    let found: serde_json::Value = open.json().unwrap_or_default();
    if let Some(url) = found[0]["html_url"].as_str() {
        laravel::cache::forget(&facts).await?;
        return Ok(url.to_owned());
    }
    tracing::warn!(status = %response.status(), "GitHub didn't open a pull request");
    Err(problem(
        502,
        "GitHub didn't open the pull request. Try again.",
    ))
}

/// A 404 on a branch only means "no such branch" when the repo itself is visible.
async fn repo_visible(owner: &str, repo: &str, token: &str) -> bool {
    client::get(format!("{API}/repos/{owner}/{repo}"))
        .token(token)
        .accept_json()
        .await
        .is_ok_and(|response| response.successful())
}

/// `owner` and `repo` from `https://github.com/<owner>/<repo>[.git][/]`.
pub(crate) fn github_repo(url: &str) -> Option<(String, String)> {
    // A project accepts the HTTPS and both SSH spellings of a repo address, so each reaches GitHub.
    let rest = GITHUB_PREFIXES
        .iter()
        .find_map(|prefix| url.strip_prefix(prefix))?
        .trim_end_matches('/');
    let rest = rest.strip_suffix(".git").unwrap_or(rest);
    let (owner, repo) = rest.split_once('/')?;
    (plain(owner, false) && plain(repo, false)).then(|| (owner.to_owned(), repo.to_owned()))
}

/// How a github.com repo address can start: HTTPS, scp-style SSH and URL-style SSH.
const GITHUB_PREFIXES: [&str; 3] = [
    "https://github.com/",
    "git@github.com:",
    "ssh://git@github.com/",
];

/// Letters, digits, `.`, `_`, `-` (and `/` in branches), never `..`: safe inside a URL path.
pub(crate) fn plain(name: &str, slashes: bool) -> bool {
    !name.is_empty()
        && !name.contains("..")
        && name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "._-".contains(c) || (slashes && c == '/'))
}

#[cfg(test)]
mod tests {
    use super::github_repo;

    #[test]
    fn every_spelling_of_a_github_repo_names_the_same_repo() {
        let want = Some(("example".to_owned(), "demo".to_owned()));
        for url in [
            "https://github.com/example/demo",
            "https://github.com/example/demo.git",
            "git@github.com:example/demo.git",
            "ssh://git@github.com/example/demo",
        ] {
            assert_eq!(github_repo(url), want, "{url}");
        }
        assert_eq!(github_repo("https://gitlab.com/example/demo"), None);
        assert_eq!(github_repo("git@github.com:example/../demo"), None);
    }
}
