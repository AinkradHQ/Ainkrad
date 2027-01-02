//! A project's facts from GitHub and deleting its stale branches (M2 E3-5 P4), against faked
//! GitHub with a made-up token.
#![allow(clippy::unwrap_used)]

use ainkrad_protocol::api::SessionBranch;
use ainkrad_protocol::ids::SessionId;
use app::models::{Login, Secret, Session, SessionRepo, State};
use laravel::db::Json;
use laravel::http::client;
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

fn repository() -> serde_json::Value {
    json!({ "data": { "repository": {
        "languages": { "edges": [{ "size": 300, "node": { "name": "Rust" } }, { "size": 100, "node": { "name": "Swift" } }] },
        "defaultBranchRef": { "target": {
            "latest": { "nodes": [{ "oid": "abc123", "messageHeadline": "Fix the login", "committedDate": "2026-12-10T09:00:00Z" }] },
            "month": { "totalCount": 42 } } },
        "pullRequests": { "nodes": [{ "number": 7, "title": "Add facts", "url": "https://github.com/example/lanterna-api/pull/7",
            "headRefName": "feat/facts", "baseRefName": "main", "isDraft": true, "isCrossRepository": false,
            "createdAt": "2026-12-09T09:00:00Z", "author": { "login": "octo" },
            "commits": { "nodes": [{ "commit": { "committedDate": "2026-12-09T10:00:00Z", "statusCheckRollup": { "state": "FAILURE" } } }] } }] },
        "refs": { "nodes": [{ "name": "main", "target": { "committedDate": "2026-12-10T09:00:00Z" } },
            { "name": "feat/facts", "target": { "committedDate": "2026-12-09T09:00:00Z" } }] }
    } } })
}

/// The agent opened #7 itself with `gh`: after a turn Core finds it by the session's branch, ties it to
/// the session with the branch it goes into, and keeps what its checks say beside it.
#[laravel::test]
async fn a_pull_request_the_agent_opened_joins_its_session_with_its_checks(app: Application) {
    let (token, device) = owner(&app).await;
    log_in_to_github(&device).await;
    let (id, _) = project(&app, &token).await;
    session(&id, State::Waiting, "feat/facts").await;
    let _http = client::fake()
        .with(GRAPHQL, repository())
        .with(STATS, weeks())
        .prevent_stray_requests();
    let sessions = async || app.get("/api/sessions").token(&token).await.json();
    let session_id = sessions().await[0]["id"].as_str().unwrap().to_owned();

    app::session_pulls::follow(&session_id, true).await.unwrap();

    assert_eq!(
        sessions().await[0]["branches"],
        json!([{
            "repo": "api", "name": "feat/facts", "base": "main",
            "pr_url": "https://github.com/example/lanterna-api/pull/7",
            "checks": { "state": "failed", "since": "2026-12-09T10:00:00Z" },
        }])
    );
}

/// A branch nobody asked to merge says how many commits exist only on it, so deleting it can say
/// what is lost; one with a pull request, and the default branch, are not asked about.
#[laravel::test]
async fn a_branch_without_a_pull_request_says_how_many_commits_only_it_has(app: Application) {
    let (token, device) = owner(&app).await;
    log_in_to_github(&device).await;
    let (id, _) = project(&app, &token).await;
    let mut github = repository();
    let repo = &mut github["data"]["repository"];
    repo["defaultBranchRef"]["name"] = json!("main");
    (repo["refs"]["nodes"].as_array_mut().unwrap()).extend([
        json!({ "name": "spike/graph-tiles", "target": { "committedDate": "2026-10-01T09:00:00Z" } }),
        json!({ "name": "chore/old-notes", "target": { "committedDate": "2026-09-01T09:00:00Z" } }),
    ]);
    // The second question's answer: the oldest branch first. GitHub has no word on `b1`.
    repo["b0"] = json!({ "compare": { "behindBy": 0 } });
    let http = client::fake()
        .with(GRAPHQL, github)
        .with(STATS, weeks())
        .prevent_stray_requests();

    let facts = (app.get(format!("/api/projects/{id}/facts")).token(&token)).await;

    assert_eq!(
        facts.json()["repos"][0]["branches"],
        json!([
            { "name": "main", "last_commit_at": "2026-12-10T09:00:00Z", "in_session": false },
            { "name": "feat/facts", "last_commit_at": "2026-12-09T09:00:00Z", "in_session": false },
            { "name": "spike/graph-tiles", "last_commit_at": "2026-10-01T09:00:00Z", "in_session": false },
            { "name": "chore/old-notes", "last_commit_at": "2026-09-01T09:00:00Z", "in_session": false, "ahead": 0 },
        ])
    );
    http.assert_sent(|r| {
        let asked = &r.data()["variables"];
        asked["base"] == "main"
            && asked["b0"] == "refs/heads/chore/old-notes"
            && asked["b1"] == "refs/heads/spike/graph-tiles"
            && asked["b2"].is_null()
    });
    assert_eq!(http.sent().len(), 3);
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
            "branch": "feat/facts", "author": "octo", "created_at": "2026-12-09T09:00:00Z", "draft": true,
            // Where it goes, and what the checks say about its last commit.
            "base": "main", "checks": { "state": "failed", "since": "2026-12-09T10:00:00Z" } }],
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

/// The repo's languages say which tools its sessions need (Rust and Swift here); the person's
/// own list takes their place until they give it up.
#[laravel::test]
async fn a_project_needs_what_its_repos_say_until_the_person_says_otherwise(app: Application) {
    let (token, device) = owner(&app).await;
    log_in_to_github(&device).await;
    let (id, _) = project(&app, &token).await;
    let _http = client::fake()
        .with(GRAPHQL, repository())
        .with(STATS, weeks());
    let shown = async || {
        let project = app.get(format!("/api/projects/{id}")).token(&token).await;
        let project = project.json();
        (
            project["needs"].clone(),
            project["needs_read"].clone(),
            project["needs_own"].clone(),
        )
    };
    let edit = async |needs: serde_json::Value| {
        app.patch(format!("/api/projects/{id}"))
            .token(&token)
            .json(json!({ "needs": needs }))
            .await
    };
    assert_eq!(shown().await, (json!([]), json!([]), json!(false)));

    // Read with the facts; the GitLab repo beside it says nothing.
    (app.get(format!("/api/projects/{id}/facts"))
        .token(&token)
        .await)
        .assert_ok();
    let read = json!(["cargo", "swift"]);
    assert_eq!(shown().await, (read.clone(), read.clone(), json!(false)));

    edit(json!(["go", "docker"])).await.assert_ok();
    assert_eq!(
        shown().await,
        (json!(["go", "docker"]), read.clone(), json!(true))
    );
    // Only tools machines look for.
    edit(json!(["terraform"])).await.assert_status(422);
    edit(json!(null)).await.assert_ok();
    assert_eq!(shown().await, (read.clone(), read.clone(), json!(false)));
    // The same from a client whose JSON leaves a null out.
    edit(json!(["make"])).await.assert_ok();
    (app.patch(format!("/api/projects/{id}")).token(&token))
        .json(json!({ "needs_own": false }))
        .await
        .assert_ok();
    assert_eq!(shown().await, (read.clone(), read, json!(false)));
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
        start: None,
    };
    let branch = |repo: &str| SessionBranch {
        repo: Some(repo.into()),
        name: "feat/x".into(),
        pr_url: None,
        base: None,
        checks: None,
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
        allow: Json(vec![]),
        branch_prefix: None,
        login_id: None,
        login_pinned: false,
        model_pinned: false,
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
