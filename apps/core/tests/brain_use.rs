//! A memory's use: the apps hear when a session was told memories, and a memory kept while a
//! session runs goes with that session's next prompt, also when the writer is down. The writer is a
//! fake.
#![allow(clippy::unwrap_used)]

use laravel::db;
use laravel::http::client;
use laravel::testing::prelude::*;
use serde_json::Value;

#[path = "support/sessions.rs"]
mod sessions;
#[path = "support/suggestions.rs"]
mod suggestions;
use suggestions::{WRITER, list, prompted, ready, remember, waiting};

const PRS: &str = "Target the development branch with every pull request.";

/// The sessions the apps were told got memories, oldest first.
async fn used(app: &Application, token: &str) -> Vec<Value> {
    let events = app.get("/api/events").token(token).await.json();
    (events.as_array().unwrap().iter())
        .filter(|event| event["kind"] == "memory.used")
        .map(|event| event["data"]["session_id"].clone())
        .collect()
}

#[laravel::test]
async fn the_apps_hear_when_a_session_was_told_memories(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    // No memory, nothing told: a start alone says nothing.
    waiting(&app, &mut machine, &token, &project, "Done.").await;
    assert!(used(&app, &token).await.is_empty());

    remember(&app, &token, json!({ "body": PRS, "project_id": project })).await;
    let id = waiting(&app, &mut machine, &token, &project, "Done.").await;
    assert_eq!(used(&app, &token).await, [json!(id)]);
    assert_eq!(
        list(&app, &token, "/api/brain/memories").await[0]["given"],
        1
    );
}

#[laravel::test]
async fn a_memory_kept_while_a_session_runs_goes_with_its_next_prompt(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    let http = client::fake().with(WRITER, client::sequence());
    // A memory's time is its transaction's, which in a test began before anything: the two
    // sessions began a minute earlier still.
    app.travel((-1).minutes());
    let id = waiting(&app, &mut machine, &token, &project, "Done.").await;
    let other = waiting(&app, &mut machine, &token, &project, "Done.").await;
    app.travel(1.minutes());
    remember(
        &app,
        &token,
        json!({ "body": PRS, "why": "main holds releases.", "project_id": project }),
    )
    .await;

    // Whatever the prompt asks, and without the writer: the session's brief had no such memory.
    let few = json!({ "text": "yes go ahead" });
    let told = prompted(&app, &mut machine, &token, &id, 4, few.clone()).await;
    let told = told.unwrap();
    assert!(told.starts_with("these notes were kept for them after this session began:"));
    assert!(
        told.contains(PRS) && told.contains("main holds releases."),
        "{told}"
    );
    // A use of it, said to the apps; and once a session.
    let memory = &list(&app, &token, "/api/brain/memories").await[0];
    assert_eq!(
        (&memory["given"], &memory["matched"]),
        (&json!(0), &json!(1))
    );
    assert_eq!(used(&app, &token).await, [json!(id)]);
    assert_eq!(
        prompted(&app, &mut machine, &token, &id, 6, few.clone()).await,
        None
    );

    // Every running session of the place hears it, each with its own next prompt.
    let told = prompted(&app, &mut machine, &token, &other, 4, few).await;
    assert!(told.unwrap().contains(PRS));
    // One that starts now has it in its brief, and is told nothing more with a prompt.
    let late = waiting(&app, &mut machine, &token, &project, "Done.").await;
    let ask = json!({ "text": "yes go ahead" });
    assert_eq!(
        prompted(&app, &mut machine, &token, &late, 4, ask).await,
        None
    );
    http.assert_sent_count(0);
}

#[laravel::test]
async fn a_writer_that_is_down_does_not_hold_back_what_was_kept_since(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    let http = client::fake().with(WRITER, client::response().status(500));
    app.travel((-1).minutes());
    let id = waiting(&app, &mut machine, &token, &project, "Done.").await;
    app.travel(1.minutes());
    // An older memory the session wasn't told, so there is something for the writer to pick from.
    let old = "Run the linter before every commit.";
    let old = remember(&app, &token, json!({ "body": old, "project_id": project })).await;
    db::query!("UPDATE memories SET created_at = created_at - interval '1 hour' WHERE id = {old}")
        .update()
        .await
        .unwrap();
    remember(&app, &token, json!({ "body": PRS, "project_id": project })).await;

    let ask = json!({ "text": "please add a test for the login page" });
    let told = prompted(&app, &mut machine, &token, &id, 4, ask).await;
    assert!(told.unwrap().contains(PRS));
    http.assert_sent_count(1);
}
