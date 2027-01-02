//! GitHub on Core (E2-10, M2 E3-7 C7). `POST /github/login` starts GitHub's device flow and a
//! background task polls it until the owner approves, denies or the code expires. Each approved
//! account becomes a connection (see [`connections`]); each `session.start` carries the token of
//! the one that reaches its repo, so machines can clone and push.

use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use ainkrad_protocol::api::{GitHubCode, GitHubConnection};
use laravel::container::singleton;
use laravel::http::client;
use serde::Deserialize;
use serde_json::json;

use crate::config::services::GitHub;
use crate::event_log;
use crate::http::errors::problem;
use crate::models::Device;

mod app_token;
pub mod connections;
mod pulls;
mod repos;
pub use app_token::{check_key, for_push, for_session_start, refresh};
pub use connections::for_start;
pub use pulls::{edit_pr, read_pr};
pub use repos::{branch_for, branches, open_pr, repos};
pub(crate) use repos::{get_json, require_token_for};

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

/// Stops the device login in progress: its poll ends at its next turn and stores nothing.
pub async fn cancel() -> laravel::Result<()> {
    laravel::resolve::<Flows>()
        .await?
        .0
        .fetch_add(1, Ordering::SeqCst);
    Ok(())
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
    connections::save(token, scope_list(scope.as_deref()), device)
        .await?
        .ok_or_else(|| problem(502, "GitHub refused the token it just gave."))?;
    Ok(())
}

/// A personal access token, pasted instead of the device login: its account, connected.
pub async fn connect_token(token: String, by: &Device) -> laravel::Result<GitHubConnection> {
    let token = token.trim().to_owned();
    if token.is_empty() || token.contains(char::is_whitespace) {
        return Err(problem(422, "Paste the whole token: one word, no spaces."));
    }
    connections::save(token, Vec::new(), by.id.clone())
        .await?
        .ok_or_else(|| {
            problem(
                422,
                "GitHub didn't accept this token. Check it hasn't expired.",
            )
        })
}

/// GitHub's scope list (`repo, read:org`), as words.
pub(crate) fn scope_list(scope: Option<&str>) -> Vec<String> {
    scope
        .unwrap_or_default()
        .split(',')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect()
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
