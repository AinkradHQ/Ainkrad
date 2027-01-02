//! Shared by the tests that start AI Sessions: a paired app and machine, the machine's link, a
//! project, agent accounts and a started session.
#![allow(clippy::unwrap_used, dead_code)]

use std::time::Duration;

use ainkrad_protocol::link::{Down, Up};
use futures_util::{SinkExt, StreamExt};
use laravel::testing::prelude::*;
use serde_json::Value;
use tokio::time::timeout;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;

pub type Socket =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

pub async fn paired(app: &Application, kind: app::models::Kind) -> (String, String) {
    let name = if kind == app::models::Kind::App {
        "app"
    } else {
        "runner"
    };
    let code = app::pairing::issue_code(kind, None).await.unwrap().0;
    let json = app
        .post("/api/pair/claim")
        .json(json!({ "code": code, "name": "Box", "kind": name, "platform": "linux-x64" }))
        .await
        .json();
    (
        json["token"].as_str().unwrap().to_owned(),
        json["device"]["id"].as_str().unwrap().to_owned(),
    )
}

/// A machine's link that has said hello and read its welcome.
pub async fn linked(app: &Application, token: &str) -> Socket {
    // Ready to run what the tests start: Core picks only a machine with the agent ready.
    let agents = serde_json::json!([{ "id": "claude", "name": "Claude Code", "ready": true }, { "id": "codex", "name": "Codex", "ready": true }]);
    linked_with(app, token, agents).await
}

/// A machine's link that reports `agents`, has said hello and read its welcome.
pub async fn linked_with(app: &Application, token: &str, agents: Value) -> Socket {
    link(app, token, agents, Some(true)).await
}

/// A link from a machine that can't take a new GitHub token while a session runs.
pub async fn linked_old(app: &Application, token: &str) -> Socket {
    let agents = serde_json::json!([{ "id": "codex", "name": "Codex", "ready": true }]);
    link(app, token, agents, None).await
}

async fn link(app: &Application, token: &str, agents: Value, renews: Option<bool>) -> Socket {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = format!("ws://{}/api/runner/link", listener.local_addr().unwrap());
    let router = app.clone().into_router();
    laravel::task::spawn(async move { axum::serve(listener, router).await.unwrap() });
    let mut request = address.into_client_request().unwrap();
    request
        .headers_mut()
        .insert("authorization", format!("Bearer {token}").parse().unwrap());
    let mut socket = tokio_tungstenite::connect_async(request).await.unwrap().0;
    let hello = Up::Hello {
        version: "1".into(),
        platform: "linux-x64".into(),
        agents: serde_json::from_value(agents).unwrap(),
        sessions: vec![],
        slots: None,
        memory_mb: None,
        tools: None,
        renews_github: renews,
        terminals: vec![],
        api: None,
        update: None,
    };
    up(&mut socket, serde_json::to_value(hello).unwrap()).await;
    assert!(matches!(next(&mut socket).await, Down::Welcome { .. }));
    socket
}

/// The next frame that isn't a ping.
pub async fn next(socket: &mut Socket) -> Down {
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

pub async fn up(socket: &mut Socket, frame: Value) {
    socket.send(Message::text(frame.to_string())).await.unwrap();
}

/// A project on one repo.
pub async fn project(app: &Application, token: &str) -> String {
    let repos = json!([{ "url": "https://github.com/example/demo.git", "name": "demo", "default_branch": "main" }]);
    let project = app
        .post("/api/projects")
        .token(token)
        .json(json!({ "name": "demo", "repos": repos }))
        .await;
    project.json()["id"].as_str().unwrap().to_owned()
}

/// Adds a claude account labelled `label`; returns its id.
pub async fn account(app: &Application, token: &str, label: &str) -> String {
    let body = json!({ "agent": "claude", "label": label, "kind": "subscription", "env": { "CLAUDE_CODE_OAUTH_TOKEN": format!("token-{label}") } });
    let added = app.post("/api/logins").token(token).json(body).await;
    added.json()["id"].as_str().unwrap().to_owned()
}

/// Starts a claude session (with `extra` in its body) and reads its start; returns its id.
pub async fn start(app: &Application, machine: &mut Socket, token: &str, extra: Value) -> String {
    let mut body = json!({ "project_id": project(app, token).await, "agent": "claude", "prompt": "Fix login" });
    body.as_object_mut()
        .unwrap()
        .extend(extra.as_object().unwrap().clone());
    let created = app.post("/api/sessions").token(token).json(body).await;
    created.assert_created();
    assert!(matches!(next(machine).await, Down::SessionStart(_)));
    created.json()["id"].as_str().unwrap().to_owned()
}

/// A piece of the agent's message, as a session row.
pub fn chunk(text: &str) -> Value {
    json!({ "kind": "acp", "data": { "sessionUpdate": "agent_message_chunk", "content": { "type": "text", "text": text } } })
}

/// A prompt, as a session row.
pub fn typed(text: &str) -> Value {
    json!({ "kind": "user", "data": { "text": text } })
}

/// The end of a turn, as a session row.
pub fn turn_end() -> Value {
    json!({ "kind": "turn_end", "data": { "stop_reason": "end_turn" } })
}

/// Streams `rows` as the session's next rows, from `first`, and reads Core's ack.
pub async fn said(machine: &mut Socket, session: &str, first: u64, rows: &[Value]) {
    let events: Vec<Value> = (rows.iter().zip(first..))
        .map(|(row, seq)| json!({ "seq": seq, "at": laravel::now().timestamp(), "kind": row["kind"], "data": row["data"] }))
        .collect();
    up(
        machine,
        json!({ "t": "session.events", "session_id": session, "events": events }),
    )
    .await;
    assert!(matches!(next(machine).await, Down::Ack(_)));
}

/// Lets `kind` act: 59 checked decisions the person agreed with, then the level. No spot checks
/// after it, so what the kind decides happens at once.
pub async fn acting(app: &Application, token: &str, kind: &str) {
    acting_on(app, token, kind, 59).await;
}

/// [`acting`], on `checks` checked decisions: as few as the person's target lets a kind act on.
pub async fn acting_on(app: &Application, token: &str, kind: &str, checks: u32) {
    use app::models::{Ask, Decision, Level};
    for count in 0..checks {
        laravel::model::create!(Decision {
            // Sorts before real ids, so the newest decision is still a real one.
            id: format!("dec_00_{kind}_{count}"),
            kind,
            subject: None::<String>,
            level: Level::Suggest,
            decider: "rules",
            rules: app::decisions::kind(kind).unwrap().rules,
            facts: json!({}),
            candidates: laravel::db::Json(vec![]),
            chosen: Some("a".to_owned()),
            pick: Some("a".to_owned()),
            blocked: None::<String>,
            expected: None::<String>,
            agrees: None::<bool>,
            asked: Some(Ask::Blind),
            open: false,
            correct: Some(true),
        })
        .await
        .unwrap();
    }
    let act = json!({ "level": "act" });
    let set = app.patch(format!("/api/decision-kinds/{kind}"));
    set.token(token).json(act).await.assert_ok();
    laravel::lottery::Lottery::always_lose();
}
