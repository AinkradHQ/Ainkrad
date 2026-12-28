//! Requests a session's machine answers: a branch name and a pull request, against a linked fake
//! machine and faked GitHub, and the file changes refused while the agent works.
#![allow(clippy::unwrap_used)]

use std::time::Duration;

use ainkrad_protocol::link::{Down, Up};
use futures_util::{SinkExt, StreamExt};
use laravel::http::client;
use laravel::testing::prelude::*;
use serde_json::Value;
use tokio::time::timeout;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;

type Socket =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

async fn paired(app: &Application, kind: app::models::Kind) -> (String, String) {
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
async fn linked(app: &Application, token: &str) -> Socket {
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
        // Ready to run what the tests start: Core picks only a machine with the agent ready.
        agents: serde_json::from_value(serde_json::json!([{ "id": "claude", "name": "Claude Code", "ready": true }, { "id": "codex", "name": "Codex", "ready": true }])).unwrap(),
        sessions: vec![],
        slots: None,
        memory_mb: None,
        terminals: vec![],
        api: None,
        update: None,
    };
    up(&mut socket, serde_json::to_value(hello).unwrap()).await;
    assert!(matches!(next(&mut socket).await, Down::Welcome { .. }));
    socket
}

/// The next frame that isn't a ping.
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

/// Waits for GitHub's login to finish in the background.
async fn logged_in(app: &Application, token: &str) {
    for _ in 0..100 {
        let events = app.get("/api/events").token(token).await.json();
        if events
            .as_array()
            .is_some_and(|all| all.iter().any(|e| e["kind"] == "github.logged_in"))
        {
            return;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("never logged in to GitHub");
}

async fn set_state(id: &str, state: &str) {
    laravel::db::table("sessions")
        .filter(laravel::db::col("id").eq(id))
        .update(laravel::db::values! { "state": state })
        .await
        .unwrap();
}

#[laravel::test]
async fn a_branch_is_named_and_its_pull_request_opened_through_the_machine(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let body = json!({ "name": "demo", "repo_url": "https://github.com/example/demo.git", "default_branch": "main" });
    let project = app
        .post("/api/projects")
        .token(&token)
        .json(body)
        .await
        .json()["id"]
        .clone();
    let _http = client::fake()
        .with("github.com/login/device/code", json!({ "device_code": "dc-1", "user_code": "ABCD-1234", "verification_uri": "https://github.com/login/device", "expires_in": 900, "interval": 0 }))
        .with("github.com/login/oauth/access_token", json!({ "access_token": "gho_test_token", "scope": "repo" }))
        .with("api.github.com/user", json!({ "login": "octo-tester" }))
        .with("api.github.com/repos/example/demo/pulls", json!({ "html_url": "https://github.com/example/demo/pull/1" }))
        .prevent_stray_requests();
    app.post("/api/github/login")
        .token(&token)
        .await
        .assert_ok();
    logged_in(&app, &token).await;

    let mut machine = linked(&app, &runner_token).await;
    let body = json!({ "project_id": project, "agent": "claude", "prompt": "Fix login", "runner_id": runner });
    let created = app.post("/api/sessions").token(&token).json(body).await;
    let id = created.json()["id"].as_str().unwrap().to_owned();
    assert!(matches!(next(&mut machine).await, Down::SessionStart(_)));
    set_state(&id, "waiting").await;

    // The machine names what went wrong; Core says it in a sentence.
    let (named, ()) = tokio::join!(
        app.post(format!("/api/sessions/{id}/branch"))
            .token(&token)
            .json(json!({ "name": "fix/login" })),
        async {
            let Down::SessionBranch { req, from, .. } = next(&mut machine).await else {
                panic!("no branch request")
            };
            assert_eq!(from, None);
            let reply = json!({ "t": "reply", "req": req, "ok": false, "error": "taken", "code": "branch_exists" });
            up(&mut machine, reply).await;
        }
    );
    named
        .assert_status(409)
        .assert_see("A branch with that name already exists. Pick another.");

    let (opened, ()) = tokio::join!(
        app.post(format!("/api/sessions/{id}/pr"))
            .token(&token)
            .json(json!({ "branch": "fix/login" })),
        async {
            let Down::SessionPush { req, github, .. } = next(&mut machine).await else {
                panic!("no push request")
            };
            // The push carries its own token: an ended session's may be gone from the machine.
            assert_eq!(github.unwrap().token, "gho_test_token");
            let data = json!({ "branch": "fix/login", "subject": "fix: login",
                "branches": { "current": "fix/login", "names": ["fix/login"] } });
            up(
                &mut machine,
                json!({ "t": "reply", "req": req, "ok": true, "data": data }),
            )
            .await;
        }
    );
    opened.assert_ok().assert_json(json!({
        "branch": "fix/login",
        "branches": [{ "name": "fix/login", "pr_url": "https://github.com/example/demo/pull/1" }],
    }));

    // While the agent works, nothing changes its files from outside.
    set_state(&id, "working").await;
    for (path, body) in [
        ("revert", json!({ "patch": "@@ -1 +1 @@" })),
        ("pr", json!({})),
        ("branch", json!({ "name": "fix/other" })),
    ] {
        app.post(format!("/api/sessions/{id}/{path}"))
            .token(&token)
            .json(body)
            .await
            .assert_status(409);
    }
}
