//! Lore's AI access (M4 E1-3): an AI Session's notes tools reach only `/runner/lore/*`, with its
//! machine's token and its session id, while the owner allows it; its saves are named after it.
#![allow(clippy::unwrap_used)]

use ainkrad_protocol::ids::SessionId;
use app::models::{Kind, Session, State};
use laravel::db::{self, Json, col};
use laravel::model::create;
use laravel::testing::TestResponse;
use laravel::testing::prelude::*;
use serde_json::Value;

#[path = "support/lore.rs"]
mod lore;
#[path = "support/terminals.rs"]
mod terminals;
use lore::{new_note, save, token};
use terminals::paired;

/// A session of project `project` on machine `runner`.
async fn session(project: &str, runner: &str) -> String {
    let id = String::from(SessionId::generate());
    create!(Session {
        id: id.clone(),
        project_id: project.to_owned(),
        runner_id: runner.to_owned(),
        agent: "claude".to_owned(),
        title: "Tidy the queue".to_owned(),
        state: State::Working,
        mode: None,
        model: None,
        branch: None,
        branches: Json(vec![]),
        base: "main".to_owned(),
        repos: Json(vec![]),
        focus: None,
        allow: Json(vec![]),
        branch_prefix: None,
        login_id: None,
        login_pinned: false,
        model_pinned: false,
        prompt: "Tidy".to_owned(),
    })
    .await
    .unwrap();
    id
}

struct Ai<'a> {
    app: &'a Application,
    token: String,
    session: String,
}

impl Ai<'_> {
    async fn get(&self, path: &str) -> TestResponse {
        self.app
            .get(format!("/api/runner/lore{path}"))
            .token(&self.token)
            .header("x-ainkrad-session", &self.session)
            .await
    }

    async fn send(&self, method: &str, path: &str, body: Value) -> TestResponse {
        let url = format!("/api/runner/lore{path}");
        let request = match method {
            "POST" => self.app.post(url),
            _ => self.app.patch(url),
        };
        request
            .token(&self.token)
            .header("x-ainkrad-session", &self.session)
            .json(body)
            .await
    }
}

async fn setup(app: &Application) -> (String, Ai<'_>, String) {
    let owner = token(app).await;
    let (runner_token, runner) = paired(app, Kind::Runner).await;
    let project = app
        .post("/api/projects")
        .token(&owner)
        .json(json!({ "name": "Harbor" }))
        .await;
    project.assert_created();
    let project = project.json()["id"].as_str().unwrap().to_owned();
    let session = session(&project, &runner).await;
    let ai = Ai {
        app,
        token: runner_token,
        session,
    };
    (owner, ai, runner)
}

#[laravel::test]
async fn an_ai_session_searches_reads_and_writes_as_itself(app: Application) {
    let (owner, ai, runner) = setup(&app).await;
    app.get("/api/lore/settings")
        .token(&owner)
        .await
        .assert_ok()
        .assert_json(json!({ "ai_access": true }));

    let made = ai
        .send(
            "POST",
            "/notes",
            json!({ "title": "Queue notes", "body": "# Queue\n- split it\n" }),
        )
        .await;
    made.assert_created();
    let note = made.json();
    let id = note["id"].as_str().unwrap();
    assert_eq!(note["updated_by"], "AI Session · Harbor");

    ai.get(&format!("/notes/{id}"))
        .await
        .assert_ok()
        .assert_json(json!({ "body": "# Queue\n- split it\n", "version": 1 }));
    let hits = ai.get("/search?q=split").await;
    hits.assert_ok();
    assert_eq!(hits.json()[0]["note"]["id"], id);
    ai.get("/folders").await.assert_ok();

    ai.send(
        "PATCH",
        &format!("/notes/{id}"),
        json!({ "base_version": 1, "body": "# Queue\n- split it\n- by tenant\n" }),
    )
    .await
    .assert_ok()
    .assert_json(json!({ "version": 2 }));

    // History, as the owner sees it: each AI save names the session, on its machine.
    let versions = app
        .get(format!("/api/lore/notes/{id}/versions"))
        .token(&owner)
        .await
        .json();
    for v in versions.as_array().unwrap() {
        assert_eq!(v["device"], "AI Session · Harbor");
        assert_eq!(v["device_id"], runner.as_str());
        assert_eq!(v["session_id"], ai.session.as_str());
    }
    // The owner's own saves keep the Mac's name.
    let mine = save(
        &app,
        &owner,
        &json!(id),
        json!({ "base_version": 2, "body": "x\n" }),
    )
    .await;
    mine.assert_ok().assert_json(json!({ "updated_by": "Box" }));

    // A deleted session isn't offered to open.
    db::table("sessions")
        .filter(db::col("id").eq(ai.session.as_str()))
        .update(db::values! { "state": "ended" })
        .await
        .unwrap();
    app.delete(format!("/api/sessions/{}", ai.session))
        .token(&owner)
        .await
        .assert_status(204);
    let versions = app
        .get(format!("/api/lore/notes/{id}/versions"))
        .token(&owner)
        .await
        .json();
    for v in versions.as_array().unwrap() {
        assert!(v["session_id"].is_null());
    }
}

#[laravel::test]
async fn a_machine_token_reaches_no_other_lore_route(app: Application) {
    let (owner, ai, _) = setup(&app).await;
    let note = new_note(&app, &owner, json!({ "title": "Plan", "body": "a\n" })).await;
    let id = note["id"].as_str().unwrap();

    // The app's Lore routes stay the app's.
    for path in [
        "/api/lore/notes".to_owned(),
        format!("/api/lore/notes/{id}"),
        format!("/api/lore/notes/{id}/versions"),
        "/api/lore/search?q=plan".to_owned(),
        "/api/lore/settings".to_owned(),
    ] {
        app.get(path.clone())
            .token(&ai.token)
            .header("x-ainkrad-session", &ai.session)
            .await
            .assert_status(401);
    }
    // Only these five are under /runner/lore: no Trash, History, links or today.
    for path in [
        format!("/notes/{id}/versions"),
        format!("/notes/{id}/links"),
        "/today".to_owned(),
    ] {
        ai.get(&path).await.assert_status(404);
    }
    // No list of every note: only search.
    ai.get("/notes").await.assert_status(405);
    app.delete(format!("/api/runner/lore/notes/{id}"))
        .token(&ai.token)
        .header("x-ainkrad-session", &ai.session)
        .await
        .assert_status(405);
    // An app token can't use them.
    app.get("/api/runner/lore/search?q=plan")
        .token(&owner)
        .header("x-ainkrad-session", &ai.session)
        .await
        .assert_status(401);
}

#[laravel::test]
async fn only_a_session_of_this_machine_while_the_owner_allows_it(app: Application) {
    let (owner, ai, _) = setup(&app).await;
    ai.get("/search?q=x").await.assert_ok();

    // No session, or another machine's.
    app.get("/api/runner/lore/search?q=x")
        .token(&ai.token)
        .await
        .assert_status(403);
    let (_, other_runner) = paired(&app, Kind::Runner).await;
    let project = app.get("/api/projects").token(&owner).await.json()[0]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let theirs = Ai {
        app: &app,
        token: ai.token.clone(),
        session: session(&project, &other_runner).await,
    };
    theirs.get("/search?q=x").await.assert_status(403);

    // Off: every call is refused at once, writes too.
    app.patch("/api/lore/settings")
        .token(&owner)
        .json(json!({ "ai_access": false }))
        .await
        .assert_ok()
        .assert_json(json!({ "ai_access": false }));
    let refused = ai.get("/search?q=x").await;
    refused.assert_status(403);
    assert_eq!(refused.json()["error"]["code"], "forbidden");
    ai.send("POST", "/notes", json!({ "body": "x" }))
        .await
        .assert_status(403);
    app.get("/api/lore/settings")
        .token(&owner)
        .await
        .assert_json(json!({ "ai_access": false }));

    app.patch("/api/lore/settings")
        .token(&owner)
        .json(json!({ "ai_access": true }))
        .await
        .assert_ok();
    ai.get("/search?q=x").await.assert_ok();
}

#[laravel::test]
async fn an_ai_save_on_the_same_lines_is_a_conflict_with_both(app: Application) {
    let (owner, ai, _) = setup(&app).await;
    let note = new_note(
        &app,
        &owner,
        json!({ "title": "Plan", "body": "- one\n- two\n" }),
    )
    .await;
    let id = note["id"].as_str().unwrap();
    save(
        &app,
        &owner,
        &note["id"],
        json!({ "base_version": 1, "body": "- 1\n- two\n" }),
    )
    .await
    .assert_ok();
    let clash = ai
        .send(
            "PATCH",
            &format!("/notes/{id}"),
            json!({ "base_version": 1, "body": "- uno\n- two\n" }),
        )
        .await;
    clash.assert_status(409);
    let body = clash.json();
    assert_eq!(body["error"]["code"], "conflict");
    assert_eq!(body["conflict"]["head"]["body"], "- 1\n- two\n");
    assert_eq!(body["conflict"]["yours"], "- uno\n- two\n");
    assert_eq!(body["conflict"]["head"]["version"], 2);
    // Nothing was saved.
    app.get(format!("/api/lore/notes/{id}"))
        .token(&owner)
        .await
        .assert_json(json!({ "version": 2, "body": "- 1\n- two\n" }));
}

#[laravel::test]
async fn an_ended_failed_or_deleted_session_gets_no_notes(app: Application) {
    let (_, ai, _) = setup(&app).await;
    ai.get("/search?q=x").await.assert_ok();
    for (state, deleted) in [
        (State::Ended, false),
        (State::Failed, false),
        (State::Working, true),
    ] {
        let deleted_at = deleted.then(|| laravel::now().timestamp());
        db::table("sessions")
            .filter(col("id").eq(ai.session.as_str()))
            .update(db::values! { "state": state, "deleted_at": deleted_at })
            .await
            .unwrap();
        ai.get("/search?q=x").await.assert_status(403);
    }
    // Resumed: back at work, its notes tools work again.
    db::table("sessions")
        .filter(col("id").eq(ai.session.as_str()))
        .update(db::values! { "state": State::Interrupted, "deleted_at": None::<laravel::time::Timestamp> })
        .await
        .unwrap();
    ai.get("/search?q=x").await.assert_ok();
}

#[laravel::test]
async fn an_ai_save_from_a_stale_base_merges_and_says_so(app: Application) {
    let (owner, ai, _) = setup(&app).await;
    let note = new_note(
        &app,
        &owner,
        json!({ "title": "Plan", "body": "- one\n- two\n" }),
    )
    .await;
    let id = note["id"].as_str().unwrap();
    save(
        &app,
        &owner,
        &note["id"],
        json!({ "base_version": 1, "body": "- 1\n- two\n" }),
    )
    .await
    .assert_ok();
    let merged = ai
        .send(
            "PATCH",
            &format!("/notes/{id}"),
            json!({ "base_version": 1, "body": "- one\n- two\n- three\n" }),
        )
        .await;
    merged.assert_ok().assert_json(json!({
        "version": 3,
        "body": "- 1\n- two\n- three\n",
        "updated_by": "AI Session · Harbor",
        "merged_from": { "version": 2, "device": "Box", "lines": 1 },
    }));
}

/// The protocol's limits, which `ainkrad mcp` checks too, are the routes' own: one past each is
/// refused, the limit itself is not.
#[laravel::test]
async fn each_limit_the_notes_tools_know_is_the_routes_limit(app: Application) {
    use ainkrad_protocol::api::{MAX_FOLDER_NAME, MAX_ID, MAX_NOTE_TITLE, MAX_QUERY};
    let (owner, ai, _) = setup(&app).await;
    let long = |n: usize| "x".repeat(n);

    ai.get(&format!("/search?q={}", long(MAX_QUERY)))
        .await
        .assert_ok();
    // A query string's mistakes are a 400 (contract: searchNotes).
    ai.get(&format!("/search?q={}", long(MAX_QUERY + 1)))
        .await
        .assert_status(400);

    let made = ai
        .send(
            "POST",
            "/notes",
            json!({ "title": long(MAX_NOTE_TITLE), "body": "" }),
        )
        .await;
    made.assert_created();
    let id = made.json()["id"].as_str().unwrap().to_owned();
    for body in [
        json!({ "title": long(MAX_NOTE_TITLE + 1), "body": "" }),
        json!({ "template_id": long(MAX_ID + 1) }),
    ] {
        ai.send("POST", "/notes", body).await.assert_unprocessable();
    }
    ai.send(
        "PATCH",
        &format!("/notes/{id}"),
        json!({ "base_version": 1, "title": long(MAX_NOTE_TITLE + 1) }),
    )
    .await
    .assert_unprocessable();

    // Folders are named on the app's routes only.
    for (name, ok) in [
        (long(MAX_FOLDER_NAME), true),
        (long(MAX_FOLDER_NAME + 1), false),
    ] {
        let made = app
            .post("/api/lore/folders")
            .token(&owner)
            .json(json!({ "name": name }))
            .await;
        if ok {
            made.assert_created();
        } else {
            made.assert_unprocessable();
        }
    }
}

#[laravel::test]
async fn an_exact_title_search_finds_only_that_title(app: Application) {
    let (owner, ai, _) = setup(&app).await;
    for title in ["Plan", "Plans", "Plan B"] {
        new_note(&app, &owner, json!({ "title": title, "body": "" })).await;
    }
    let hits = ai.get("/search?q=plan&titles=true&exact=true").await;
    hits.assert_ok();
    let titles: Vec<Value> = (hits.json().as_array().unwrap().iter())
        .map(|h| h["note"]["title"].clone())
        .collect();
    assert_eq!(titles, ["Plan"]);
}
