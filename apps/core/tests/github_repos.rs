//! What Core asks GitHub about repos (E2-10, M2 E3-7 C7): repo search across connections, a
//! project's branch and a repo's branches, against faked GitHub responses.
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

const SECOND: &str = "gho_the_second_account_token_456789";

/// Starts a device login and waits for its `github.logged_in` number `nth` (from 1).
async fn connect(app: &Application, token: &str, nth: usize) -> serde_json::Value {
    app.post("/api/github/login")
        .token(token)
        .await
        .assert_ok()
        .assert_json(json!({ "user_code": "ABCD-1234", "verification_uri": "https://github.com/login/device", "expires_in": 900 }));
    for _ in 0..100 {
        let events = app.get("/api/events").token(token).await.json();
        let logged_in: Vec<_> = (events.as_array().unwrap().iter())
            .filter(|e| e["kind"] == "github.logged_in")
            .collect();
        if logged_in.len() >= nth {
            return logged_in[nth - 1]["data"].clone();
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("never logged in to GitHub");
}

#[laravel::test]
async fn search_and_refresh_skip_a_refused_connection_and_expire_it(app: Application) {
    let token = owner(&app).await;
    // The second account's token works at login, then GitHub refuses it.
    let refused_later = |ok: serde_json::Value| {
        let calls = std::sync::atomic::AtomicUsize::new(0);
        move |r: &client::Request| {
            let second = r.has_header("authorization", &format!("Bearer {SECOND}"));
            let late =
                calls.fetch_add(usize::from(second), std::sync::atomic::Ordering::SeqCst) > 0;
            if second && late {
                client::response().status(401)
            } else {
                client::response().json(ok.clone())
            }
        }
    };
    let _http = client::fake()
        .with("github.com/login/device/code", device_code())
        .with(
            "github.com/login/oauth/access_token",
            client::sequence()
                .push(json!({ "access_token": TOKEN, "scope": "repo" }))
                .push(json!({ "access_token": SECOND, "scope": "repo" })),
        )
        .with("api.github.com/user", |r: &client::Request| {
            let first = r.has_header("authorization", &format!("Bearer {TOKEN}"));
            json!({ "login": if first { "octo-tester" } else { "acme-bot" } })
        })
        .with("api.github.com/user/orgs", 404)
        .with(
            "api.github.com/user/repos*",
            refused_later(json!([{ "full_name": "example/demo", "clone_url": "https://github.com/example/demo.git", "default_branch": "main", "private": true, "size": 0 }])),
        )
        .prevent_stray_requests();
    connect(&app, &token, 1).await;
    let second = connect(&app, &token, 2).await;
    // Both answer the first search; GitHub refuses the second token in the next one.
    app.get("/api/github/repos")
        .token(&token)
        .await
        .assert_ok()
        // `size` 0: nobody pushed to it, which the picker says as "Empty".
        .assert_json(json!([{ "full_name": "example/demo", "size": 0 }]));
    app.get("/api/github/repos")
        .token(&token)
        .await
        .assert_ok()
        .assert_json(json!([{ "full_name": "example/demo" }]));
    let updated = event(&app, &token, "github.updated").await;
    assert_eq!(
        (
            updated["data"]["id"].clone(),
            updated["data"]["state"].clone()
        ),
        (second["id"].clone(), json!("expired"))
    );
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
            "api.github.com/repos/example/demo/branches",
            json!([{ "name": "feat/x" }]),
        )
        .with(
            "api.github.com/repos/example/busy/branches/*",
            client::response().status(404),
        )
        .with(
            "api.github.com/repos/example/busy/branches",
            client::response().status(503),
        )
        .with(
            "api.github.com/repos/example/busy",
            json!({ "default_branch": "main" }),
        )
        .with(
            "api.github.com/repos/example/empty/branches/*",
            client::response().status(404),
        )
        .with("api.github.com/repos/example/empty/branches", json!([]))
        .with(
            "api.github.com/repos/example/empty",
            json!({ "default_branch": "main" }),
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
    // The default branch's name alone isn't enough: the repo has branches, and not that one.
    create(json!({ "name": "j", "repo_url": "https://github.com/example/demo.git", "default_branch": "development" }))
        .await
        .assert_status(422)
        .assert_see("The repo has no branch with that name");
    // GitHub didn't say which branches there are: the branch is kept as given, not refused.
    create(json!({ "name": "k", "repo_url": "https://github.com/example/busy", "default_branch": "main" }))
        .await
        .assert_created()
        .assert_json(json!({ "default_branch": "main" }));
    // A repo with no commits has a default branch name but no branch: it can still be added.
    create(json!({ "name": "h", "repo_url": "https://github.com/example/empty", "default_branch": "main" }))
        .await
        .assert_created()
        .assert_json(json!({ "default_branch": "main" }));
    create(json!({ "name": "i", "repo_url": "https://github.com/example/empty", "default_branch": "other" }))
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

#[laravel::test]
async fn a_pasted_token_connects_its_account_and_a_refused_one_says_so(app: Application) {
    let token = owner(&app).await;
    let _http = client::fake()
        .with("api.github.com/user", |r: &client::Request| {
            if r.has_header("authorization", &format!("Bearer {TOKEN}")) {
                client::response()
                    .header("x-oauth-scopes", "repo, read:org")
                    .json(json!({ "login": "octo-tester", "public_repos": 2 }))
            } else {
                client::response().status(401)
            }
        })
        .with("api.github.com/user/orgs", json!([{ "login": "example" }]))
        .prevent_stray_requests();
    app.post("/api/github/token")
        .token(&token)
        .json(json!({ "token": format!(" {TOKEN}\n") }))
        .await
        .assert_status(201)
        .assert_json(json!({ "login": "octo-tester", "kind": "user", "state": "ready", "owners": ["octo-tester", "example"], "scopes": ["repo", "read:org"], "repos": 2 }));
    event(&app, &token, "github.logged_in").await;
    app.post("/api/github/token")
        .token(&token)
        .json(json!({ "token": SECOND }))
        .await
        .assert_status(422);
    app.post("/api/github/token")
        .token(&token)
        .json(json!({ "token": "two words" }))
        .await
        .assert_status(422);
    let listed = app.get("/api/github").token(&token).await.json();
    assert_eq!(listed.as_array().unwrap().len(), 1);
}
