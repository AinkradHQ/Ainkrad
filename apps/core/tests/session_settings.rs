//! What Settings sets on a new session and its pull requests (M2 E3-7): tool kinds allowed
//! without asking, a branch prefix, and draft pull requests with reviewers. Against a linked fake
//! machine and faked GitHub.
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
        tools: None,
        renews_github: None,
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

/// A project on one repo, `example/demo` from main.
async fn project(app: &Application, token: &str) -> String {
    let repos = json!([{ "url": "https://github.com/example/demo.git", "name": "demo", "default_branch": "main" }]);
    let project = app
        .post("/api/projects")
        .token(token)
        .json(json!({ "name": "demo", "repos": repos }))
        .await;
    project.json()["id"].as_str().unwrap().to_owned()
}

/// Starts a session with `extra` in its body and reads its start.
async fn start(
    app: &Application,
    machine: &mut Socket,
    token: &str,
    extra: Value,
) -> (String, Box<ainkrad_protocol::link::SessionStart>) {
    let mut body = json!({ "project_id": project(app, token).await, "agent": "claude", "prompt": "Fix login" });
    body.as_object_mut()
        .unwrap()
        .extend(extra.as_object().unwrap().clone());
    let created = app.post("/api/sessions").token(token).json(body).await;
    created.assert_created();
    let id = created.json()["id"].as_str().unwrap().to_owned();
    let Down::SessionStart(start) = next(machine).await else {
        panic!("not a start")
    };
    (id, start)
}

fn ask(seq: u64, id: &str, kind: &str) -> Value {
    json!({ "seq": seq, "at": "2026-12-14T10:00:00Z", "kind": "ask", "data": { "ask_id": id,
        "tool_call": { "toolCallId": id, "title": "A tool", "kind": kind },
        "options": [{ "option_id": "yes", "name": "Allow", "kind": "allow_once" },
                    { "option_id": "always", "name": "Always", "kind": "allow_always" },
                    { "option_id": "no", "name": "Reject", "kind": "reject_once" }] } })
}

#[laravel::test]
async fn allowed_tool_kinds_are_answered_at_once_and_others_still_ask(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let (id, _) = start(
        &app,
        &mut machine,
        &token,
        json!({ "runner_id": runner, "allow": ["read", "edit"] }),
    )
    .await;

    // An edit is allowed: Core answers with the allow_once option, as a person would.
    up(
        &mut machine,
        json!({ "t": "session.events", "session_id": id, "events": [ask(1, "a1", "edit")] }),
    )
    .await;
    assert!(matches!(next(&mut machine).await, Down::Ack(_)));
    assert_eq!(
        next(&mut machine).await,
        Down::SessionAnswer {
            session_id: id.clone().into(),
            ask_id: "a1".into(),
            option_id: "yes".into(),
            rule: None,
        }
    );
    let shown = app
        .get(format!("/api/sessions/{id}"))
        .token(&token)
        .await
        .json();
    assert_eq!(
        (shown["state"].as_str(), &shown["pending_ask"]),
        (Some("working"), &Value::Null)
    );

    // A command isn't: it waits for a person.
    up(
        &mut machine,
        json!({ "t": "session.events", "session_id": id, "events": [ask(2, "a2", "execute")] }),
    )
    .await;
    assert!(matches!(next(&mut machine).await, Down::Ack(_)));
    let shown = app
        .get(format!("/api/sessions/{id}"))
        .token(&token)
        .await
        .json();
    assert_eq!(
        (
            shown["state"].as_str(),
            shown["pending_ask"]["ask_id"].as_str()
        ),
        (Some("asking"), Some("a2"))
    );

    // Only the three kinds are taken.
    app.post("/api/sessions")
        .token(&token)
        .json(json!({ "project_id": project(&app, &token).await, "agent": "claude", "prompt": "x", "allow": ["delete"] }))
        .await
        .assert_unprocessable();
}

#[laravel::test]
async fn the_branch_prefix_reaches_the_machine_trimmed_and_is_checked(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let (_, start) = start(
        &app,
        &mut machine,
        &token,
        json!({ "runner_id": runner, "branch_prefix": " ahmed/ " }),
    )
    .await;
    assert_eq!(start.branch_prefix.as_deref(), Some("ahmed/"));

    for bad in [
        "-x",
        "a b/",
        "a..b",
        ".x/",
        "x.lock/",
        "a~",
        &"p".repeat(41),
    ] {
        app.post("/api/sessions")
            .token(&token)
            .json(json!({ "project_id": project(&app, &token).await, "agent": "claude", "prompt": "x", "runner_id": runner, "branch_prefix": bad }))
            .await
            .assert_unprocessable();
    }
}

#[laravel::test]
async fn a_draft_pull_request_asks_for_reviews_and_opens_even_if_that_fails(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let http = client::fake()
        .with("github.com/login/device/code", json!({ "device_code": "dc-1", "user_code": "ABCD-1234", "verification_uri": "https://github.com/login/device", "expires_in": 900, "interval": 0 }))
        .with("github.com/login/oauth/access_token", json!({ "access_token": "gho_test_token", "scope": "repo" }))
        .with("api.github.com/user", json!({ "login": "octo-tester" }))
        .with("api.github.com/repos/example/demo/pulls/5/requested_reviewers", client::response().status(422).json(json!({ "message": "Reviews may only be requested from collaborators." })))
        .with("api.github.com/repos/example/demo/pulls", json!({ "number": 5, "html_url": "https://github.com/example/demo/pull/5" }))
        .prevent_stray_requests();
    app.post("/api/github/login")
        .token(&token)
        .await
        .assert_ok();
    logged_in(&app, &token).await;
    let mut machine = linked(&app, &runner_token).await;
    let (id, _) = start(&app, &mut machine, &token, json!({ "runner_id": runner })).await;
    set_state(&id, "waiting").await;

    app.post(format!("/api/sessions/{id}/pr"))
        .token(&token)
        .json(json!({ "reviewers": ["not a login"] }))
        .await
        .assert_unprocessable();

    let body = json!({ "draft": true, "reviewers": ["octocat", "example/web-team"] });
    let (opened, ()) = tokio::join!(
        app.post(format!("/api/sessions/{id}/pr"))
            .token(&token)
            .json(body),
        async {
            let Down::SessionPush { req, .. } = next(&mut machine).await else {
                panic!("no push request")
            };
            let data = json!({ "branch": "ahmed/fix/login", "subject": "fix: login" });
            up(
                &mut machine,
                json!({ "t": "reply", "req": req, "ok": true, "data": data }),
            )
            .await;
        }
    );
    opened.assert_ok().assert_json(json!({
        "branches": [{ "repo": "demo", "name": "ahmed/fix/login", "pr_url": "https://github.com/example/demo/pull/5" }],
    }));
    http.assert_sent(|request| {
        request.url().ends_with("/repos/example/demo/pulls")
            && request.data()["draft"] == true
            && request.data()["head"] == "ahmed/fix/login"
    });
    http.assert_sent(|request| {
        request.url().ends_with("/pulls/5/requested_reviewers")
            && request.data() == json!({ "reviewers": ["octocat"], "team_reviewers": ["web-team"] })
    });
    // GitHub refused it, and the pull request still came back above.
    let refused = (http.recorded().into_iter())
        .find(|(request, _)| request.url().ends_with("/requested_reviewers"))
        .map(|(_, response)| response.status());
    assert_eq!(refused.map(|status| status.as_u16()), Some(422));
}

#[laravel::test]
async fn two_answers_at_once_send_one(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let (id, _) = start(&app, &mut machine, &token, json!({ "runner_id": runner })).await;
    up(
        &mut machine,
        json!({ "t": "session.events", "session_id": id, "events": [ask(1, "a1", "execute")] }),
    )
    .await;
    assert!(matches!(next(&mut machine).await, Down::Ack(_)));

    let answer = || {
        app.post(format!("/api/sessions/{id}/answer"))
            .token(&token)
            .json(json!({ "ask_id": "a1", "option_id": "yes" }))
    };
    let (one, two) = tokio::join!(answer(), answer());
    let mut statuses = [one.status().as_u16(), two.status().as_u16()];
    statuses.sort_unstable();
    assert_eq!(statuses, [202, 409]);
    assert!(matches!(
        next(&mut machine).await,
        Down::SessionAnswer { .. }
    ));
    // Nothing else follows: a ping at most.
    let more = tokio::time::timeout(Duration::from_millis(300), next(&mut machine)).await;
    assert!(more.is_err(), "{more:?}");
}
