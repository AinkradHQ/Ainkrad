//! A project's branches on GitHub (M2 E3-5 P4): deleting stale ones and making one again,
//! against faked GitHub with a made-up token.
#![allow(clippy::unwrap_used)]

use ainkrad_protocol::api::SessionBranch;
use ainkrad_protocol::ids::SessionId;
use app::models::{Login, Secret, Session, SessionRepo, State};
use laravel::db::Json;
use laravel::http::client::{self, Request};
use laravel::model::create;
use laravel::testing::prelude::*;

const TOKEN: &str = "gho_made_up_token_for_tests";
const API: &str = "https://github.com/example/lanterna-api.git";
const DOCS: &str = "https://gitlab.com/example/lanterna-docs.git";

/// A paired app's token and device id.
async fn owner(app: &Application) -> (String, String) {
    let code = app::pairing::issue_code(app::models::Kind::App, None)
        .await
        .unwrap()
        .0;
    let json = app
        .post("/api/pair/claim")
        .json(json!({ "code": code, "name": "Mac", "kind": "app", "platform": "macos-arm64" }))
        .await
        .json();
    (
        json["token"].as_str().unwrap().to_owned(),
        json["device"]["id"].as_str().unwrap().to_owned(),
    )
}

/// Core holds a GitHub login, as the device flow would leave it.
async fn log_in_to_github(device: &str) {
    create!(Login {
        id: "lgn_github".to_owned(),
        agent: "github".to_owned(),
        label: "octo-tester".to_owned(),
        priority: 1,
        state: app::models::AccountState::Ready,
        limited_until: None,
        kind: "oauth".to_owned(),
        value: (Secret {
            agent: "github".to_owned(),
            env: [("GH_TOKEN".to_owned(), TOKEN.to_owned())].into(),
            files: Default::default(),
        }),
        version: 1,
        updated_by: device.to_owned(),
        meta: Some(json!({ "login": "octo-tester" })),
    })
    .await
    .unwrap();
}

/// A project on lanterna-api (`api`) and a GitLab repo (`docs`); its id and the api repo's.
async fn project(app: &Application, token: &str) -> (String, String) {
    let repos = json!([{ "url": API, "name": "api", "default_branch": "main" }, { "url": DOCS, "name": "docs" }]);
    let json = app
        .post("/api/projects")
        .token(token)
        .json(json!({ "name": "lanterna", "repos": repos }))
        .await
        .json();
    (
        json["id"].as_str().unwrap().to_owned(),
        json["repos"][0]["id"].as_str().unwrap().to_owned(),
    )
}

/// A session of the project in `state` that made `branch` in api.
async fn session(project_id: &str, state: State, branch: &str) {
    create!(Session {
        id: String::from(SessionId::generate()),
        project_id: project_id.to_owned(),
        runner_id: "dev_box".to_owned(),
        agent: "claude".to_owned(),
        title: "Fix the login".to_owned(),
        state,
        mode: None,
        model: None,
        branch: None,
        branches: Json(vec![SessionBranch {
            repo: Some("api".into()),
            name: branch.into(),
            pr_url: None,
            base: None,
            checks: None,
        }]),
        base: "main".to_owned(),
        repos: Json(vec![SessionRepo {
            name: "api".into(),
            url: API.into(),
            base: "main".into(),
            current: None,
            start: None,
        }]),
        focus: None,
        allow: Json(vec![]),
        branch_prefix: None,
        login_id: None,
        login_pinned: false,
        model_pinned: false,
        prompt: "Fix the login".to_owned(),
    })
    .await
    .unwrap();
}

#[laravel::test]
async fn stale_branches_are_deleted_but_used_default_and_protected_ones_stay(app: Application) {
    let (token, device) = owner(&app).await;
    let (id, repo) = project(&app, &token).await;
    session(&id, State::Working, "feat/live").await;
    session(&id, State::Ended, "feat/old").await;
    let http = client::fake()
        .with(
            "lanterna-api/git/ref/heads/feat/old",
            json!({ "ref": "refs/heads/feat/old", "object": { "sha": "4f2a9c1e", "type": "commit" } }),
        )
        .with("lanterna-api/git/ref/heads/*", 404)
        .with("lanterna-api/git/refs/heads/gone", 422)
        .with(
            "lanterna-api/git/refs/heads/*",
            client::response().status(204),
        )
        .with("lanterna-api/branches*", json!([{ "name": "release" }]))
        .with(
            "api.github.com/repos/example/lanterna-api",
            json!({ "default_branch": "trunk" }),
        )
        .prevent_stray_requests();
    let delete = async |names: serde_json::Value| {
        app.delete(format!("/api/projects/{id}/repos/{repo}/branches"))
            .token(&token)
            .json(json!({ "names": names }))
            .await
    };

    delete(json!(["feat/old"]))
        .await
        .assert_status(409)
        .assert_see("Log in to GitHub first.");
    log_in_to_github(&device).await;
    delete(json!([])).await.assert_status(422);
    delete(json!(["a..b"])).await.assert_status(422);
    delete(json!(["feat/live", "trunk", "main", "release", "feat/old"]))
        .await
        .assert_status(409)
        .assert_json(json!({ "error": { "code": "conflict", "message": "Nothing was deleted. These stay: feat/live (an AI Session of this project uses it), trunk (it's the repo's default branch), main (it's the repo's default branch), release (it's protected)." } }));
    http.assert_not_sent(|r: &Request| r.method() == "DELETE");

    delete(json!(["feat/old", "gone"]))
        .await
        .assert_ok()
        .assert_json(
            json!({ "deleted": ["feat/old", "gone"], "shas": { "feat/old": "4f2a9c1e" } }),
        );
    http.assert_sent(|r: &Request| {
        r.method() == "DELETE"
            && r.url()
                == "https://api.github.com/repos/example/lanterna-api/git/refs/heads/feat/old"
    });

    // Branches of a repo outside GitHub can't be deleted from here.
    let docs = app
        .get(format!("/api/projects/{id}"))
        .token(&token)
        .await
        .json()["repos"][1]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    app.delete(format!("/api/projects/{id}/repos/{docs}/branches"))
        .token(&token)
        .json(json!({ "names": ["x"] }))
        .await
        .assert_status(409);
}

#[laravel::test]
async fn a_deleted_branch_is_made_again_at_its_last_commit(app: Application) {
    let (token, device) = owner(&app).await;
    let (id, repo) = project(&app, &token).await;
    let http = client::fake()
        .with("lanterna-api/git/refs", |r: &Request| {
            if r.data()["ref"] == "refs/heads/taken" {
                422
            } else {
                201
            }
        })
        .prevent_stray_requests();
    let make = async |name: &str, sha: &str| {
        app.post(format!("/api/projects/{id}/repos/{repo}/branches"))
            .token(&token)
            .json(json!({ "name": name, "sha": sha }))
            .await
    };

    make("feat/old", "4f2a9c1e")
        .await
        .assert_status(409)
        .assert_see("Log in to GitHub first.");
    log_in_to_github(&device).await;
    make("a..b", "4f2a9c1e").await.assert_status(422);
    make("feat/old", "not-a-sha").await.assert_status(422);
    make("taken", "4f2a9c1e")
        .await
        .assert_status(409)
        .assert_see("taken is a branch already");

    make("feat/old", "4f2a9c1e")
        .await
        .assert_status(201)
        .assert_json(json!({ "name": "feat/old", "sha": "4f2a9c1e" }));
    http.assert_sent(|r: &Request| {
        r.method() == "POST"
            && r.url() == "https://api.github.com/repos/example/lanterna-api/git/refs"
            && r.data()["ref"] == "refs/heads/feat/old"
            && r.data()["sha"] == "4f2a9c1e"
    });
}

#[laravel::test]
async fn an_empty_repo_gets_its_first_commit_and_one_with_commits_is_refused(app: Application) {
    let (token, device) = owner(&app).await;
    let (id, repo) = project(&app, &token).await;
    let pushed = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
    let has = std::sync::Arc::clone(&pushed);
    let http = client::fake()
        .with("lanterna-api/branches*", move |_: &Request| {
            if has.load(std::sync::atomic::Ordering::SeqCst) {
                json!([{ "name": "main" }])
            } else {
                json!([])
            }
        })
        .with("lanterna-api/contents/README.md", 201)
        .prevent_stray_requests();
    let first = async || {
        app.post(format!("/api/projects/{id}/repos/{repo}/first-commit"))
            .token(&token)
            .await
    };

    first()
        .await
        .assert_status(409)
        .assert_see("Log in to GitHub first.");
    log_in_to_github(&device).await;
    first().await.assert_status(204);
    http.assert_sent(|r: &Request| {
        r.method() == "PUT"
            && r.url() == "https://api.github.com/repos/example/lanterna-api/contents/README.md"
            && r.data()["message"] == "Initial commit"
            // "# lanterna-api\n"
            && r.data()["content"] == "IyBsYW50ZXJuYS1hcGkK"
    });

    // With a branch there, nothing is written.
    pushed.store(true, std::sync::atomic::Ordering::SeqCst);
    first()
        .await
        .assert_status(409)
        .assert_see("lanterna-api has commits already.");
    http.assert_sent_count(3);
}

#[laravel::test]
async fn a_branch_github_refuses_to_delete_isnt_reported_deleted(app: Application) {
    let (token, device) = owner(&app).await;
    let (id, repo) = project(&app, &token).await;
    log_in_to_github(&device).await;
    let _http = client::fake()
        .with(
            "lanterna-api/git/ref/heads/*",
            json!({ "object": { "sha": "4f2a9c1e" } }),
        )
        .with("lanterna-api/git/refs/heads/*", 422)
        .with("lanterna-api/branches*", json!([]))
        .with(
            "api.github.com/repos/example/lanterna-api",
            json!({ "default_branch": "main" }),
        )
        .prevent_stray_requests();

    app.delete(format!("/api/projects/{id}/repos/{repo}/branches"))
        .token(&token)
        .json(json!({ "names": ["release/late"] }))
        .await
        .assert_ok()
        .assert_json(json!({ "deleted": [] }));
}

#[laravel::test]
async fn a_refused_login_expires_when_branches_are_deleted(app: Application) {
    let (token, device) = owner(&app).await;
    let (id, repo) = project(&app, &token).await;
    log_in_to_github(&device).await;
    let _http = client::fake()
        .with("api.github.com/*", 401)
        .prevent_stray_requests();

    app.delete(format!("/api/projects/{id}/repos/{repo}/branches"))
        .token(&token)
        .json(json!({ "names": ["feat/old"] }))
        .await
        .assert_status(409)
        .assert_see("GitHub no longer accepts the login. Log in again.");
    let connections = app.get("/api/github").token(&token).await.json();
    assert_eq!(connections[0]["state"], "expired");
    assert!(
        app::github::for_start(Some("example"))
            .await
            .unwrap()
            .is_none()
    );
}
