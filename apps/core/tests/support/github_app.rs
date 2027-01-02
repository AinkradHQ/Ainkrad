//! A faked GitHub, the App's test keys and the sessions the token tests start.

use std::os::unix::fs::PermissionsExt;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use ainkrad_protocol::link::{Down, GitHub};
use laravel::http::client;
use laravel::testing::prelude::*;
use laravel::time::Timestamp;
use serde_json::Value;

use super::sessions::{Socket, linked, next, paired, up};

pub const PERSON: &str = "gho_made_up_person_token_0123456789";
pub const FIRST: &str = "ghs_made_up_first_app_token_0123456789";
pub const SECOND: &str = "ghs_made_up_second_app_token_0123456789";
pub const KEY: &str = include_str!("github_app_test_key.pem");
pub const PKCS8: &str = include_str!("github_app_test_key_pkcs8.pem");
pub const PUBLIC: &str = include_str!("github_app_test_public.pem");

/// An app whose key is a file of `content` with `mode`.
pub fn app_with_key(content: &str, mode: u32) -> Application {
    static KEYS: AtomicUsize = AtomicUsize::new(0);
    let n = KEYS.fetch_add(1, Ordering::Relaxed);
    let name = format!("ainkrad-test-key-{}-{n}.pem", std::process::id());
    let path = std::env::temp_dir().join(name);
    std::fs::write(&path, content).unwrap();
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(mode)).unwrap();
    app::testing::configure()
        .with_env("GITHUB_APP_ID", "4242")
        .with_env("GITHUB_APP_PRIVATE_KEY_PATH", path.to_str().unwrap())
        .create()
}

pub fn with_app() -> Application {
    app_with_key(KEY, 0o600)
}

pub fn with_pkcs8_key() -> Application {
    app_with_key(PKCS8, 0o400)
}

pub fn with_crlf_key() -> Application {
    app_with_key(&KEY.replace('\n', "\r\n"), 0o600)
}

pub fn with_open_key() -> Application {
    app_with_key(KEY, 0o644)
}

pub fn with_broken_key() -> Application {
    app_with_key("not a key", 0o600)
}

/// A paired app and the person's GitHub connection; the app's token and a runner's.
pub async fn connected(app: &Application) -> (String, String) {
    let (token, device) = paired(app, app::models::Kind::App).await;
    let (runner_token, _) = paired(app, app::models::Kind::Runner).await;
    connect(PERSON, "example", &device).await;
    (token, runner_token)
}

/// A ready GitHub account of `value` that reaches `owner`'s repos.
pub async fn connect(value: &str, owner: &str, device: &str) {
    laravel::model::create!(app::models::Login {
        id: format!("lgn_{owner}"),
        agent: "github".to_owned(),
        label: owner.to_owned(),
        priority: 1,
        state: app::models::AccountState::Ready,
        limited_until: None,
        kind: "oauth".to_owned(),
        value: (app::models::Secret {
            agent: "github".to_owned(),
            env: [("GH_TOKEN".to_owned(), value.to_owned())].into(),
            files: Default::default(),
        }),
        version: 1,
        updated_by: device.to_owned(),
        meta: Some(json!({ "login": owner, "owners": [owner] })),
    })
    .await
    .unwrap();
}

/// [`connected`], with a machine linked.
pub async fn ready(app: &Application) -> (String, Socket) {
    let (token, runner_token) = connected(app).await;
    (token, linked(app, &runner_token).await)
}

/// GitHub saying the person can push to each of `repos`, and the App installed on the first
/// (installation 77), with `minted` as its answers to token requests.
pub fn github(repos: &[&str], minted: impl Into<client::FakeHandler>) -> client::HttpFake {
    let mut http = client::fake()
        .with(
            &format!("repos/{}/installation", repos[0]),
            json!({ "id": 77 }),
        )
        .with("app/installations/77/access_tokens", minted);
    for repo in repos {
        http = http.with(
            &format!("repos/{repo}"),
            json!({ "permissions": { "push": true } }),
        );
    }
    http
}

/// Starts a session on a new project of `repos` (`owner/name`); its id and what its start carries.
pub async fn start(
    app: &Application,
    token: &str,
    machine: &mut Socket,
    repos: &[&str],
) -> (String, Option<GitHub>) {
    let repos: Vec<Value> = (repos.iter())
        .map(|repo| {
            json!({ "url": format!("https://github.com/{repo}.git"), "name": repo.replace('/', "-"), "default_branch": "main" })
        })
        .collect();
    let project = app
        .post("/api/projects")
        .token(token)
        .json(json!({ "name": "demo", "repos": repos }))
        .await
        .json()["id"]
        .clone();
    let created = app
        .post("/api/sessions")
        .token(token)
        .json(json!({ "project_id": project, "agent": "codex", "prompt": "Ship it" }))
        .await;
    created.assert_created();
    let body = created.json();
    assert_secret_free(&body);
    let Down::SessionStart(start) = next(machine).await else {
        panic!("not a start")
    };
    (body["id"].as_str().unwrap().to_owned(), start.github)
}

/// What the API says the session reaches GitHub with.
pub async fn access(app: &Application, token: &str, id: &str) -> Option<String> {
    let shown = app
        .get(format!("/api/sessions/{id}"))
        .token(token)
        .await
        .json();
    assert_secret_free(&shown);
    shown["github_access"].as_str().map(str::to_owned)
}

/// Asks for `id`'s token again, as its machine does.
pub async fn ask(machine: &mut Socket, id: &str) {
    up(machine, json!({ "t": "session.github", "session_id": id })).await;
}

/// No frame reaches the machine for a while.
pub async fn assert_silent(machine: &mut Socket) {
    let answered = tokio::time::timeout(Duration::from_millis(500), next(machine)).await;
    assert!(answered.is_err(), "{answered:?}");
}

/// Neither the App's key nor any token is in `shown`.
pub fn assert_secret_free(shown: &Value) {
    let shown = shown.to_string();
    let key_line = KEY.lines().nth(1).unwrap();
    for secret in [PERSON, FIRST, SECOND, key_line] {
        assert!(!shown.contains(secret), "{shown}");
    }
}

/// What the event log says each session was given, oldest first; nothing secret in any event.
pub async fn given(app: &Application, token: &str) -> Vec<Value> {
    let events = app.get("/api/events").token(token).await.json();
    assert_secret_free(&events);
    (events.as_array().unwrap().iter())
        .filter(|e| e["kind"] == "github.session_token")
        .map(|e| e["data"].clone())
        .collect()
}

/// Why the person's token went, each time it did.
pub async fn reasons(app: &Application, token: &str) -> Vec<Value> {
    (given(app, token).await.into_iter())
        .filter(|data| data["kind"] == "person")
        .map(|data| data["reason"].clone())
        .collect()
}

/// A token as GitHub answers with it, ending `left` seconds from now.
pub fn made(token: &str, left: i64) -> client::FakeResponse {
    let ends = Timestamp::from_second(laravel::now().timestamp().as_second() + left).unwrap();
    client::response()
        .status(201)
        .json(json!({ "token": token, "expires_at": ends.to_string() }))
}

pub fn asked_for_tokens(http: &client::HttpFake) -> usize {
    (http.sent().into_iter())
        .filter(|request| request.url().ends_with("/access_tokens"))
        .count()
}
