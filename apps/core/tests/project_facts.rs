//! A project's facts from GitHub and deleting its stale branches (M2 E3-5 P4), against faked
//! GitHub with a made-up token.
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
const GRAPHQL: &str = "api.github.com/graphql";
const STATS: &str = "api.github.com/repos/example/lanterna-api/stats/commit_activity";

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
        name: "github".to_owned(),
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
        }]),
        base: "main".to_owned(),
        repos: Json(vec![SessionRepo {
            name: "api".into(),
            url: API.into(),
            base: "main".into(),
            current: None,
        }]),
        focus: None,
        prompt: "Fix the login".to_owned(),
    })
    .await
    .unwrap();
}

fn repository() -> serde_json::Value {
    json!({ "data": { "repository": {
        "languages": { "edges": [{ "size": 300, "node": { "name": "Rust" } }, { "size": 100, "node": { "name": "Swift" } }] },
        "defaultBranchRef": { "target": {
            "latest": { "nodes": [{ "oid": "abc123", "messageHeadline": "Fix the login", "committedDate": "2026-12-10T09:00:00Z" }] },
            "month": { "totalCount": 42 } } },
        "pullRequests": { "nodes": [{ "number": 7, "title": "Add facts", "url": "https://github.com/example/lanterna-api/pull/7",
            "headRefName": "feat/facts", "isDraft": true, "createdAt": "2026-12-09T09:00:00Z", "author": { "login": "octo" } }] },
        "refs": { "nodes": [{ "name": "main", "target": { "committedDate": "2026-12-10T09:00:00Z" } },
            { "name": "feat/facts", "target": { "committedDate": "2026-12-09T09:00:00Z" } }] }
    } } })
}

/// 14 weeks of counts, 1 to 14: the card gets the last 12.
fn weeks() -> serde_json::Value {
    (1..=14)
        .map(|n| json!({ "total": n, "week": 0, "days": [] }))
        .collect()
}

#[laravel::test]
async fn facts_come_from_github_once_per_ten_minutes(app: Application) {
    let (token, device) = owner(&app).await;
    log_in_to_github(&device).await;
    let (id, _) = project(&app, &token).await;
    session(&id, State::Waiting, "feat/facts").await;
    session(&id, State::Ended, "main").await;
    let http = client::fake()
        .with(GRAPHQL, repository())
        .with(STATS, weeks())
        .prevent_stray_requests();
    let facts = async |path: &str| {
        app.get(format!("/api/projects/{id}/facts{path}"))
            .token(&token)
            .await
    };

    let first = facts("").await;
    first.assert_ok().assert_json(json!({ "repos": [
        { "repo": "api", "fetch_state": "ok", "languages": [{ "name": "Rust", "share": 0.75 }, { "name": "Swift", "share": 0.25 }],
          "commits_this_month": 42, "weekly_commits": [3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14], "pending": false,
          "last_commit": { "sha": "abc123", "message": "Fix the login", "at": "2026-12-10T09:00:00Z" },
          "open_pull_requests": [{ "number": 7, "title": "Add facts", "url": "https://github.com/example/lanterna-api/pull/7",
            "branch": "feat/facts", "author": "octo", "created_at": "2026-12-09T09:00:00Z", "draft": true }],
          // An ended session's branch is free; a live one's isn't.
          "branches": [{ "name": "main", "in_session": false }, { "name": "feat/facts", "in_session": true }] },
        { "repo": "docs", "fetch_state": "cant_fetch", "reason": "Facts come from GitHub repos only.", "branches": [] }
    ] }));
    assert!(first.json()["fetched_at"].is_string());
    http.assert_sent(|r| {
        r.url().contains("graphql")
            && r.has_header("authorization", &format!("Bearer {TOKEN}"))
            && r.data()["variables"]["name"] == "lanterna-api"
    });
    assert_eq!(http.sent().len(), 2);

    // Cached: GitHub isn't asked again.
    facts("").await.assert_ok();
    assert_eq!(http.sent().len(), 2);
    // A refresh asks again, but at most once a minute.
    facts("?refresh=1").await.assert_ok();
    assert_eq!(http.sent().len(), 4);
    facts("?refresh=1").await.assert_ok();
    assert_eq!(http.sent().len(), 4);
    app.travel(2.minutes());
    facts("?refresh=1").await.assert_ok();
    assert_eq!(http.sent().len(), 6);
    // After ten minutes the cache is stale.
    app.travel(11.minutes());
    facts("").await.assert_ok();
    assert_eq!(http.sent().len(), 8);
}

#[laravel::test]
async fn counts_github_is_still_computing_come_back_pending(app: Application) {
    let (token, device) = owner(&app).await;
    log_in_to_github(&device).await;
    let (id, _) = project(&app, &token).await;
    let http = client::fake()
        .with(GRAPHQL, repository())
        .with(STATS, client::sequence().push(202).when_empty(weeks()))
        .prevent_stray_requests();

    app.get(format!("/api/projects/{id}/facts"))
        .token(&token)
        .await
        .assert_ok()
        .assert_json(json!({ "repos": [{ "fetch_state": "ok", "pending": true, "weekly_commits": [], "commits_this_month": 42 }] }));
    // Not cached while pending: the next open asks again and gets the counts.
    app.get(format!("/api/projects/{id}/facts"))
        .token(&token)
        .await
        .assert_json(json!({ "repos": [{ "pending": false, "weekly_commits": [3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14] }] }));
    assert_eq!(http.sent().len(), 4);
}

#[laravel::test]
async fn facts_that_cant_be_fetched_say_why(app: Application) {
    let (token, device) = owner(&app).await;
    let (id, _) = project(&app, &token).await;
    let not_found = json!({ "data": { "repository": null }, "errors": [{ "type": "NOT_FOUND", "message": "Could not resolve" }] });
    let http = client::fake()
        .with(
            GRAPHQL,
            client::sequence()
                .push(not_found)
                .push(429)
                .push(client::response().status(401))
                .push(client::failed_connection()),
        )
        .prevent_stray_requests();
    let reason = async || {
        let json = app
            .get(format!("/api/projects/{id}/facts"))
            .token(&token)
            .await
            .json();
        assert_eq!(json["repos"][0]["fetch_state"], "cant_fetch");
        json["repos"][0]["reason"].as_str().unwrap().to_owned()
    };

    assert_eq!(reason().await, "Log in to GitHub to see this repo's facts.");
    http.assert_nothing_sent();
    log_in_to_github(&device).await;
    assert_eq!(
        reason().await,
        "GitHub has no such repo, or the login can't see it."
    );
    assert_eq!(
        reason().await,
        "GitHub asked Core to slow down. Try again in a few minutes."
    );
    assert_eq!(
        reason().await,
        "GitHub no longer accepts the login. Log in again."
    );
    assert_eq!(reason().await, "GitHub didn't answer. Try again later.");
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
async fn a_merged_pull_request_from_a_session_branch_shows_on_the_timeline(app: Application) {
    let (token, device) = owner(&app).await;
    log_in_to_github(&device).await;
    let (id, _) = project(&app, &token).await;
    session(&id, State::Waiting, "feat/facts").await;
    let merged_at = (laravel::now().timestamp() - 60.minutes()).to_string();
    let mut repo = repository();
    repo["data"]["repository"]["merged"] = json!({ "nodes": [
        { "number": 9, "url": "https://github.com/example/lanterna-api/pull/9", "headRefName": "feat/facts", "mergedAt": merged_at },
        { "number": 3, "url": "https://github.com/example/lanterna-api/pull/3", "headRefName": "someone-else", "mergedAt": merged_at }
    ] });
    let _http = client::fake()
        .with(GRAPHQL, repo)
        .with(STATS, weeks())
        .prevent_stray_requests();

    let page = app
        .get(format!("/api/projects/{id}/timeline?days=7"))
        .token(&token)
        .await;
    page.assert_ok();
    let events = page.json()["events"].as_array().unwrap().clone();
    let merged: Vec<_> = events.iter().filter(|e| e["kind"] == "pr_merged").collect();
    // Only the session's own branch; a stranger's merge stays off the project's timeline.
    assert_eq!(merged.len(), 1);
    assert_eq!(merged[0]["number"], 9);
    assert_eq!(merged[0]["repo"], "api");
    assert_eq!(merged[0]["session_title"], "Fix the login");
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
async fn same_numbered_merges_in_two_repos_both_survive_paging(app: Application) {
    let (token, device) = owner(&app).await;
    let web = "https://github.com/example/lanterna-web.git";
    let repos = json!([{ "url": API, "name": "api" }, { "url": web, "name": "web" }]);
    let id = app
        .post("/api/projects")
        .token(&token)
        .json(json!({ "name": "lanterna", "repos": repos }))
        .await
        .json()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    log_in_to_github(&device).await;
    let repo = |name: &str, url: &str| SessionRepo {
        name: name.into(),
        url: url.into(),
        base: "main".into(),
        current: None,
    };
    let branch = |repo: &str| SessionBranch {
        repo: Some(repo.into()),
        name: "feat/x".into(),
        pr_url: None,
    };
    create!(Session {
        id: String::from(SessionId::generate()),
        project_id: id.clone(),
        runner_id: "dev_box".to_owned(),
        agent: "claude".to_owned(),
        title: "Both".to_owned(),
        state: State::Waiting,
        mode: None,
        model: None,
        branch: None,
        branches: Json(vec![branch("api"), branch("web")]),
        base: "main".to_owned(),
        repos: Json(vec![repo("api", API), repo("web", web)]),
        focus: None,
        prompt: "Both".to_owned(),
    })
    .await
    .unwrap();
    // Both repos merged their pull request #9 from feat/x in the same instant.
    let merged_at = (laravel::now().timestamp() - 60.minutes()).to_string();
    let mut answer = repository();
    answer["data"]["repository"]["merged"] = json!({ "nodes": [
        { "number": 9, "url": "https://github.com/example/pull/9", "headRefName": "feat/x", "mergedAt": merged_at }
    ] });
    let _http = client::fake()
        .with(GRAPHQL, answer)
        .with("*/stats/commit_activity", weeks())
        .prevent_stray_requests();

    let mut merged = Vec::new();
    let mut before: Option<String> = None;
    for _ in 0..10 {
        let cursor = before
            .as_ref()
            .map(|c| format!("&before={c}"))
            .unwrap_or_default();
        let page = app
            .get(format!(
                "/api/projects/{id}/timeline?days=7&limit=1{cursor}"
            ))
            .token(&token)
            .await
            .json();
        let events = page["events"].as_array().unwrap();
        merged.extend(
            (events.iter())
                .filter(|e| e["kind"] == "pr_merged")
                .map(|e| e["repo"].as_str().unwrap().to_owned()),
        );
        match page["next"].as_str() {
            Some(next) => before = Some(next.to_owned()),
            None => break,
        }
    }
    merged.sort();
    assert_eq!(merged, ["api", "web"]);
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
async fn a_refused_login_is_dropped_when_branches_are_deleted(app: Application) {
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
    assert!(!app::github::status().await.unwrap().logged_in);
}
