//! A project's own base branch, branch prefix and draft choice, what a session is told of them,
//! and the project's note: how it works, in the person's own words.
#![allow(clippy::unwrap_used)]

use ainkrad_protocol::link::{Down, SessionStart};
use app::models::{Kind, Login, Secret};
use laravel::http::client;
use laravel::model::create;
use laravel::testing::prelude::*;
use serde_json::Value;

#[path = "support/sessions.rs"]
mod sessions;
use sessions::{Socket, linked, next, paired, project, said, turn_end, typed};

const NOTE: &str = "Branch from development.\nRun make test before a pull request.";
const TOLD: &str = "\n  Branch from development.\n  Run make test before a pull request.";
const TOKEN: &str = "gho_made_up_token_for_tests";

async fn patched(app: &Application, token: &str, path: &str, body: Value) -> Value {
    let changed = app.patch(path).token(token).json(body).await;
    changed.assert_ok();
    changed.json()
}

/// Starts a session of `project` as an app with the prefix `app/` does; its id and start frame.
async fn started(
    app: &Application,
    machine: &mut Socket,
    token: &str,
    project: &str,
) -> (String, SessionStart) {
    let body = json!({
        "project_id": project, "agent": "claude", "prompt": "Fix login", "branch_prefix": "app/"
    });
    let created = app.post("/api/sessions").token(token).json(body).await;
    created.assert_created();
    let Down::SessionStart(start) = next(machine).await else {
        panic!("no start")
    };
    (
        created.json()["id"].as_str().unwrap().to_owned(),
        start.as_ref().clone(),
    )
}

async fn brief(app: &Application, token: &str, query: &str) -> Value {
    let brief = (app.get(format!("/api/brain/brief?{query}")).token(token)).await;
    brief.assert_ok();
    brief.json()
}

#[laravel::test]
async fn a_projects_own_settings_are_kept_checked_and_given_up(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let id = project(&app, &token).await;
    let path = format!("/api/projects/{id}");
    let shown = async || app.get(&path).token(&token).await.json();

    let before = shown().await;
    assert_eq!(before["base_branch"], Value::Null);
    assert_eq!(before["branch_prefix"], Value::Null);
    assert_eq!(before["pr_draft"], Value::Null);

    let set = patched(
        &app,
        &token,
        &path,
        json!({ "base_branch": "development", "branch_prefix": " harbor/ ", "pr_draft": false }),
    )
    .await;
    assert_eq!(set["base_branch"], "development");
    assert_eq!(set["branch_prefix"], "harbor/");
    assert_eq!(set["pr_draft"], false);
    // Sessions start from the project's base in every repo without its own; the repo's default
    // stays what it was.
    assert_eq!(set["repos"][0]["base"], "development");
    assert_eq!(set["base"], "development");
    assert_eq!(set["repos"][0]["default_branch"], "main");
    assert_eq!(set["default_branch"], "main");

    // A repo may set its own, and give it up.
    let repo = format!("{path}/repos/{}", set["repos"][0]["id"].as_str().unwrap());
    let own = patched(&app, &token, &repo, json!({ "base_branch": "release" })).await;
    assert_eq!(own["repos"][0]["base_branch"], "release");
    assert_eq!(own["repos"][0]["base"], "release");
    // A request that names nothing changes nothing.
    let same = patched(&app, &token, &repo, json!({})).await;
    assert_eq!(same["repos"][0]["base_branch"], "release");
    let followed = patched(&app, &token, &repo, json!({ "base_branch": "" })).await;
    assert_eq!(followed["repos"][0]["base"], "development");

    for body in [
        json!({ "base_branch": "a branch" }),
        json!({ "base_branch": "-force" }),
        json!({ "base_branch": "a`b" }),
        json!({ "base_branch": "a..b" }),
        json!({ "branch_prefix": "a..b/" }),
        json!({ "branch_prefix": "`rm`/" }),
    ] {
        (app.patch(&path).token(&token).json(body).await).assert_status(422);
    }

    // "" is no prefix; the other two go back to where they started.
    let reset = patched(
        &app,
        &token,
        &path,
        json!({ "base_branch": "", "branch_prefix": "", "pr_draft_own": false }),
    )
    .await;
    assert_eq!(reset["base_branch"], Value::Null);
    assert_eq!(reset["repos"][0]["base"], "main");
    assert_eq!(reset["branch_prefix"], "");
    assert_eq!(reset["pr_draft"], Value::Null);
    let reset = patched(&app, &token, &path, json!({ "branch_prefix_own": false })).await;
    assert_eq!(reset["branch_prefix"], Value::Null);
}

#[laravel::test]
async fn a_session_is_told_its_projects_prefix_and_starts_from_its_base(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let id = project(&app, &token).await;
    let path = format!("/api/projects/{id}");

    // With nothing of its own, the app's prefix is what is told.
    let (_, start) = started(&app, &mut machine, &token, &id).await;
    assert_eq!(start.branch_prefix.as_deref(), Some("app/"));

    let own = json!({ "base_branch": "development", "branch_prefix": "harbor/" });
    patched(&app, &token, &path, own).await;
    let (_, start) = started(&app, &mut machine, &token, &id).await;
    assert_eq!(start.branch_prefix.as_deref(), Some("harbor/"));
    assert_eq!(start.repos[0].base.as_deref(), Some("development"));
    let rules = brief(&app, &token, &format!("project={id}&branch_prefix=app/")).await;
    assert!(rules["rules"].as_str().unwrap().contains("`harbor/`"));

    patched(&app, &token, &path, json!({ "branch_prefix": "" })).await;
    let (_, start) = started(&app, &mut machine, &token, &id).await;
    assert_eq!(start.branch_prefix, None);
}

#[laravel::test]
async fn the_note_is_told_to_its_projects_sessions_and_no_other(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let id = project(&app, &token).await;
    let other = project(&app, &token).await;
    let save = async |body: Value| {
        app.post("/api/brain/memories")
            .token(&token)
            .json(body)
            .await
    };

    save(json!({ "body": NOTE, "note": true }))
        .await
        .assert_status(422);
    let saved =
        save(json!({ "body": NOTE, "kind": "procedure", "project_id": id, "note": true })).await;
    saved.assert_created();
    let saved = saved.json();
    // The person's own lines are kept.
    assert_eq!(saved["memory"]["body"], NOTE);
    assert_eq!(saved["memory"]["note"], true);
    // One to a project.
    save(json!({ "body": "Another.", "project_id": id, "note": true }))
        .await
        .assert_status(409);

    let (_, start) = started(&app, &mut machine, &token, &other).await;
    assert!(!start.brief.unwrap_or_default().contains("make test"));
    let (session, start) = started(&app, &mut machine, &token, &id).await;
    // Its lines are told indented under their own heading.
    assert!(start.brief.unwrap_or_default().contains(TOLD));

    // Rewritten while the session runs, it goes with the next prompt.
    said(&mut machine, &session, 1, &[typed("Fix login"), turn_end()]).await;
    let memory = format!(
        "/api/brain/memories/{}",
        saved["memory"]["id"].as_str().unwrap()
    );
    let rewritten = json!({ "body": "Squash nothing.\nAsk first." });
    let changed = patched(&app, &token, &memory, rewritten).await;
    assert_eq!(changed["memory"]["body"], "Squash nothing.\nAsk first.");
    (app.patch(&memory).token(&token))
        .json(json!({ "project_id": other }))
        .await
        .assert_status(422);
    app.post(format!("/api/sessions/{session}/prompt"))
        .token(&token)
        .json(json!({ "text": "Now the tests" }))
        .await
        .assert_status(202);
    let Down::SessionTell { text, .. } = next(&mut machine).await else {
        panic!("the note isn't told again")
    };
    assert!(text.contains("\n  Squash nothing.\n  Ask first."), "{text}");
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

#[laravel::test]
async fn a_repo_that_follows_the_projects_base_must_have_it(app: Application) {
    let code = app::pairing::issue_code(Kind::App, None).await.unwrap().0;
    let claim = json!({ "code": code, "name": "Mac", "kind": "app", "platform": "macos-arm64" });
    let paired = app.post("/api/pair/claim").json(claim).await.json();
    let token = paired["token"].as_str().unwrap().to_owned();
    // Made before the GitHub login, so nothing is asked about it yet.
    let id = project(&app, &token).await;
    let path = format!("/api/projects/{id}");
    log_in_to_github(paired["device"]["id"].as_str().unwrap()).await;
    let found = json!({ "name": "development" });
    let _github = client::fake()
        .with(
            "api.github.com/repos/example/demo/branches/development",
            found,
        )
        .with(
            "api.github.com/repos/example/web/branches/main",
            json!({ "name": "main" }),
        )
        .with(
            "api.github.com/repos/example/web/branches/development",
            client::response().status(404),
        )
        .with(
            "api.github.com/repos/example/web",
            json!({ "default_branch": "main" }),
        )
        .prevent_stray_requests();

    patched(&app, &token, &path, json!({ "base_branch": "development" })).await;
    let repos = format!("{path}/repos");
    let add = async |body: Value| app.post(&repos).token(&token).json(body).await;
    let web = "https://github.com/example/web.git";
    (add(json!({ "url": web, "name": "web" })).await)
        .assert_status(422)
        .assert_see("example/web");
    let added = add(json!({ "url": web, "name": "web", "base_branch": "main" })).await;
    added.assert_created();
    let repo = format!("{repos}/{}", added.json()["id"].as_str().unwrap());
    // It can't follow a base it doesn't have.
    (app.patch(&repo).token(&token))
        .json(json!({ "base_branch": "" }))
        .await
        .assert_status(422)
        .assert_see("example/web");
    // Nor can the first repo's address move to one that lacks it.
    (app.patch(&path).token(&token))
        .json(json!({ "repo_url": "https://github.com/example/web" }))
        .await
        .assert_status(422)
        .assert_see("example/web");
}

#[laravel::test]
async fn a_repos_own_base_wins_and_is_patched_only_through_its_project(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let id = project(&app, &token).await;
    let other = project(&app, &token).await;
    let path = format!("/api/projects/{id}");
    let set = patched(&app, &token, &path, json!({ "base_branch": "development" })).await;
    let repo = set["repos"][0]["id"].as_str().unwrap().to_owned();

    (app.patch(format!("/api/projects/{other}/repos/{repo}"))
        .token(&token))
    .json(json!({ "base_branch": "release" }))
    .await
    .assert_status(404);
    for bad in ["a`b", "a..b", "x.lock"] {
        (app.patch(format!("{path}/repos/{repo}")).token(&token))
            .json(json!({ "base_branch": bad }))
            .await
            .assert_status(422);
    }

    let own = json!({ "base_branch": "release" });
    patched(&app, &token, &format!("{path}/repos/{repo}"), own).await;
    let (_, start) = started(&app, &mut machine, &token, &id).await;
    assert_eq!(start.repos[0].base.as_deref(), Some("release"));
    let rules = brief(&app, &token, &format!("project={id}")).await;
    let rules = rules["rules"].as_str().unwrap();
    assert!(
        rules.contains("release") && !rules.contains("development"),
        "{rules}"
    );

    // A prefix longer than a session may have is left out of the rules, as a query's bad value is.
    let long = "a".repeat(41);
    let rules = brief(&app, &token, &format!("branch_prefix={long}")).await;
    assert!(!rules["rules"].as_str().unwrap().contains(&long));
}

#[laravel::test]
async fn a_project_has_one_note_of_a_limited_length(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let id = project(&app, &token).await;
    let save = async |body: &str| {
        let note = json!({ "body": body, "project_id": id, "note": true });
        app.post("/api/brain/memories")
            .token(&token)
            .json(note)
            .await
    };

    save(&"a".repeat(3001)).await.assert_status(422);
    // One after the other: the test's one connection can't run two (see `lore_stale.rs`).
    let first = save("Ship together.").await;
    first.assert_created();
    save("Ship apart.").await.assert_status(409);

    // A deleted note can't come back over the one written since.
    let saved = first.json();
    let memory = saved["memory"]["id"].as_str().unwrap();
    let deleted = (app
        .delete(format!("/api/brain/memories/{memory}"))
        .token(&token))
    .await;
    deleted.assert_ok();
    save("Review first.").await.assert_created();
    (app.post(format!(
        "/api/brain/changes/{}/undo",
        deleted.json()["change"]
    ))
    .token(&token))
    .await
    .assert_status(409)
    .assert_see("has a note already");
}
