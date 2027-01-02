//! A terminal relayed end to end inside one process: Core on a real port, the machine's own
//! link and terminals on the other end, viewers on the attach WebSocket. Each step waits for
//! the frame that proves it.
#![allow(clippy::unwrap_used)]

use futures_util::SinkExt;
use laravel::testing::prelude::*;
use tokio_tungstenite::tungstenite::Message;

#[path = "support/terminals.rs"]
mod support;
use support::*;

#[laravel::test]
async fn a_terminal_relays_resizes_replays_and_exits(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner_id) = paired(&app, app::models::Kind::Runner).await;
    let core = serve(&app).await;
    let (_terminals, _machine) = machine(&core, &runner_id, &runner_token);
    until("the machine is online", async || {
        app.get("/api/runners").token(&token).await.json()[0]["online"] == true
    })
    .await;
    let id = open(&app, &token, &runner_id).await;

    // First viewer: size, replay, live; then it sizes the terminal (nobody typed yet).
    let mut first = Viewer::attach(&core, &token, &id, None).await;
    first.until_seen("live").await;
    first.starts_in_order();
    assert_eq!(
        first.texts[0],
        json!({ "t": "size", "cols": 80, "rows": 24, "mine": true }),
        "a lone viewer sets the size"
    );
    first.resize(100, 30).await;
    first.type_line("printf 'said:%s\\n' one").await;
    first.until_output("said:one").await;
    first.type_line("stty size").await;
    first.until_output("30 100").await;
    assert!(
        first
            .texts
            .iter()
            .any(|t| *t == json!({ "t": "size", "cols": 100, "rows": 30, "mine": true }))
    );

    // A second viewer gets the whole ring; once it types, its size wins.
    let mut second = Viewer::attach(&core, &token, &id, None).await;
    second.until_seen("live").await;
    second.starts_in_order();
    assert!(
        second.text().contains("said:one"),
        "replayed: {}",
        second.text()
    );
    second.resize(90, 20).await;
    second.type_line("stty size").await;
    second.until_output("20 90").await;
    first.until_output("20 90").await;
    assert_eq!(
        first.texts.last().unwrap(),
        &json!({ "t": "size", "cols": 90, "rows": 20, "mine": false })
    );

    // "Take it back": the first viewer's own size again, without typing.
    first
        .ws
        .send(Message::text(json!({ "t": "claim" }).to_string()))
        .await
        .unwrap();
    let mine = json!({ "t": "size", "cols": 100, "rows": 30, "mine": true });
    while first.texts.last() != Some(&mine) {
        first.step().await;
    }
    while second.texts.last()
        != Some(&json!({ "t": "size", "cols": 100, "rows": 30, "mine": false }))
    {
        second.step().await;
    }

    // Reattaching from an offset resumes there; from a gone one, resets to the ring.
    let held = first.end();
    let mut resumed = Viewer::attach(&core, &token, &id, Some(held)).await;
    resumed.until_seen("live").await;
    resumed.starts_in_order();
    assert!(!resumed.seen.contains(&"reset".to_owned()));
    let mut reset = Viewer::attach(&core, &token, &id, Some(held + 1_000_000)).await;
    assert_eq!(reset.until_seen("reset").await["offset"], 0);
    reset.until_seen("live").await;
    reset.starts_in_order();
    assert!(reset.text().contains("said:one"));

    // Empty input is ignored; an oversized frame closes only that socket.
    second.ws.send(Message::binary(Vec::new())).await.unwrap();
    resumed
        .ws
        .send(Message::binary(vec![b'x'; 64 * 1024 + 1]))
        .await
        .unwrap();
    assert_eq!(resumed.until_closed().await, 1009);

    assert_eq!(terminal(&app, &token, &id).await["state"], "running");
    // Its folder, as the machine opened it.
    assert_eq!(
        terminal(&app, &token, &id).await["path"],
        std::env::var("HOME").unwrap()
    );
    app.post(format!("/api/terminals/{id}/signal"))
        .token(&token)
        .json(json!({ "signal": "TERM" }))
        .await
        .assert_status(422);
    app.post(format!("/api/terminals/{id}/signal"))
        .token(&token)
        .json(json!({ "signal": "CONT" }))
        .await
        .assert_status(204);
    app.patch(format!("/api/terminals/{id}"))
        .token(&token)
        .json(json!({ "title": "Build" }))
        .await
        .assert_ok()
        .assert_json(json!({ "title": "Build" }));

    second.type_line("exit 3").await;
    for viewer in [&mut first, &mut second, &mut reset] {
        assert_eq!(
            viewer.until_seen("exit").await,
            json!({ "t": "exit", "reason": "exited", "code": 3 })
        );
        assert_eq!(viewer.until_closed().await, 1000);
    }
    let ended = terminal(&app, &token, &id).await;
    assert_eq!(
        (&ended["state"], &ended["reason"], &ended["exit_code"]),
        (&json!("ended"), &json!("exited"), &json!(3))
    );

    // No output anywhere in the event log.
    let events = app
        .get("/api/events")
        .token(&token)
        .await
        .json()
        .to_string();
    assert!(events.contains("terminal.created") && events.contains("terminal.exited"));
    assert!(!events.contains("said:one") && !events.contains("last_line"));

    app.delete(format!("/api/terminals/{id}"))
        .token(&token)
        .await
        .assert_status(204);
    app.get(format!("/api/terminals/{id}"))
        .token(&token)
        .await
        .assert_status(404);
}

#[laravel::test]
async fn a_terminal_that_cant_start_ends_as_failed_not_running(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner_id) = paired(&app, app::models::Kind::Runner).await;
    let core = serve(&app).await;
    let (_terminals, _machine) = machine(&core, &runner_id, &runner_token);
    until("the machine is online", async || {
        app.get("/api/runners").token(&token).await.json()[0]["online"] == true
    })
    .await;
    // A session on this machine whose folder was never made there: the machine says so at
    // once, maybe before Core is done answering the POST.
    let project = app
        .post("/api/projects")
        .token(&token)
        .json(json!({ "name": "demo" }))
        .await
        .json();
    let session = app
        .post("/api/sessions")
        .token(&token)
        .json(json!({ "project_id": project["id"], "agent": "claude", "prompt": "hi", "runner_id": runner_id }))
        .await
        .json();
    let body = json!({ "runner_id": runner_id, "folder": { "kind": "session", "id": session["id"] }, "cols": 80, "rows": 24 });
    let created = app.post("/api/terminals").token(&token).json(body).await;
    created.assert_status(201);
    let id = created.json()["id"].as_str().unwrap().to_owned();
    // A session's terminal keeps the session's title: its shell's raw path never shows over it.
    let row = app::models::Terminal::find(&id).await.unwrap().unwrap();
    assert!(row.renamed);
    assert_eq!(row.title, session["title"].as_str().unwrap());
    until("it ended", async || {
        terminal(&app, &token, &id).await["state"] == "ended"
    })
    .await;
    let ended = terminal(&app, &token, &id).await;
    assert_eq!(ended["reason"], "failed");
    assert!(
        ended["error"].as_str().unwrap().contains("no folder"),
        "{ended}"
    );
    // It follows the session's title, until a person renames the terminal.
    let session_url = format!("/api/sessions/{}", session["id"].as_str().unwrap());
    app.patch(&session_url)
        .token(&token)
        .json(json!({ "title": "CI hang" }))
        .await
        .assert_ok();
    assert_eq!(terminal(&app, &token, &id).await["title"], "CI hang");
    app.patch(format!("/api/terminals/{id}"))
        .token(&token)
        .json(json!({ "title": "Mine" }))
        .await
        .assert_ok();
    app.patch(&session_url)
        .token(&token)
        .json(json!({ "title": "Later" }))
        .await
        .assert_ok();
    assert_eq!(terminal(&app, &token, &id).await["title"], "Mine");
}
