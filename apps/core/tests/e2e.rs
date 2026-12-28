//! Core end to end (E2-8): one session through Core, driven by the first turn of the M0 Claude
//! recording. A fake machine on a real link sends the rows the machine would send for it: the
//! prompt echo, every `session/update` as an `acp` row, each permission request as an `ask`,
//! the answers, and the turn's end. Core must store each row once, move the session through its
//! states, and show the same rows in `/updates`, `/events` and the live stream.
#![allow(clippy::unwrap_used)]

use std::time::Duration;

use ainkrad_protocol::link::{Ack, Down};
use futures_util::{SinkExt, StreamExt};
use laravel::testing::prelude::*;
use serde_json::Value;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::time::timeout;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;

type Socket =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

const FIXTURE: &str = concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../packages/rust/runner/tests/fixtures/claude.jsonl"
);

/// The first turn of the recording: its prompt, then what the agent sent until the prompt's
/// result (`id` 4), as the machine records it. `None` marks where an ask waits for its answer.
fn recorded_turn() -> (String, Vec<Option<Value>>) {
    let mut prompt = String::new();
    let mut rows = Vec::new();
    for line in std::fs::read_to_string(FIXTURE).unwrap().lines() {
        let record: Value = serde_json::from_str(line).unwrap();
        let msg = &record["msg"];
        match (record["dir"].as_str(), msg["method"].as_str()) {
            (Some("out"), Some("session/prompt")) => {
                prompt = msg["params"]["prompt"][0]["text"]
                    .as_str()
                    .unwrap()
                    .to_owned();
            }
            (Some("in"), Some("session/update")) => {
                rows.push(Some(
                    json!({ "kind": "acp", "data": msg["params"]["update"] }),
                ));
            }
            (Some("in"), Some("session/request_permission")) => {
                let options: Vec<Value> = msg["params"]["options"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|o| json!({ "option_id": o["optionId"], "name": o["name"], "kind": o["kind"] }))
                    .collect();
                rows.push(Some(json!({ "kind": "ask", "data": { "tool_call": msg["params"]["toolCall"], "options": options } })));
                rows.push(None);
            }
            (Some("in"), None) if msg["id"] == 4 => {
                let result = &msg["result"];
                rows.push(Some(json!({ "kind": "turn_end", "data": { "stop_reason": result["stopReason"], "usage": result["usage"] } })));
                break;
            }
            _ => {}
        }
    }
    (prompt, rows)
}

async fn paired(app: &Application, kind: &str) -> String {
    let model_kind = if kind == "app" {
        app::models::Kind::App
    } else {
        app::models::Kind::Runner
    };
    let code = app::pairing::issue_code(model_kind, None).await.unwrap().0;
    let body = json!({ "code": code, "name": "Box", "kind": kind, "platform": "linux-x64" });
    app.post("/api/pair/claim").json(body).await.json()["token"]
        .as_str()
        .unwrap()
        .to_owned()
}

async fn linked(core: &str, token: &str) -> Socket {
    let mut request = format!("ws://{core}/api/runner/link")
        .into_client_request()
        .unwrap();
    request
        .headers_mut()
        .insert("authorization", format!("Bearer {token}").parse().unwrap());
    let mut socket = tokio_tungstenite::connect_async(request).await.unwrap().0;
    let hello = json!({ "t": "hello", "version": "1", "platform": "linux-x64", "agents": [{ "id": "claude", "name": "Claude Code", "ready": true }, { "id": "codex", "name": "Codex", "ready": true }], "sessions": [] });
    socket.send(Message::text(hello.to_string())).await.unwrap();
    assert!(matches!(next(&mut socket).await, Down::Welcome { .. }));
    socket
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

/// Sends `rows` from `seq` on, and waits for Core's ack: the newest row it holds, `acked`.
async fn send(machine: &mut Socket, id: &str, from: u64, rows: &[Value], acked: u64) {
    let events: Vec<Value> = rows
        .iter()
        .zip(from..)
        .map(|(row, seq)| {
            let mut data = row["data"].clone();
            if row["kind"] == "ask" {
                data["ask_id"] = json!(format!("ask-{seq}"));
            }
            json!({ "seq": seq, "at": "2026-12-04T14:24:51Z", "kind": row["kind"], "data": data })
        })
        .collect();
    let frame = json!({ "t": "session.events", "session_id": id, "events": events });
    machine
        .send(Message::text(frame.to_string()))
        .await
        .unwrap();
    assert_eq!(
        next(machine).await,
        Down::Ack(Ack {
            session_id: id.to_owned().into(),
            seq: acked
        })
    );
}

/// The live stream from the start, read over a plain HTTP/1.0 connection until it holds
/// `rows` session updates.
async fn streamed(core: &str, token: &str, rows: usize) -> String {
    let mut stream = tokio::net::TcpStream::connect(core).await.unwrap();
    let request = format!(
        "GET /api/events/stream HTTP/1.0\r\nHost: {core}\r\nAuthorization: Bearer {token}\r\nLast-Event-ID: 0\r\n\r\n"
    );
    stream.write_all(request.as_bytes()).await.unwrap();
    let mut body = String::new();
    let mut buffer = [0; 65536];
    while body.matches("\"session.update\"").count() < rows {
        let read = timeout(Duration::from_secs(5), stream.read(&mut buffer))
            .await
            .unwrap()
            .unwrap();
        assert!(read > 0, "the stream closed early");
        body.push_str(&String::from_utf8_lossy(&buffer[..read]));
    }
    body
}

#[laravel::test]
async fn a_recorded_claude_turn_goes_through_core_once(app: Application) {
    let (prompt, turn) = recorded_turn();
    let token = paired(&app, "app").await;
    let runner = paired(&app, "runner").await;
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let core = listener.local_addr().unwrap().to_string();
    let router = app.clone().into_router();
    laravel::task::spawn(async move { axum::serve(listener, router).await.unwrap() });
    let mut machine = linked(&core, &runner).await;

    let body = json!({ "name": "demo", "repo_url": "https://github.com/example/demo.git" });
    let project = app
        .post("/api/projects")
        .token(&token)
        .json(body)
        .await
        .json()["id"]
        .clone();
    let body = json!({ "project_id": project, "agent": "claude", "prompt": prompt });
    let id = app
        .post("/api/sessions")
        .token(&token)
        .json(body)
        .await
        .json()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let session = async || {
        app.get(format!("/api/sessions/{id}"))
            .token(&token)
            .await
            .json()
    };
    let Down::SessionStart(start) = next(&mut machine).await else {
        panic!("no start")
    };
    assert_eq!(
        (start.agent.as_str(), start.prompt.as_str()),
        ("claude", prompt.as_str())
    );

    // The prompt echo first, then the turn: each ask waits for its answer.
    let mut sent = vec![json!({ "kind": "user", "data": { "text": prompt } })];
    let mut first_batch = Vec::new();
    let mut batch = vec![sent[0].clone()];
    let mut asks = 0;
    for row in &turn {
        let Some(row) = row else {
            let seq = sent.len() as u64 - batch.len() as u64 + 1;
            send(&mut machine, &id, seq, &batch, sent.len() as u64).await;
            if first_batch.is_empty() {
                first_batch = batch.clone();
            }
            let ask_id = format!("ask-{}", sent.len());
            let now = session().await;
            assert_eq!(
                (now["state"].as_str(), now["pending_ask"]["ask_id"].as_str()),
                (Some("asking"), Some(ask_id.as_str()))
            );
            let option = now["pending_ask"]["options"][0]["option_id"]
                .as_str()
                .unwrap()
                .to_owned();
            app.post(format!("/api/sessions/{id}/answer"))
                .token(&token)
                .json(json!({ "ask_id": ask_id, "option_id": option }))
                .await
                .assert_status(202);
            assert!(
                matches!(next(&mut machine).await, Down::SessionAnswer { ask_id: got, .. } if got == ask_id)
            );
            assert_eq!(session().await["state"], "working");
            asks += 1;
            let answer =
                json!({ "kind": "answer", "data": { "ask_id": ask_id, "option_id": option } });
            sent.push(answer.clone());
            batch = vec![answer];
            continue;
        };
        sent.push(row.clone());
        batch.push(row.clone());
    }
    let seq = sent.len() as u64 - batch.len() as u64 + 1;
    send(&mut machine, &id, seq, &batch, sent.len() as u64).await;
    assert_eq!(asks, 2, "the recording asks twice");

    // A resend after a dropped link: acked again, stored once.
    send(&mut machine, &id, 1, &first_batch, sent.len() as u64).await;

    // The agent made a branch for the change: the machine says so after the turn.
    let branches =
        json!({ "kind": "branches", "data": { "current": "docs/notes", "names": ["docs/notes"] } });
    sent.push(branches.clone());
    send(
        &mut machine,
        &id,
        sent.len() as u64,
        &[branches],
        sent.len() as u64,
    )
    .await;

    let now = session().await;
    assert_eq!(now["state"], "waiting");
    assert_eq!(now["title"], "README and notes task list");
    assert_eq!(
        (&now["branch"], &now["branches"]),
        (
            &json!("docs/notes"),
            &json!([{ "repo": "demo", "name": "docs/notes" }])
        )
    );
    // Tokens from the turn's end, cost from the agent's usage updates.
    assert_eq!(
        (
            now["usage"]["input"].as_u64(),
            now["usage"]["output"].as_u64()
        ),
        (Some(8), Some(643))
    );
    assert!(
        now["usage"]["cost_usd"]
            .as_f64()
            .is_some_and(|cost| cost > 0.0)
    );

    // Every row once, in order, in each place a client reads them.
    let mut stored = Vec::new();
    let mut after = 0;
    loop {
        let page = app
            .get(format!("/api/sessions/{id}/updates?after={after}&limit=50"))
            .token(&token)
            .await
            .json();
        stored.extend(page["updates"].as_array().unwrap().iter().cloned());
        match page["next"].as_u64() {
            Some(next) => after = next,
            None => break,
        }
    }
    let seqs: Vec<u64> = stored
        .iter()
        .map(|row| row["seq"].as_u64().unwrap())
        .collect();
    assert_eq!(seqs, (1..=sent.len() as u64).collect::<Vec<_>>());
    let kinds: Vec<&str> = stored
        .iter()
        .map(|row| row["kind"].as_str().unwrap())
        .collect();
    let expected: Vec<&str> = sent
        .iter()
        .map(|row| row["kind"].as_str().unwrap())
        .collect();
    assert_eq!(kinds, expected);
    let events = app.get("/api/events").token(&token).await.json();
    let updates = events
        .as_array()
        .unwrap()
        .iter()
        .filter(|event| event["kind"] == "session.update")
        .count();
    assert_eq!(updates, sent.len(), "one event per stored row");
    let live = streamed(&core, &token, sent.len()).await;
    assert_eq!(live.matches("\"session.update\"").count(), sent.len());

    // The follow-up turn goes to the machine; ending reaches it too.
    app.post(format!("/api/sessions/{id}/prompt"))
        .token(&token)
        .json(json!({ "text": "Now add a test" }))
        .await
        .assert_status(202);
    assert!(
        matches!(next(&mut machine).await, Down::SessionPrompt { text, .. } if text == "Now add a test")
    );
    app.post(format!("/api/sessions/{id}/end"))
        .token(&token)
        .await
        .assert_status(202);
    assert!(matches!(next(&mut machine).await, Down::SessionEnd { .. }));
}
