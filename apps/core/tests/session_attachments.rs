//! Images and files sent with a prompt: what Core lets through, and a new session's own, which
//! reach its machine with the start and are kept only until then.
#![allow(clippy::unwrap_used)]

#[path = "support/sessions.rs"]
mod support;

use ainkrad_protocol::link::Down;
use app::models::Kind;
use laravel::db;
use laravel::testing::prelude::*;
use serde_json::Value;
use support::*;

fn png() -> Value {
    json!({ "type": "image", "mime_type": "image/png", "data": "iVBORw0KGgo=", "name": "shot.png" })
}

fn notes() -> Value {
    json!({ "type": "file", "mime_type": "text/markdown", "data": "IyBQbGFu", "name": "plan.md" })
}

async fn kept() -> u64 {
    db::table("session_attachments").count().await.unwrap()
}

#[laravel::test]
async fn a_new_sessions_files_reach_its_machine_and_are_kept_only_until_it_starts(
    app: Application,
) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, runner) = paired(&app, Kind::Runner).await;
    let project = project(&app, &token).await;
    let begin = |attachments: Value| {
        app.post("/api/sessions").token(&token).json(json!({
            "project_id": project, "agent": "claude", "prompt": "Read these", "runner_id": runner,
            "attachments": attachments,
        }))
    };

    // An image called a file, a type no agent reads, one too many, what isn't base64, a name of
    // two lines or none at all, and more than a machine takes at once: none starts a session.
    let pdf_image = json!({ "type": "image", "mime_type": "application/pdf", "data": "JVBE" });
    let archive = json!({ "type": "file", "mime_type": "application/zip", "data": "UEsD" });
    let text = |data: &str, name: Value| json!({ "type": "file", "mime_type": "text/plain", "data": data, "name": name });
    let large = text(&"AAAA".repeat(1_250_000), json!("large.txt"));
    for refused in [
        json!([pdf_image]),
        json!([archive]),
        json!([png(), png(), png(), png(), notes()]),
        json!([text("%%%", json!("a.txt"))]),
        json!([text("", json!("a.txt"))]),
        json!([text("aGk=", json!("a\nb.txt"))]),
        json!([text("aGk=", json!({ "is": "no name" }))]),
        json!([large.clone(), large.clone(), large]),
    ] {
        begin(refused).await.assert_status(422);
    }
    assert_eq!(kept().await, 0);

    // Its machine is away: the start waits, and what it carries waits with it.
    let created = begin(json!([png(), notes()])).await;
    created.assert_created();
    let id = created.json()["id"].as_str().unwrap().to_owned();
    // The session itself never shows them.
    assert_eq!(created.json().get("attachments"), None);
    assert_eq!(kept().await, 1);

    // The start goes out at each hello until the machine has said it runs.
    for _ in 0..2 {
        let mut machine = linked(&app, &runner_token).await;
        let Down::SessionStart(sent) = next(&mut machine).await else {
            panic!("not a start")
        };
        assert_eq!(sent.session_id.as_str(), id);
        assert_eq!(sent.attachments, vec![png(), notes()]);
    }

    // Its first rows arrive: it has started, and Core keeps the files no longer.
    let mut machine = linked(&app, &runner_token).await;
    assert!(matches!(next(&mut machine).await, Down::SessionStart(_)));
    let working = json!({ "kind": "state", "data": { "state": "working" } });
    said(&mut machine, &id, 1, &[working, typed("Read these")]).await;
    assert_eq!(kept().await, 0);
}

#[laravel::test]
async fn a_prompt_carries_images_and_files(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let id = start(&app, &mut machine, &token, json!({})).await;
    let waiting = json!({ "kind": "state", "data": { "state": "waiting" } });
    said(&mut machine, &id, 1, &[waiting]).await;

    let pdf = json!({ "type": "file", "mime_type": "application/pdf", "data": "JVBE", "name": "spec.pdf" });
    let sent = json!([png(), notes(), pdf]);
    app.post(format!("/api/sessions/{id}/prompt"))
        .token(&token)
        .json(json!({ "text": "Look", "attachments": sent }))
        .await
        .assert_status(202);
    let Down::SessionPrompt { attachments, .. } = next(&mut machine).await else {
        panic!("not a prompt")
    };
    assert_eq!(Value::from(attachments.unwrap()), sent);
}
