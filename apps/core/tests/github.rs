//! GitHub, logged in once on Core (E2-10), against faked GitHub responses.
#![allow(clippy::unwrap_used)]

use std::time::Duration;

use laravel::http::client;
use laravel::testing::prelude::*;

const TOKEN: &str = "gho_a_very_secret_github_token_0123";

async fn owner(app: &Application) -> String {
    let code = app::pairing::issue_code(app::models::Kind::App, None)
        .await
        .unwrap()
        .0;
    let json = app
        .post("/api/pair/claim")
        .json(json!({ "code": code, "name": "Mac", "kind": "app", "platform": "macos-arm64" }))
        .await
        .json();
    json["token"].as_str().unwrap().to_owned()
}

fn device_code() -> serde_json::Value {
    json!({ "device_code": "dc-1", "user_code": "ABCD-1234", "verification_uri": "https://github.com/login/device", "expires_in": 900, "interval": 0 })
}

/// Waits for the background poll to log an event of `kind`.
async fn event(app: &Application, token: &str, kind: &str) -> serde_json::Value {
    for _ in 0..100 {
        let events = app.get("/api/events").token(token).await.json();
        let found = events["events"]
            .as_array()
            .or(events.as_array())
            .and_then(|all| all.iter().find(|e| e["kind"] == kind).cloned());
        if let Some(found) = found {
            return found;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("no {kind} event");
}

#[laravel::test]
async fn logging_in_stores_the_token_for_sessions_and_lists_repos(app: Application) {
    let token = owner(&app).await;
    let http = client::fake()
        .with("github.com/login/device/code", device_code())
        .with(
            "github.com/login/oauth/access_token",
            client::sequence()
                .push(json!({ "error": "authorization_pending" }))
                .push(json!({ "access_token": TOKEN, "scope": "repo,read:org,workflow", "token_type": "bearer" })),
        )
        .with(
            "api.github.com/user/repos*",
            client::sequence()
                .push(json!([{ "full_name": "example/demo", "clone_url": "https://github.com/example/demo.git", "default_branch": "main", "private": true, "id": 1, "language": "Swift", "pushed_at": "2026-12-12T09:30:00Z" }]))
                .push(json!([
                    { "full_name": "example/demo", "clone_url": "https://github.com/example/demo.git", "default_branch": "main", "private": true },
                    { "full_name": "example/Other", "clone_url": "https://github.com/example/other.git", "default_branch": "dev", "private": false }
                ]))
                .push(client::response().status(401)),
        )
        .with("api.github.com/user", json!({ "login": "octo-tester" }))
        .prevent_stray_requests();

    app.get("/api/github/repos")
        .token(&token)
        .await
        .assert_status(409);
    app.post("/api/github/login")
        .token(&token)
        .await
        .assert_ok()
        .assert_json(json!({ "user_code": "ABCD-1234", "verification_uri": "https://github.com/login/device", "expires_in": 900 }));
    let logged_in = event(&app, &token, "github.logged_in").await;
    assert_eq!(logged_in["data"]["login"], "octo-tester");
    http.assert_sent(|r| {
        r.url().contains("device/code") && r.data()["scope"] == "repo read:org workflow"
    });
    http.assert_sent(|r| {
        r.url() == "https://api.github.com/user"
            && r.has_header("authorization", &format!("Bearer {TOKEN}"))
    });

    app.get("/api/github")
        .token(&token)
        .await
        .assert_ok()
        .assert_json(json!({ "logged_in": true, "login": "octo-tester", "scopes": ["repo", "read:org", "workflow"] }));
    // Not an agent login: not listed with them, and their endpoints can't touch it.
    app.get("/api/logins")
        .token(&token)
        .await
        .assert_json(json!([]));
    app.put("/api/logins/github")
        .token(&token)
        .json(json!({ "kind": "api_key", "value": "x" }))
        .await
        .assert_status(422);
    app.delete("/api/logins/github")
        .token(&token)
        .await
        .assert_status(422);
    // The token leaves Core only inside a session.start.
    for path in ["/api/github", "/api/logins", "/api/events", "/api/me"] {
        let body = app.get(path).token(&token).await.text().to_string();
        assert!(!body.contains(TOKEN), "{path} leaked the token");
    }
    let stored = laravel::db::table("logins")
        .pluck::<String>("value")
        .await
        .unwrap();
    assert!(stored.len() == 1 && !stored[0].contains(TOKEN));
    assert_eq!(
        app::github::for_start().await.unwrap().unwrap().token,
        TOKEN
    );

    app.get("/api/github/repos")
        .token(&token)
        .await
        .assert_ok()
        .assert_json(json!([{ "full_name": "example/demo", "clone_url": "https://github.com/example/demo.git", "default_branch": "main", "private": true, "language": "Swift", "pushed_at": "2026-12-12T09:30:00Z" }]));
    // A search looks only through the repos the login reaches, any case; never GitHub's public search.
    app.get("/api/github/repos?q=OTHER")
        .token(&token)
        .await
        .assert_ok()
        .assert_json(json!([{ "full_name": "example/Other", "clone_url": "https://github.com/example/other.git", "default_branch": "dev", "private": false }]));
    http.assert_not_sent(|r| r.url().contains("search/repositories"));

    // A token GitHub refuses is dropped: sessions stop carrying it and the app asks again.
    app.get("/api/github/repos")
        .token(&token)
        .await
        .assert_status(409);
    event(&app, &token, "github.login_failed").await;
    app.get("/api/github")
        .token(&token)
        .await
        .assert_json(json!({ "logged_in": false }));
    assert!(app::github::for_start().await.unwrap().is_none());
}

#[laravel::test]
async fn a_denied_login_stores_nothing_and_logout_always_works(app: Application) {
    let token = owner(&app).await;
    let _http = client::fake()
        .with("github.com/login/device/code", device_code())
        .with(
            "github.com/login/oauth/access_token",
            json!({ "error": "access_denied" }),
        )
        .prevent_stray_requests();

    app.post("/api/github/login")
        .token(&token)
        .await
        .assert_ok();
    let failed = event(&app, &token, "github.login_failed").await;
    assert_eq!(failed["data"]["reason"], "The login was denied on GitHub.");
    app.get("/api/github")
        .token(&token)
        .await
        .assert_json(json!({ "logged_in": false }));
    app.delete("/api/github")
        .token(&token)
        .await
        .assert_status(204);
    app.delete("/api/github")
        .token(&token)
        .await
        .assert_status(204);
    // App endpoints only.
    app.get("/api/github").await.assert_status(401);
}

#[laravel::test]
async fn a_github_project_gets_its_branch_from_github(app: Application) {
    let token = owner(&app).await;
    let http = client::fake()
        .with("github.com/login/device/code", device_code())
        .with(
            "github.com/login/oauth/access_token",
            json!({ "access_token": TOKEN, "scope": "repo" }),
        )
        .with(
            "api.github.com/repos/example/demo/branches/feat/x",
            json!({ "name": "feat/x" }),
        )
        .with(
            "api.github.com/repos/example/demo/branches/*",
            client::response().status(404),
        )
        .with(
            "api.github.com/repos/example/demo",
            json!({ "default_branch": "development" }),
        )
        .with(
            "api.github.com/repos/example/gone",
            client::response().status(404),
        )
        .with("api.github.com/user", json!({ "login": "octo-tester" }))
        .prevent_stray_requests();
    let create =
        async |body: serde_json::Value| app.post("/api/projects").token(&token).json(body).await;

    // Not logged in yet: nothing asked, nothing stored, as before.
    let before =
        create(json!({ "name": "a", "repo_url": "https://github.com/example/demo.git" })).await;
    before
        .assert_created()
        .assert_json(json!({ "default_branch": null }));
    http.assert_nothing_sent();

    app.post("/api/github/login")
        .token(&token)
        .await
        .assert_ok();
    event(&app, &token, "github.logged_in").await;

    create(json!({ "name": "b", "repo_url": "https://github.com/example/demo.git" }))
        .await
        .assert_created()
        .assert_json(json!({ "default_branch": "development" }));
    create(json!({ "name": "c", "repo_url": "https://github.com/example/demo", "default_branch": "feat/x" }))
        .await
        .assert_created()
        .assert_json(json!({ "default_branch": "feat/x" }));
    create(json!({ "name": "d", "repo_url": "https://github.com/example/demo.git", "default_branch": "master" }))
        .await
        .assert_status(422)
        .assert_see("The repo has no branch with that name");
    // A repo GitHub can't find is refused: a project on it could never fetch, branch or open a pull request.
    create(json!({ "name": "g", "repos": [{ "url": "https://github.com/example/gone" }] }))
        .await
        .assert_status(422)
        .assert_see("Can't find example/gone on GitHub");
    // Each repo of a project gets its branch the same way, at creation and when added.
    let several =
        create(json!({ "name": "f", "repos": [{ "url": "https://github.com/example/demo.git" }] }))
            .await;
    several.assert_created().assert_json(
        json!({ "default_branch": "development", "repos": [{ "default_branch": "development" }] }),
    );
    let several = several.json()["id"].as_str().unwrap().to_owned();
    app.post(format!("/api/projects/{several}/repos"))
        .token(&token)
        .json(json!({ "url": "https://github.com/example/demo", "name": "again", "default_branch": "master" }))
        .await
        .assert_status(422)
        .assert_see("The repo has no branch with that name");
    // Other hosts aren't asked.
    create(json!({ "name": "e", "repo_url": "https://gitlab.com/example/demo.git", "default_branch": "master" }))
        .await
        .assert_created()
        .assert_json(json!({ "default_branch": "master" }));

    // Edits: a new repo without a branch gets its default; a wrong branch is refused.
    let id = before.json()["id"].as_str().unwrap().to_owned();
    let patch = async |body: serde_json::Value| {
        app.patch(format!("/api/projects/{id}"))
            .token(&token)
            .json(body)
            .await
    };
    patch(json!({ "default_branch": "master" }))
        .await
        .assert_status(422);
    patch(json!({ "default_branch": null }))
        .await
        .assert_ok()
        .assert_json(json!({ "default_branch": "development" }));
    patch(json!({ "default_branch": "feat/x" }))
        .await
        .assert_ok();
    patch(json!({ "name": "renamed", "repo_url": "https://github.com/example/demo.git" }))
        .await
        .assert_ok()
        .assert_json(json!({ "default_branch": "feat/x" }));
    // Another host isn't asked: the branch stays as it was.
    patch(json!({ "repo_url": "https://gitlab.com/example/demo.git" }))
        .await
        .assert_ok()
        .assert_json(json!({ "default_branch": "feat/x" }));
    patch(json!({ "repo_url": "https://github.com/example/demo.git" }))
        .await
        .assert_ok()
        .assert_json(json!({ "default_branch": "development" }));
}

#[laravel::test]
async fn branches_list_the_default_first_then_by_name_across_pages(app: Application) {
    let token = owner(&app).await;
    app.get("/api/github/repos/example/demo/branches")
        .token(&token)
        .await
        .assert_status(409)
        .assert_see("Log in to GitHub first.");
    let first: Vec<serde_json::Value> = (0..100)
        .map(|i| json!({ "name": format!("feat/{i:03}"), "protected": false }))
        .collect();
    let http = client::fake()
        .with("github.com/login/device/code", device_code())
        .with(
            "github.com/login/oauth/access_token",
            json!({ "access_token": TOKEN, "scope": "repo" }),
        )
        .with(
            "api.github.com/repos/example/demo/branches*",
            client::sequence().push(json!(first)).push(json!([
                { "name": "development", "protected": true },
                { "name": "alpha" },
            ])),
        )
        .with(
            "api.github.com/repos/example/demo",
            json!({ "default_branch": "development" }),
        )
        .with(
            "api.github.com/repos/example/gone*",
            client::response().status(404),
        )
        .with("api.github.com/user", json!({ "login": "octo-tester" }))
        .prevent_stray_requests();
    app.post("/api/github/login")
        .token(&token)
        .await
        .assert_ok();
    event(&app, &token, "github.logged_in").await;

    let json = app
        .get("/api/github/repos/example/demo/branches")
        .token(&token)
        .await
        .assert_ok()
        .json();
    assert_eq!(json["default_branch"], "development");
    let names: Vec<&str> = json["branches"]
        .as_array()
        .unwrap()
        .iter()
        .map(|b| b["name"].as_str().unwrap())
        .collect();
    assert_eq!(names.len(), 102);
    assert_eq!(&names[..3], ["development", "alpha", "feat/000"]);
    assert_eq!(json["branches"][0]["protected"], true);
    assert_eq!(json["branches"][1]["protected"], false);
    http.assert_sent(|r| r.url().contains("branches") && r.url().contains("page=2"));

    app.get("/api/github/repos/example/gone/branches")
        .token(&token)
        .await
        .assert_status(404)
        .assert_see("Can't find that repo, or your GitHub account can't open it.");
    // App endpoints only.
    app.get("/api/github/repos/example/demo/branches")
        .await
        .assert_status(401);
}
