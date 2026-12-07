//! GitHub, logged in once on Core (E2-10). `POST /github/login` starts GitHub's device flow and a
//! background task polls it until the owner approves, denies or the code expires. The token is
//! the `github` row in `logins` (kind `oauth`, encrypted like agent logins), and each
//! `session.start` carries it so machines can clone and push.

use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use ainkrad_protocol::api::{GitHubCode, GitHubRepo, GitHubStatus};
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
const API: &str = "https://api.github.com";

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

async fn token() -> Option<String> {
    let row = Login::find(NAME).await.ok().flatten()?;
    (row.value.agent == NAME)
        .then(|| row.value.env.get("GH_TOKEN").cloned())
        .flatten()
}

/// `GET /github/repos?q=`: the repos the login reaches, most recently pushed first, or a search.
/// A token GitHub refuses is deleted, so sessions stop carrying it and the app asks to log in.
pub async fn repos(q: Option<&str>) -> laravel::Result<Vec<GitHubRepo>> {
    let token = token()
        .await
        .ok_or_else(|| problem(409, "Log in to GitHub first."))?;
    let request = match q.map(str::trim).filter(|q| !q.is_empty()) {
        Some(q) => {
            client::get(format!("{API}/search/repositories")).query([("q", q), ("per_page", "100")])
        }
        None => client::get(format!("{API}/user/repos"))
            .query([("per_page", "100"), ("sort", "pushed")]),
    };
    let response = request.token(&token).accept_json().await?;
    if response.status() == 401 {
        logout().await?;
        event_log::append(
            "github.login_failed",
            NAME,
            json!({ "reason": "GitHub no longer accepts the login. Log in again." }),
        )
        .await?;
        return Err(problem(
            409,
            "GitHub no longer accepts the login. Log in again.",
        ));
    }
    if !response.successful() {
        tracing::warn!(status = %response.status(), "GitHub didn't list repos");
        return Err(problem(502, "GitHub didn't answer. Try again."));
    }
    let body: serde_json::Value = response.json()?;
    let items = if q.is_some_and(|q| !q.trim().is_empty()) {
        body["items"].clone()
    } else {
        body
    };
    serde_json::from_value::<Vec<GitHubRepo>>(items).map_err(|error| {
        tracing::warn!(%error, "GitHub listed repos in a shape Core doesn't know");
        problem(502, "GitHub's answer couldn't be read. Try again.")
    })
}
