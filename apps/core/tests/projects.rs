//! Projects (E2-4): CRUD per the contract, each write an event in its transaction.
#![allow(clippy::unwrap_used)]

use laravel::testing::prelude::*;

async fn paired(app: &Application, kind: &str) -> (String, String) {
    let model_kind = if kind == "app" {
        app::models::Kind::App
    } else {
        app::models::Kind::Runner
    };
    let code = app::pairing::issue_code(model_kind, None).await.unwrap().0;
    let json = app
        .post("/api/pair/claim")
        .json(json!({ "code": code, "name": "Box", "kind": kind, "platform": "linux-x64" }))
        .await
        .json();
    (
        json["token"].as_str().unwrap().to_owned(),
        json["device"]["id"].as_str().unwrap().to_owned(),
    )
}

async fn kinds(app: &Application, token: &str) -> Vec<String> {
    let events = app.get("/api/events").token(token).await.json();
    events
        .as_array()
        .unwrap()
        .iter()
        .map(|e| e["kind"].as_str().unwrap().to_owned())
        .collect()
}

#[laravel::test]
async fn a_project_is_created_changed_and_deleted_with_events(app: Application) {
    let (token, _) = paired(&app, "app").await;

    let created = app
        .post("/api/projects")
        .token(&token)
        .json(json!({ "name": "demo", "repo_url": "https://github.com/example/demo.git" }))
        .await;
    created.assert_created().assert_json(json!({
        "name": "demo",
        "repo_url": "https://github.com/example/demo.git",
        "default_branch": null,
    }));
    // A project has no machine: Core picks one for each session.
    assert!(created.json().get("runner_id").is_none());
    let id = created.json()["id"].as_str().unwrap().to_owned();
    assert!(id.starts_with("prj_"));

    // A PATCH changes only what it sends; null clears.
    app.patch(format!("/api/projects/{id}"))
        .token(&token)
        .json(json!({ "default_branch": "main" }))
        .await
        .assert_ok()
        .assert_json(json!({ "name": "demo", "default_branch": "main" }));
    app.get(format!("/api/projects/{id}"))
        .token(&token)
        .await
        .assert_ok()
        .assert_json(json!({ "id": id, "default_branch": "main" }));
    app.get("/api/projects")
        .token(&token)
        .await
        .assert_json_count(1);

    app.delete(format!("/api/projects/{id}"))
        .token(&token)
        .await
        .assert_status(204);
    app.get(format!("/api/projects/{id}"))
        .token(&token)
        .await
        .assert_not_found()
        .assert_json(json!({ "error": { "code": "not_found" } }));
    app.patch(format!("/api/projects/{id}"))
        .token(&token)
        .json(json!({ "name": "x" }))
        .await
        .assert_not_found();
    app.get("/api/projects")
        .token(&token)
        .await
        .assert_json_count(0);

    let kinds = kinds(&app, &token).await;
    assert!(kinds.ends_with(&[
        "project.created".into(),
        "project.updated".into(),
        "project.deleted".into()
    ]));
}

#[laravel::test]
async fn bad_input_is_refused(app: Application) {
    let (token, _) = paired(&app, "app").await;
    for body in [
        json!({}),
        json!({ "name": "" }),
        json!({ "name": "x", "repo_url": "--upload-pack=touch /tmp/x" }),
        json!({ "name": "x", "repo_url": "/etc" }),
        json!({ "name": "x", "repo_url": "file:///etc" }),
        json!({ "name": "x", "default_branch": "-x" }),
        json!({ "name": "x", "default_branch": "a b" }),
    ] {
        app.post("/api/projects")
            .token(&token)
            .json(body.clone())
            .await
            .assert_unprocessable();
    }
    app.post("/api/projects")
        .token(&token)
        .json(json!({ "name": "x", "repo_url": "/etc" }))
        .await
        .assert_json(json!({ "error": { "message": "Use a repo address that starts with https://, ssh:// or git@." } }));
    app.post("/api/projects")
        .token(&token)
        .json(json!({ "name": "x", "repo_url": "git@github.com:example/demo.git" }))
        .await
        .assert_created();
    app.patch("/api/projects/prj_nope")
        .token(&token)
        .json(json!({ "name": "x" }))
        .await
        .assert_not_found();
}

#[laravel::test]
async fn machines_cant_manage_projects(app: Application) {
    let (runner_token, _) = paired(&app, "runner").await;
    app.get("/api/projects")
        .token(&runner_token)
        .await
        .assert_status(401);
}

#[laravel::test]
async fn what_the_repos_need_is_told_with_the_project_as_it_is_stored(app: Application) {
    let (token, _) = paired(&app, "app").await;
    let created = app
        .post("/api/projects")
        .token(&token)
        .json(json!({ "name": "demo", "repo_url": "https://github.com/example/demo.git" }))
        .await;
    let id = created.json()["id"].as_str().unwrap().to_owned();
    // The project as it was before GitHub was asked.
    let mut held = app::models::Project::find(&id).await.unwrap().unwrap();
    (app.patch(format!("/api/projects/{id}")).token(&token))
        .json(json!({ "name": "renamed" }))
        .await
        .assert_ok();

    let facts = serde_json::from_value(json!({ "fetched_at": "2026-12-10T09:00:00Z",
        "repos": [{ "repo": "demo", "fetch_state": "ok", "languages": [{ "name": "Rust", "share": 1.0 }] }] }));
    app::projects::read_needs(&mut held, &facts.unwrap())
        .await
        .unwrap();

    let events = app.get("/api/events").token(&token).await.json();
    let last = (events.as_array().unwrap().iter())
        .rfind(|e| e["kind"] == "project.updated")
        .unwrap();
    assert_eq!(last["data"]["name"], "renamed");
    assert_eq!(last["data"]["needs_read"], json!(["cargo"]));
}
