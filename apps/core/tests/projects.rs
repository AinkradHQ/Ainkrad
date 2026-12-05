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
    let (_, runner) = paired(&app, "runner").await;

    let created = app
        .post("/api/projects")
        .token(&token)
        .json(json!({ "name": "demo", "repo_url": "https://github.com/example/demo.git", "runner_id": runner }))
        .await;
    created.assert_created().assert_json(json!({
        "name": "demo",
        "repo_url": "https://github.com/example/demo.git",
        "default_branch": null,
        "runner_id": runner,
    }));
    let id = created.json()["id"].as_str().unwrap().to_owned();
    assert!(id.starts_with("prj_"));

    // A PATCH changes only what it sends; null clears.
    app.patch(format!("/api/projects/{id}"))
        .token(&token)
        .json(json!({ "default_branch": "main", "runner_id": null }))
        .await
        .assert_ok()
        .assert_json(json!({ "name": "demo", "default_branch": "main", "runner_id": null }));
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
    let (token, app_id) = paired(&app, "app").await;
    for body in [
        json!({}),
        json!({ "name": "" }),
        json!({ "name": "x", "repo_url": "--upload-pack=touch /tmp/x" }),
        json!({ "name": "x", "repo_url": "/etc" }),
        json!({ "name": "x", "repo_url": "file:///etc" }),
        json!({ "name": "x", "default_branch": "-x" }),
        json!({ "name": "x", "default_branch": "a b" }),
        // Only a machine that is still joined.
        json!({ "name": "x", "runner_id": app_id }),
        json!({ "name": "x", "runner_id": "dev_nope" }),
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
