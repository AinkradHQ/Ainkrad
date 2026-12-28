//! A project's repos (M2 E3-5 P1): created with the project or added later, removed while no
//! session works; `repo_url` and `default_branch` still read and edit the first.
#![allow(clippy::unwrap_used)]

use laravel::testing::prelude::*;

const API: &str = "https://github.com/example/lanterna-api.git";
const WEB: &str = "https://github.com/example/lanterna-web.git";
const DOCS: &str = "git@github.com:example/lanterna-docs.git";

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

async fn owner(app: &Application) -> String {
    paired(app, "app").await.0
}

fn repos(project: &serde_json::Value) -> Vec<(String, String, u64)> {
    project["repos"]
        .as_array()
        .unwrap()
        .iter()
        .map(|r| {
            (
                r["name"].as_str().unwrap().to_owned(),
                r["repo_url"].as_str().unwrap().to_owned(),
                r["position"].as_u64().unwrap(),
            )
        })
        .collect()
}

fn named(list: &[(&str, &str)]) -> Vec<(String, String, u64)> {
    (0..)
        .zip(list)
        .map(|(position, (name, url))| ((*name).to_owned(), (*url).to_owned(), position))
        .collect()
}

#[laravel::test]
async fn a_project_is_created_with_none_one_or_several_repos(app: Application) {
    let token = owner(&app).await;
    let create =
        async |body: serde_json::Value| app.post("/api/projects").token(&token).json(body).await;

    let none = create(json!({ "name": "notes" })).await;
    none.assert_created()
        .assert_json(json!({ "repo_url": null, "repos": [] }));

    let one =
        create(json!({ "name": "api", "repos": [{ "url": API, "default_branch": "main" }] })).await;
    one.assert_created()
        .assert_json(json!({ "repo_url": API, "default_branch": "main" }));
    assert_eq!(repos(&one.json()), named(&[("lanterna-api", API)]));
    assert!(
        one.json()["repos"][0]["id"]
            .as_str()
            .unwrap()
            .starts_with("rep_")
    );

    let three = create(json!({ "name": "lanterna", "repos": [
        { "url": API, "name": "api" }, { "url": WEB }, { "url": DOCS, "default_branch": "docs" },
    ] }))
    .await;
    three
        .assert_created()
        .assert_json(json!({ "repo_url": API, "default_branch": null }));
    assert_eq!(
        repos(&three.json()),
        named(&[("api", API), ("lanterna-web", WEB), ("lanterna-docs", DOCS)])
    );
    assert_eq!(three.json()["repos"][2]["default_branch"], "docs");

    // The list and the page show them too, and the event carries them.
    let id = three.json()["id"].as_str().unwrap().to_owned();
    let shown = app
        .get(format!("/api/projects/{id}"))
        .token(&token)
        .await
        .json();
    assert_eq!(repos(&shown).len(), 3);
    let listed = app.get("/api/projects").token(&token).await.json();
    assert_eq!(repos(&listed[2]).len(), 3);
    assert_eq!(repos(&listed[0]).len(), 0);
    let events = app.get("/api/events").token(&token).await.json();
    let created = events.as_array().unwrap().last().unwrap();
    assert_eq!(created["kind"], "project.created");
    assert_eq!(repos(&created["data"]).len(), 3);
}

#[laravel::test]
async fn a_body_from_before_repos_still_makes_one(app: Application) {
    let token = owner(&app).await;
    let created = app
        .post("/api/projects")
        .token(&token)
        .json(json!({ "name": "demo", "repo_url": API, "default_branch": "main" }))
        .await;
    created
        .assert_created()
        .assert_json(json!({ "repo_url": API, "default_branch": "main", "repos": [{ "name": "lanterna-api", "repo_url": API, "default_branch": "main", "position": 0 }] }));

    // A PATCH of the old fields edits the first repo, and null removes it.
    let id = created.json()["id"].as_str().unwrap().to_owned();
    let patched = app
        .patch(format!("/api/projects/{id}"))
        .token(&token)
        .json(json!({ "repo_url": WEB }))
        .await;
    patched.assert_ok();
    assert_eq!(repos(&patched.json()), named(&[("lanterna-web", WEB)]));
    let cleared = app
        .patch(format!("/api/projects/{id}"))
        .token(&token)
        .json(json!({ "repo_url": null }))
        .await;
    cleared
        .assert_ok()
        .assert_json(json!({ "repo_url": null, "repos": [] }));

    // The first can't move onto a repo the project has already.
    let two = app
        .post("/api/projects")
        .token(&token)
        .json(json!({ "name": "two", "repos": [{ "url": API }, { "url": WEB }] }))
        .await
        .json();
    let two = two["id"].as_str().unwrap();
    app.patch(format!("/api/projects/{two}"))
        .token(&token)
        .json(json!({ "repo_url": WEB }))
        .await
        .assert_unprocessable()
        .assert_json(
            json!({ "error": { "fields": { "repo_url": ["This repo is in the project already."] } } }),
        );
}

#[laravel::test]
async fn bad_or_duplicate_repos_are_refused(app: Application) {
    let token = owner(&app).await;
    let eleven: Vec<_> = (0..11)
        .map(|n| json!({ "url": format!("https://github.com/example/r{n}.git") }))
        .collect();
    for (body, field, message) in [
        (
            json!({ "name": "x", "repos": [{ "url": API }, { "url": API }] }),
            "repos.1.url",
            "This repo is in the project already.",
        ),
        (
            json!({ "name": "x", "repos": [{ "url": API, "name": "app" }, { "url": WEB, "name": "App" }] }),
            "repos.1.name",
            "Another repo of this project has that name. Give this one another name.",
        ),
        (
            json!({ "name": "x", "repos": [{ "url": API, "name": "../up" }] }),
            "repos.0.name",
            "Give the repo a short name: letters, digits, ., _ and -, starting with a letter or digit.",
        ),
        (
            json!({ "name": "x", "repos": [{ "url": "/etc" }] }),
            "repos.0.url",
            "Use a repo address that starts with https://, ssh:// or git@.",
        ),
        (
            json!({ "name": "x", "repos": eleven }),
            "repos",
            "A project holds at most 10 repos.",
        ),
        (
            json!({ "name": "x", "repo_url": API, "repos": [{ "url": WEB }] }),
            "repo_url",
            "Send the repos in repos, or one in repo_url, not both.",
        ),
    ] {
        let response = app.post("/api/projects").token(&token).json(body).await;
        response.assert_unprocessable();
        assert_eq!(
            response.json()["error"]["fields"][field][0],
            message,
            "{field}"
        );
    }
    app.get("/api/projects")
        .token(&token)
        .await
        .assert_json_count(0);
}

#[laravel::test]
async fn repos_are_added_and_removed_and_the_first_follows(app: Application) {
    let token = owner(&app).await;
    let created = app
        .post("/api/projects")
        .token(&token)
        .json(json!({ "name": "lanterna", "repos": [{ "url": API, "default_branch": "main" }] }))
        .await
        .json();
    let id = created["id"].as_str().unwrap().to_owned();
    let add = async |body: serde_json::Value| {
        app.post(format!("/api/projects/{id}/repos"))
            .token(&token)
            .json(body)
            .await
    };

    let web = add(json!({ "url": WEB, "name": "web", "default_branch": "dev" })).await;
    web.assert_created().assert_json(
        json!({ "name": "web", "repo_url": WEB, "default_branch": "dev", "position": 1 }),
    );
    add(json!({ "url": DOCS })).await.assert_created();
    add(json!({ "url": API }))
        .await
        .assert_unprocessable()
        .assert_json(
            json!({ "error": { "fields": { "url": ["This repo is in the project already."] } } }),
        );
    add(json!({ "url": "https://github.com/other/web.git" }))
        .await
        .assert_unprocessable();
    app.post("/api/projects/prj_nope/repos")
        .token(&token)
        .json(json!({ "url": WEB }))
        .await
        .assert_not_found();

    // Removing the first moves the others up; the project's row follows the new first.
    let first = created["repos"][0]["id"].as_str().unwrap().to_owned();
    app.delete(format!("/api/projects/{id}/repos/{first}"))
        .token(&token)
        .await
        .assert_status(204);
    let shown = app.get(format!("/api/projects/{id}")).token(&token).await;
    shown.assert_json(json!({ "repo_url": WEB, "default_branch": "dev" }));
    assert_eq!(
        repos(&shown.json()),
        named(&[("web", WEB), ("lanterna-docs", DOCS)])
    );
    app.delete(format!("/api/projects/{id}/repos/{first}"))
        .token(&token)
        .await
        .assert_not_found();

    // A repo of another project isn't found through this one.
    let other = app
        .post("/api/projects")
        .token(&token)
        .json(json!({ "name": "other", "repos": [{ "url": API }] }))
        .await
        .json();
    let foreign = other["repos"][0]["id"].as_str().unwrap();
    app.delete(format!("/api/projects/{id}/repos/{foreign}"))
        .token(&token)
        .await
        .assert_not_found();

    let events = app.get("/api/events").token(&token).await.json();
    let updated = events
        .as_array()
        .unwrap()
        .iter()
        .rfind(|e| e["kind"] == "project.updated" && e["subject"] == id.as_str())
        .unwrap()
        .clone();
    assert_eq!(repos(&updated["data"]).len(), 2);
}

#[laravel::test]
async fn a_repo_stays_while_a_session_of_its_project_works(app: Application) {
    let token = owner(&app).await;
    let (_, runner) = paired(&app, "runner").await;
    let project = app
        .post("/api/projects")
        .token(&token)
        .json(json!({ "name": "lanterna", "repos": [{ "url": API }, { "url": WEB }] }))
        .await
        .json();
    let (id, repo) = (
        project["id"].as_str().unwrap(),
        project["repos"][1]["id"].as_str().unwrap(),
    );
    let session = app
        .post("/api/sessions")
        .token(&token)
        .json(
            json!({ "project_id": id, "agent": "claude", "prompt": "Fix it", "runner_id": runner }),
        )
        .await;
    session.assert_created();

    app.delete(format!("/api/projects/{id}/repos/{repo}"))
        .token(&token)
        .await
        .assert_status(409)
        .assert_json(json!({ "error": { "message": "A session of this project is working; try again when it stops." } }));

    let session = session.json()["id"].as_str().unwrap().to_owned();
    laravel::db::table("sessions")
        .filter(laravel::db::col("id").eq(session))
        .update(laravel::db::values! { "state": "ended" })
        .await
        .unwrap();
    app.delete(format!("/api/projects/{id}/repos/{repo}"))
        .token(&token)
        .await
        .assert_status(204);
}

#[laravel::test]
async fn adding_stops_at_the_limit(app: Application) {
    let token = owner(&app).await;
    let url = |n: usize| format!("https://github.com/example/r{n}.git");
    let ten: Vec<_> = (0..10).map(|n| json!({ "url": url(n) })).collect();
    let project = app
        .post("/api/projects")
        .token(&token)
        .json(json!({ "name": "big", "repos": ten }))
        .await
        .json();
    let id = project["id"].as_str().unwrap();
    app.post(format!("/api/projects/{id}/repos"))
        .token(&token)
        .json(json!({ "url": url(10) }))
        .await
        .assert_unprocessable()
        .assert_json(
            json!({ "error": { "fields": { "url": ["A project holds at most 10 repos."] } } }),
        );
}

#[laravel::test]
async fn listing_projects_reads_every_projects_repos_in_one_query(app: Application) {
    use std::sync::Arc;
    use std::sync::atomic::{AtomicUsize, Ordering};

    let token = owner(&app).await;
    for name in ["a", "b", "c"] {
        let body = json!({ "name": name, "repos": [{ "url": API }, { "url": WEB }] });
        app.post("/api/projects")
            .token(&token)
            .json(body)
            .await
            .assert_created();
    }
    let reads = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&reads);
    laravel::db::listen(move |query| {
        if query.sql.contains("project_repos") {
            counter.fetch_add(1, Ordering::SeqCst);
        }
    });

    let listed = app.get("/api/projects").token(&token).await.json();
    assert_eq!(reads.load(Ordering::SeqCst), 1);
    for project in listed.as_array().unwrap() {
        assert_eq!(
            repos(project),
            named(&[("lanterna-api", API), ("lanterna-web", WEB)])
        );
    }
}
