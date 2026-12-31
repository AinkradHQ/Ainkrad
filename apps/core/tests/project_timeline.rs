//! What a project's sessions did (M2 E3-5 P4), from their starts, history rows and the event log.
#![allow(clippy::unwrap_used)]

use ainkrad_protocol::ids::SessionId;
use app::models::{Session, State};
use laravel::db::{self, Json, col};
use laravel::model::create;
use laravel::testing::prelude::*;
use laravel::time::Timestamp;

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

fn ago(minutes: i64) -> Timestamp {
    laravel::now().timestamp() - minutes.minutes()
}

/// A session of the project titled `title`, started `minutes` ago.
async fn session(project_id: &str, title: &str, minutes: i64) -> String {
    let id = String::from(SessionId::generate());
    create!(Session {
        id: id.clone(),
        project_id: project_id.to_owned(),
        runner_id: "dev_box".to_owned(),
        agent: "claude".to_owned(),
        title: title.to_owned(),
        state: State::Waiting,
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
        prompt: title.to_owned(),
    })
    .await
    .unwrap();
    db::table("sessions")
        .filter(col("id").eq(id.as_str()))
        .update(db::values! { "created_at": ago(minutes) })
        .await
        .unwrap();
    id
}

async fn row(session: &str, seq: i64, minutes: i64, kind: &str, data: serde_json::Value) {
    db::table("session_updates")
        .insert(
            db::values! { session_id: session, seq: seq, at: ago(minutes), kind: kind, data: data },
        )
        .await
        .unwrap();
}

/// `(kind, title)` of each event, oldest first.
fn kinds(page: &serde_json::Value) -> Vec<(String, String)> {
    let events = page["events"].as_array().unwrap();
    (events.iter())
        .map(|e| {
            (
                e["kind"].as_str().unwrap().to_owned(),
                e["session_title"].as_str().unwrap().to_owned(),
            )
        })
        .collect()
}

#[laravel::test]
async fn the_timeline_shows_what_the_sessions_did_newest_last(app: Application) {
    let token = owner(&app).await;
    let project = app
        .post("/api/projects")
        .token(&token)
        .json(json!({ "name": "lanterna" }))
        .await
        .json();
    let id = project["id"].as_str().unwrap().to_owned();
    let login = session(&id, "Fix the login", 60).await;
    let docs = session(&id, "Write the docs", 45).await;
    row(
        &login,
        1,
        10 * 24 * 60,
        "user",
        json!({ "text": "Look around" }),
    )
    .await;
    row(
        &login,
        2,
        50,
        "user",
        json!({ "text": "Fix the login\nand more" }),
    )
    .await;
    row(
        &login,
        3,
        48,
        "acp",
        json!({ "sessionUpdate": "agent_message_chunk" }),
    )
    .await;
    row(
        &login,
        4,
        40,
        "ask",
        json!({ "ask_id": "a1", "tool_call": { "title": "Run the tests" }, "options": [] }),
    )
    .await;
    row(
        &login,
        5,
        35,
        "answer",
        json!({ "ask_id": "a1", "option_id": "allow" }),
    )
    .await;
    row(
        &login,
        6,
        30,
        "turn_end",
        json!({ "stop_reason": "end_turn" }),
    )
    .await;
    row(&docs, 1, 25, "state", json!({ "state": "interrupted" })).await;
    row(
        &docs,
        2,
        20,
        "state",
        json!({ "state": "failed", "error": "claude isn't logged in" }),
    )
    .await;
    let pr = json!({ "repo": "api", "number": 7, "url": "https://github.com/example/lanterna-api/pull/7" });
    app::event_log::append("session.pr_opened", &login, pr)
        .await
        .unwrap();
    app::event_log::append("session.updated", &login, json!({ "state": "ended" }))
        .await
        .unwrap();
    // A rename after the end isn't a second end.
    app::event_log::append(
        "session.updated",
        &login,
        json!({ "state": "ended", "title": "x" }),
    )
    .await
    .unwrap();
    // Another project's sessions stay out.
    session("prj_other", "Elsewhere", 5).await;

    let week = app
        .get(format!("/api/projects/{id}/timeline"))
        .token(&token)
        .await;
    week.assert_ok();
    let week = week.json();
    let (l, d) = ("Fix the login".to_owned(), "Write the docs".to_owned());
    let expected = [
        ("started", &l),
        ("working", &l),
        ("started", &d),
        ("asked", &l),
        ("answered", &l),
        ("ready", &l),
        ("failed", &d),
        ("pr_opened", &l),
        ("done", &l),
    ]
    .map(|(kind, title)| (kind.to_owned(), title.clone()));
    assert_eq!(kinds(&week), expected);
    assert_eq!(week["next"], json!(null));
    let events = week["events"].as_array().unwrap();
    assert_eq!(events[1]["detail"], "Fix the login");
    assert_eq!(events[3]["detail"], "Run the tests");
    assert_eq!(events[6]["detail"], "claude isn't logged in");
    assert_eq!(
        (events[7]["repo"].clone(), events[7]["number"].clone()),
        (json!("api"), json!(7))
    );
    assert_eq!(events[0]["session_id"], login.as_str());

    // Thirty days reach the older prompt.
    let month = app
        .get(format!("/api/projects/{id}/timeline?days=30"))
        .token(&token)
        .await
        .json();
    assert_eq!(kinds(&month).len(), 10);
    assert_eq!(month["events"][0]["kind"], "working");

    // Pages walk back from the newest, each oldest first, and add up to the whole.
    let mut pages = Vec::new();
    let mut before = String::new();
    loop {
        let page = app
            .get(format!(
                "/api/projects/{id}/timeline?days=30&limit=4{before}"
            ))
            .token(&token)
            .await
            .json();
        pages.insert(0, kinds(&page));
        match page["next"].as_str() {
            Some(next) => before = format!("&before={next}"),
            None => break,
        }
    }
    assert_eq!(pages.iter().map(Vec::len).collect::<Vec<_>>(), [2, 4, 4]);
    assert_eq!(pages.concat(), kinds(&month));

    app.get(format!("/api/projects/{id}/timeline?before=nonsense"))
        .token(&token)
        .await
        .assert_status(422);
    app.get("/api/projects/prj_missing/timeline")
        .token(&token)
        .await
        .assert_status(404);
}
