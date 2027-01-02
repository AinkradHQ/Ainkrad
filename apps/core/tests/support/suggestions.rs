//! Shared by the tests of the Brain's suggestions and of its writer: a writer that is a fake, a
//! session with something typed in it, and the lists the tests read.
#![allow(clippy::unwrap_used, dead_code)]

use std::time::Duration;

use ainkrad_protocol::link::Down;
use app::models::{Ask, Decision, Kind, Level};
use laravel::db::{self, Json};
use laravel::http::client;
use laravel::model::create;
use laravel::testing::prelude::*;
use serde_json::Value;

use super::sessions::{Socket, chunk, linked, next, paired, project, said, start, turn_end, typed};

pub const WRITER: &str = "writer.test/v1/chat/completions";
/// A turn that reads as lasting to the stand-in model.
pub const RULE: &str = "always run the linter before every commit and never skip it";

/// Waits for a lesson to be put to the person as a suggestion: nothing was saved for them.
pub async fn put_to_the_person(app: &Application, token: &str) {
    let open = async || list(app, token, "/api/decisions?kind=brain.keep&open=true").await;
    until("the lesson is put to the person", async || {
        !open().await.is_empty()
    })
    .await;
    let open = open().await;
    assert_eq!(
        (&open[0]["level"], &open[0]["asked"]),
        (&json!("suggest"), &json!("suggest"))
    );
}

/// The writer's answer to one turn.
pub fn writes(answer: Value) -> client::FakeResponse {
    client::response()
        .json(json!({ "choices": [{ "message": { "content": answer.to_string() } }] }))
}

/// A sentence to keep, as the writer answers it.
pub fn lesson(sentence: &str) -> Value {
    json!({ "keep": true, "sentence": sentence, "kind": "rule", "why": "", "relation": "new", "note": 0 })
}

/// Waits until `check` holds: Core looks at a turn just after its rows are acked.
pub async fn until(what: &str, mut check: impl AsyncFnMut() -> bool) {
    for _ in 0..100 {
        if check().await {
            return;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("never: {what}");
}

pub async fn set_writer(app: &Application, token: &str, body: Value) -> Value {
    let set = app.put("/api/brain/writer").token(token).json(body).await;
    set.assert_ok();
    set.json()
}

/// An app, a machine and a project, with the model loaded and a writer set.
pub async fn ready(app: &Application) -> (String, Socket, String) {
    app::brain::meaning::start().await.unwrap();
    let (token, _) = paired(app, Kind::App).await;
    let (runner_token, _) = paired(app, Kind::Runner).await;
    let machine = linked(app, &runner_token).await;
    let writer = json!({ "address": "https://writer.test/v1/", "model": "small-one", "key": "sk-test-0123456789" });
    set_writer(app, &token, writer).await;
    let project = project(app, &token).await;
    (token, machine, project)
}

/// A session of `project` in which the person typed `text`, once Core has looked at the turn.
pub async fn session(
    app: &Application,
    machine: &mut Socket,
    token: &str,
    project: &str,
    text: &str,
) -> String {
    let id = start(app, machine, token, json!({ "project_id": project })).await;
    let rows = [typed(text), chunk("Done, as you asked."), turn_end()];
    said(machine, &id, 1, &rows).await;
    until("the turn is looked at", async || {
        let weighed = db::query!(
            "SELECT count(*) FROM brain_record WHERE session_id = {id} AND origin = 'typed' AND weighed_at IS NOT NULL"
        )
        .scalar::<i64>()
        .await
        .unwrap();
        weighed == Some(1)
    })
    .await;
    id
}

/// A session of `project` in which the person typed `text`; Core has not looked at it yet.
pub async fn says(
    app: &Application,
    machine: &mut Socket,
    token: &str,
    project: &str,
    text: &str,
) -> String {
    let id = start(app, machine, token, json!({ "project_id": project })).await;
    said(machine, &id, 1, &[typed(text), turn_end()]).await;
    id
}

/// Waits until `count` typed rows have their vector (`looked` false) or were looked at.
pub async fn rows(count: i64, looked: bool) {
    until("the typed rows get that far", async || {
        let done = db::query!(
            "SELECT count(*) FROM brain_record r JOIN brain_meaning m USING (session_id, seq, origin)
             WHERE r.origin = 'typed' AND (r.weighed_at IS NOT NULL OR NOT {looked})"
        )
        .scalar::<i64>()
        .await
        .unwrap();
        done == Some(count)
    })
    .await;
}

pub async fn list(app: &Application, token: &str, path: &str) -> Vec<Value> {
    let listed = app.get(path).token(token).await;
    listed.assert_ok();
    listed.json().as_array().unwrap().clone()
}

/// The suggestions in `state`.
pub async fn suggestions(app: &Application, token: &str, state: &str) -> Vec<Value> {
    let mut all = list(app, token, "/api/brain/suggestions").await;
    all.retain(|suggestion| suggestion["state"] == state);
    all
}

pub async fn answer(app: &Application, token: &str, decision: &Value, chosen: &str) -> Value {
    let id = decision["id"].as_str().unwrap();
    let answered = app
        .post(format!("/api/decisions/{id}/answer"))
        .token(token)
        .json(json!({ "chosen": chosen }))
        .await;
    answered.assert_ok();
    answered.json()
}

/// Lets "Which lessons the Brain keeps" act: 59 checked decisions the person agreed with, the
/// least that allows it, and the level set.
pub async fn acting(app: &Application, token: &str) {
    for count in 0..59 {
        create!(Decision {
            // Sorts before real ids, so the newest decision is still a real one.
            id: format!("dec_00_keep_{count}"),
            kind: "brain.keep",
            subject: None::<String>,
            level: Level::Suggest,
            decider: "rules",
            rules: 1,
            facts: json!({}),
            candidates: Json(vec![]),
            chosen: Some("keep".to_owned()),
            pick: Some("keep".to_owned()),
            blocked: None::<String>,
            expected: None::<String>,
            agrees: None::<bool>,
            asked: Some(Ask::Suggest),
            open: false,
            correct: Some(true),
        })
        .await
        .unwrap();
    }
    let act = json!({ "level": "act" });
    let set = (app.patch("/api/decision-kinds/brain.keep").token(token)).json(act);
    set.await.assert_ok();
}

/// Sends `body` as the session's next prompt, as an app does, and returns what the machine got
/// before it: what the Brain tells the agent with the prompt, if anything. The machine then
/// reports the prompt back at `seq`, with the end of its turn.
pub async fn prompted(
    app: &Application,
    machine: &mut Socket,
    token: &str,
    session: &str,
    seq: u64,
    body: Value,
) -> Option<String> {
    let sent = app.post(format!("/api/sessions/{session}/prompt"));
    sent.token(token)
        .json(body.clone())
        .await
        .assert_status(202);
    let mut told = None;
    loop {
        match next(machine).await {
            Down::SessionTell { text, .. } => told = Some(text),
            Down::SessionPrompt { .. } => break,
            other => panic!("not a prompt: {other:?}"),
        }
    }
    let text = body["text"].as_str().unwrap();
    said(machine, session, seq, &[typed(text), turn_end()]).await;
    told
}

/// Saves a memory as the person does, and returns its id.
pub async fn remember(app: &Application, token: &str, body: Value) -> String {
    let saved = (app.post("/api/brain/memories").token(token).json(body)).await;
    saved.assert_created();
    saved.json()["memory"]["id"].as_str().unwrap().to_owned()
}

/// A session of `project` whose first turn is over, so it takes a prompt; the agent said `reply`.
pub async fn waiting(
    app: &Application,
    machine: &mut Socket,
    token: &str,
    project: &str,
    reply: &str,
) -> String {
    let id = start(app, machine, token, json!({ "project_id": project })).await;
    let rows = [typed("Fix login"), chunk(reply), turn_end()];
    said(machine, &id, 1, &rows).await;
    id
}
