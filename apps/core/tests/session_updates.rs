//! Sessions, second half (E2-6b): a fake machine streams rows; Core stores them once, acks,
//! moves the state, and relays what people do. The machine side is a raw link, so the tests see
//! exactly which frames Core sends.
#![allow(clippy::unwrap_used)]

use std::time::Duration;

use ainkrad_protocol::link::{Ack, Down};
use futures_util::{SinkExt, StreamExt};
use laravel::testing::prelude::*;
use serde_json::Value;
use tokio::time::timeout;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;

type Socket =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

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

async fn serve(app: &Application) -> String {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = format!("ws://{}", listener.local_addr().unwrap());
    let router = app.clone().into_router();
    laravel::task::spawn(async move { axum::serve(listener, router).await.unwrap() });
    address
}

/// A machine link that said hello (with `marks`); returns it and the welcome's acks.
async fn linked(core: &str, token: &str, marks: Value) -> (Socket, Vec<Ack>) {
    let mut request = format!("{core}/api/runner/link")
        .into_client_request()
        .unwrap();
    request
        .headers_mut()
        .insert("authorization", format!("Bearer {token}").parse().unwrap());
    let mut socket = tokio_tungstenite::connect_async(request).await.unwrap().0;
    let hello = json!({ "t": "hello", "version": "1", "platform": "linux-x64", "agents": [{ "id": "claude", "name": "Claude Code", "ready": true }, { "id": "codex", "name": "Codex", "ready": true }], "sessions": marks });
    socket.send(Message::text(hello.to_string())).await.unwrap();
    let Down::Welcome { ack, .. } = next(&mut socket).await else {
        panic!("no welcome")
    };
    (socket, ack)
}

async fn next(socket: &mut Socket) -> Down {
    loop {
        let frame = timeout(Duration::from_secs(5), socket.next())
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        if let Message::Text(text) = frame {
            let down: Down = serde_json::from_str(&text).unwrap();
            if down != Down::Ping {
                return down;
            }
        }
    }
}

async fn up(socket: &mut Socket, frame: Value) {
    socket.send(Message::text(frame.to_string())).await.unwrap();
}

fn rows(session: &str, rows: &[(u64, Value)]) -> Value {
    let events: Vec<Value> = rows
        .iter()
        .map(|(seq, row)| json!({ "seq": seq, "at": "2026-12-05T10:00:00Z", "kind": row["kind"], "data": row["data"] }))
        .collect();
    json!({ "t": "session.events", "session_id": session, "events": events })
}

/// A project and a session started on the linked machine; returns the session id.
async fn started(app: &Application, token: &str, machine: &mut Socket) -> String {
    let body = json!({ "name": "demo", "repo_url": "https://github.com/example/demo.git" });
    let project = app
        .post("/api/projects")
        .token(token)
        .json(body)
        .await
        .json()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let body =
        json!({ "project_id": project, "agent": "claude", "prompt": "Fix the login redirect" });
    let id = app
        .post("/api/sessions")
        .token(token)
        .json(body)
        .await
        .json()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    assert!(matches!(next(machine).await, Down::SessionStart(_)));
    id
}

async fn session(app: &Application, token: &str, id: &str) -> Value {
    app.get(format!("/api/sessions/{id}"))
        .token(token)
        .await
        .json()
}

#[laravel::test]
async fn rows_after_a_missing_one_wait_for_it(app: Application) {
    let (token, _) = paired(&app, "app").await;
    let (runner_token, _) = paired(&app, "runner").await;
    let (mut machine, _) = linked(&serve(&app).await, &runner_token, json!([])).await;
    let id = started(&app, &token, &mut machine).await;
    let chunk = || json!({ "kind": "acp", "data": { "sessionUpdate": "agent_message_chunk", "content": { "type": "text", "text": "x" } } });
    let acked = |seq| {
        Down::Ack(Ack {
            session_id: id.clone().into(),
            seq,
        })
    };

    up(
        &mut machine,
        rows(&id, &[(1, chunk()), (2, chunk()), (4, chunk())]),
    )
    .await;
    assert_eq!(next(&mut machine).await, acked(2));
    up(&mut machine, rows(&id, &[(3, chunk()), (4, chunk())])).await;
    assert_eq!(next(&mut machine).await, acked(4));
}

#[laravel::test]
async fn a_gap_stands_for_the_rows_a_machine_dropped(app: Application) {
    let (token, _) = paired(&app, "app").await;
    let (runner_token, _) = paired(&app, "runner").await;
    let (mut machine, _) = linked(&serve(&app).await, &runner_token, json!([])).await;
    let id = started(&app, &token, &mut machine).await;
    let chunk = || json!({ "kind": "acp", "data": { "sessionUpdate": "agent_message_chunk", "content": { "type": "text", "text": "x" } } });
    let gap = |from, to| json!({ "kind": "gap", "data": { "from": from, "to": to } });
    let acked = |seq| {
        Down::Ack(Ack {
            session_id: id.clone().into(),
            seq,
        })
    };

    // Rows 3..=9 were dropped: the gap takes seq 9, and row 10 follows it.
    up(
        &mut machine,
        rows(
            &id,
            &[(1, chunk()), (2, chunk()), (9, gap(3, 9)), (10, chunk())],
        ),
    )
    .await;
    assert_eq!(next(&mut machine).await, acked(10));

    // A gap that starts after a missing row still waits for it.
    up(&mut machine, rows(&id, &[(20, gap(12, 20))])).await;
    assert_eq!(next(&mut machine).await, acked(10));

    let page = app
        .get(format!("/api/sessions/{id}/updates"))
        .token(&token)
        .await
        .json();
    let seqs: Vec<u64> = page["updates"]
        .as_array()
        .unwrap()
        .iter()
        .map(|row| row["seq"].as_u64().unwrap())
        .collect();
    assert_eq!(seqs, [1, 2, 9, 10]);
    assert_eq!(page["updates"][2]["data"], json!({ "from": 3, "to": 9 }));
}

#[laravel::test]
async fn a_turn_is_stored_once_and_moves_the_session(app: Application) {
    let (token, _) = paired(&app, "app").await;
    let (runner_token, _) = paired(&app, "runner").await;
    let (mut machine, _) = linked(&serve(&app).await, &runner_token, json!([])).await;
    let id = started(&app, &token, &mut machine).await;

    let ask = json!({ "kind": "ask", "data": { "ask_id": "a1", "tool_call": { "title": "Edit login.rs" }, "options": [{ "option_id": "allow", "name": "Allow", "kind": "allow_once" }] } });
    up(&mut machine, rows(&id, &[
        (1, json!({ "kind": "user", "data": { "text": "Fix the login redirect" } })),
        (2, json!({ "kind": "acp", "data": { "sessionUpdate": "session_info_update", "title": "Login redirect loop" } })),
        (3, ask.clone()),
    ])).await;
    assert_eq!(
        next(&mut machine).await,
        Down::Ack(Ack {
            session_id: id.clone().into(),
            seq: 3
        })
    );
    let now = session(&app, &token, &id).await;
    assert_eq!(
        (now["state"].as_str(), now["title"].as_str()),
        (Some("asking"), Some("Login redirect loop"))
    );
    assert_eq!(now["pending_ask"]["ask_id"], "a1");

    // Only the open question can be answered; the answer reaches the machine.
    let answer = |ask_id: &str| json!({ "ask_id": ask_id, "option_id": "allow" });
    app.post(format!("/api/sessions/{id}/answer"))
        .token(&token)
        .json(answer("a0"))
        .await
        .assert_status(409);
    app.post(format!("/api/sessions/{id}/answer"))
        .token(&token)
        .json(json!({ "ask_id": "a1", "option_id": "alow" }))
        .await
        .assert_status(422);
    app.post(format!("/api/sessions/{id}/answer"))
        .token(&token)
        .json(answer("a1"))
        .await
        .assert_status(202);
    assert!(
        matches!(next(&mut machine).await, Down::SessionAnswer { ask_id, .. } if ask_id == "a1")
    );
    assert_eq!(session(&app, &token, &id).await["state"], "working");

    // A resend (seq 3 again) is skipped; the turn ends with its tokens counted.
    let end = json!({ "kind": "turn_end", "data": { "stop_reason": "end_turn", "usage": { "inputTokens": 8, "outputTokens": 643 } } });
    up(&mut machine, rows(&id, &[(3, ask), (4, end)])).await;
    assert_eq!(
        next(&mut machine).await,
        Down::Ack(Ack {
            session_id: id.clone().into(),
            seq: 4
        })
    );
    let now = session(&app, &token, &id).await;
    assert_eq!(now["state"], "waiting");
    assert_eq!(
        now["usage"],
        json!({ "input": 8, "output": 643, "cached": 0, "cost_usd": null })
    );

    let history = app
        .get(format!("/api/sessions/{id}/updates"))
        .token(&token)
        .await
        .json();
    let kinds: Vec<&str> = history["updates"]
        .as_array()
        .unwrap()
        .iter()
        .map(|row| row["kind"].as_str().unwrap())
        .collect();
    assert_eq!(kinds, ["user", "acp", "ask", "turn_end"]);
    assert_eq!(history["next"], Value::Null);
    let page = app
        .get(format!("/api/sessions/{id}/updates?after=1&limit=2"))
        .token(&token)
        .await
        .json();
    assert_eq!(
        (page["updates"][0]["seq"].as_u64(), page["next"].as_u64()),
        (Some(2), Some(3))
    );

    // The next prompt goes out once; a second one waits for the turn.
    let prompt = json!({ "text": "Now add a test" });
    app.post(format!("/api/sessions/{id}/prompt"))
        .token(&token)
        .json(prompt.clone())
        .await
        .assert_status(202);
    assert!(
        matches!(next(&mut machine).await, Down::SessionPrompt { text, .. } if text == "Now add a test")
    );
    app.post(format!("/api/sessions/{id}/prompt"))
        .token(&token)
        .json(prompt)
        .await
        .assert_status(409);
    app.post(format!("/api/sessions/{id}/cancel"))
        .token(&token)
        .await
        .assert_status(202);
    assert!(matches!(
        next(&mut machine).await,
        Down::SessionCancel { .. }
    ));
    app.post(format!("/api/sessions/{id}/mode"))
        .token(&token)
        .json(json!({ "mode": "plan" }))
        .await
        .assert_status(202);
    assert!(matches!(next(&mut machine).await, Down::SessionMode { mode, .. } if mode == "plan"));
    app.post(format!("/api/sessions/{id}/config"))
        .token(&token)
        .json(json!({ "id": "model", "value": "haiku" }))
        .await
        .assert_status(202);
    assert!(matches!(
        next(&mut machine).await,
        Down::SessionConfig { config_id, value, note, .. }
            if config_id == "model" && value == "haiku" && note.as_deref() == Some("Model changed to haiku.")
    ));

    let events = app.get("/api/events").token(&token).await.json();
    let updates = events
        .as_array()
        .unwrap()
        .iter()
        .filter(|event| event["kind"] == "session.update")
        .count();
    assert_eq!(updates, 4, "one event per stored row");
}

#[laravel::test]
async fn a_fast_machine_reply_is_not_overwritten(app: Application) {
    let (token, _) = paired(&app, "app").await;
    let (runner_token, _) = paired(&app, "runner").await;
    let (mut machine, _) = linked(&serve(&app).await, &runner_token, json!([])).await;
    let id = started(&app, &token, &mut machine).await;
    let turn_end = json!({ "kind": "turn_end", "data": { "stop_reason": "end_turn" } });
    up(
        &mut machine,
        rows(
            &id,
            &[
                (1, json!({ "kind": "user", "data": { "text": "Hi" } })),
                (2, turn_end.clone()),
            ],
        ),
    )
    .await;
    assert!(matches!(next(&mut machine).await, Down::Ack(_)));

    // The machine finishes the turn the moment the prompt arrives, before Core's request returns.
    let (response, ()) = tokio::join!(
        app.post(format!("/api/sessions/{id}/prompt"))
            .token(&token)
            .json(json!({ "text": "Again" })),
        async {
            assert!(matches!(
                next(&mut machine).await,
                Down::SessionPrompt { .. }
            ));
            up(
                &mut machine,
                rows(
                    &id,
                    &[
                        (3, json!({ "kind": "user", "data": { "text": "Again" } })),
                        (4, turn_end),
                    ],
                ),
            )
            .await;
            assert!(matches!(next(&mut machine).await, Down::Ack(_)));
        }
    );
    response.assert_status(202);
    assert_eq!(session(&app, &token, &id).await["state"], "waiting");
}

#[laravel::test]
async fn the_diff_comes_from_the_machine(app: Application) {
    let (token, _) = paired(&app, "app").await;
    let (runner_token, _) = paired(&app, "runner").await;
    let (mut machine, _) = linked(&serve(&app).await, &runner_token, json!([])).await;
    let id = started(&app, &token, &mut machine).await;
    app.get(format!("/api/sessions/{id}/diff"))
        .token(&token)
        .await
        .assert_status(409);
    assert!(session(&app, &token, &id).await["working_since"].is_null());

    up(
        &mut machine,
        json!({ "t": "session.state", "session_id": id, "state": "working" }),
    )
    .await;
    for _ in 0..50 {
        if session(&app, &token, &id).await["state"] == "working" {
            break;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    // A working session says since when, for "working for 45 min".
    assert!(session(&app, &token, &id).await["working_since"].is_string());
    let files = json!({ "files": [{ "path": "src/login.rs", "status": "modified", "patch": "@@ -1 +1 @@" }] });
    for (ok, status) in [(true, 200), (false, 409)] {
        let (response, ()) = tokio::join!(
            app.get(format!("/api/sessions/{id}/diff")).token(&token),
            async {
                let Down::SessionDiff { req, .. } = next(&mut machine).await else {
                    panic!("no diff request")
                };
                let reply = if ok {
                    json!({ "t": "reply", "req": req, "ok": true, "data": files })
                } else {
                    json!({ "t": "reply", "req": req, "ok": false, "error": "no worktree" })
                };
                up(&mut machine, reply).await;
            }
        );
        response.assert_status(status);
        if ok {
            response.assert_json(files.clone());
        }
    }
}

#[laravel::test]
async fn an_offline_machine_hears_its_end_on_hello(app: Application) {
    let (token, _) = paired(&app, "app").await;
    let (runner_token, _) = paired(&app, "runner").await;
    let core = serve(&app).await;
    let (mut machine, _) = linked(&core, &runner_token, json!([])).await;
    let ending = started(&app, &token, &mut machine).await;
    let staying = started(&app, &token, &mut machine).await;
    up(
        &mut machine,
        rows(
            &staying,
            &[
                (1, json!({ "kind": "user", "data": { "text": "Hi" } })),
                (
                    2,
                    json!({ "kind": "turn_end", "data": { "stop_reason": "end_turn" } }),
                ),
            ],
        ),
    )
    .await;
    assert!(matches!(next(&mut machine).await, Down::Ack(_)));
    machine.close(None).await.unwrap();
    for _ in 0..50 {
        if app.get("/api/runners").token(&token).await.json()[0]["online"] == false {
            break;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }

    app.post(format!("/api/sessions/{staying}/prompt"))
        .token(&token)
        .json(json!({ "text": "More" }))
        .await
        .assert_status(503);
    app.post(format!("/api/sessions/{ending}/end"))
        .token(&token)
        .await
        .assert_status(202);
    assert_eq!(session(&app, &token, &ending).await["state"], "ended");
    app.post(format!("/api/sessions/{ending}/end"))
        .token(&token)
        .await
        .assert_status(409);

    // Back online: the welcome acks the live session where Core stands, the machine's restart is
    // applied, and the ended one gets its end.
    let marks = json!([
        { "id": ending, "last_seq": 0, "state": "working" },
        { "id": staying, "last_seq": 2, "state": "interrupted" },
    ]);
    let (mut machine, acks) = linked(&core, &runner_token, marks).await;
    assert_eq!(
        acks,
        vec![Ack {
            session_id: staying.clone().into(),
            seq: 2
        }]
    );
    assert!(
        matches!(next(&mut machine).await, Down::SessionEnd { session_id } if session_id.as_str() == ending)
    );
    assert_eq!(
        session(&app, &token, &staying).await["state"],
        "interrupted"
    );
}

#[laravel::test]
async fn a_machine_only_writes_its_own_sessions(app: Application) {
    let (token, _) = paired(&app, "app").await;
    let (owner_token, owner) = paired(&app, "runner").await;
    let (other_token, _) = paired(&app, "runner").await;
    let core = serve(&app).await;
    let (mut owner_link, _) = linked(&core, &owner_token, json!([])).await;
    let project = app
        .post("/api/projects")
        .token(&token)
        .json(json!({ "name": "demo" }))
        .await
        .json()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let body =
        json!({ "project_id": project, "agent": "claude", "prompt": "Hi", "runner_id": owner });
    let id = app
        .post("/api/sessions")
        .token(&token)
        .json(body)
        .await
        .json()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    assert!(matches!(next(&mut owner_link).await, Down::SessionStart(_)));

    let (mut other, _) = linked(&core, &other_token, json!([])).await;
    up(
        &mut other,
        rows(
            &id,
            &[(1, json!({ "kind": "user", "data": { "text": "not mine" } }))],
        ),
    )
    .await;
    up(
        &mut other,
        json!({ "t": "session.state", "session_id": id, "state": "failed", "error": "x" }),
    )
    .await;
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(
        app.get(format!("/api/sessions/{id}/updates"))
            .token(&token)
            .await
            .json()["updates"],
        json!([])
    );
    assert_eq!(session(&app, &token, &id).await["state"], "starting");

    // The project lists its sessions.
    app.get(format!("/api/projects/{project}"))
        .token(&token)
        .await
        .assert_json(json!({ "id": project, "sessions": [{ "id": id }] }));
}
