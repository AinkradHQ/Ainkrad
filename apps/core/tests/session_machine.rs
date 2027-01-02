//! Requests a session's machine answers: a branch name and a pull request, against a linked fake
//! machine and faked GitHub, and the file changes refused while the agent works.
#![allow(clippy::unwrap_used)]

use std::time::Duration;

use ainkrad_protocol::link::{Down, Up};
use futures_util::{SinkExt, StreamExt};
use laravel::http::client;
use laravel::testing::prelude::*;
use laravel::time::ToSpan;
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

/// A project on GitHub, a login, and a session waiting on a linked machine: its app token, the
/// machine's socket and the session's id. The caller fakes GitHub's login first.
async fn waiting_session(app: &Application) -> (String, Socket, String) {
    let (token, _) = paired(app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(app, app::models::Kind::Runner).await;
    let body = json!({ "name": "demo", "repo_url": "https://github.com/example/demo.git", "default_branch": "main" });
    let project = app
        .post("/api/projects")
        .token(&token)
        .json(body)
        .await
        .json()["id"]
        .clone();
    app.post("/api/github/login")
        .token(&token)
        .await
        .assert_ok();
    logged_in(app, &token).await;
    let mut machine = linked(app, &runner_token).await;
    let body = json!({ "project_id": project, "agent": "claude", "prompt": "Fix login", "runner_id": runner });
    let created = app.post("/api/sessions").token(&token).json(body).await;
    let id = created.json()["id"].as_str().unwrap().to_owned();
    assert!(matches!(next(&mut machine).await, Down::SessionStart(_)));
    set_state(&id, "waiting").await;
    (token, machine, id)
}

/// The machine's side of a pull request: it pushes `fix/login` and says so.
async fn pushes(machine: &mut Socket, branches: Value) -> Option<String> {
    let Down::SessionPush { req, github, .. } = next(machine).await else {
        panic!("no push request")
    };
    let data = json!({ "branch": "fix/login", "subject": "fix: login", "branches": branches });
    up(
        machine,
        json!({ "t": "reply", "req": req, "ok": true, "data": data }),
    )
    .await;
    github.map(|github| github.token)
}

#[laravel::test]
async fn a_branch_is_named_and_its_pull_request_opened_through_the_machine(app: Application) {
    let http = client::fake()
        .with("github.com/login/device/code", json!({ "device_code": "dc-1", "user_code": "ABCD-1234", "verification_uri": "https://github.com/login/device", "expires_in": 900, "interval": 0 }))
        .with("github.com/login/oauth/access_token", json!({ "access_token": "gho_test_token", "scope": "repo" }))
        .with("api.github.com/user", json!({ "login": "octo-tester" }))
        .with("api.github.com/repos/example/demo/pulls", json!({ "html_url": "https://github.com/example/demo/pull/1" }))
        .prevent_stray_requests();
    let (token, mut machine, id) = waiting_session(&app).await;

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

    // The agent cut its branch from `release/2`, not from `main` where the session started.
    let branches = json!({ "current": "fix/login", "names": ["fix/login"],
        "bases": { "fix/login": "release/2" } });
    let (opened, pushed_with) = tokio::join!(
        app.post(format!("/api/sessions/{id}/pr"))
            .token(&token)
            .json(
                json!({ "branch": "fix/login", "title": "Fix the login redirect", "draft": true })
            ),
        pushes(&mut machine, branches)
    );
    // The push carries its own token: an ended session's may be gone from the machine.
    assert_eq!(pushed_with.as_deref(), Some("gho_test_token"));
    opened.assert_ok().assert_json(json!({
        "branch": "fix/login",
        "branches": [{ "name": "fix/login", "base": "release/2",
            "pr_url": "https://github.com/example/demo/pull/1" }],
    }));
    // So the pull request is against that branch: against `main` it would hold both. The title
    // is the person's, and the description they left out is Core's.
    http.assert_sent(|request| {
        let sent = request.data();
        request.url().ends_with("/repos/example/demo/pulls")
            && sent["base"] == "release/2"
            && sent["title"] == "Fix the login redirect"
            && sent["draft"] == true
            && sent["body"].as_str().is_some_and(|body| !body.is_empty())
    });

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

#[laravel::test]
async fn a_branch_with_nothing_new_says_so_instead_of_try_again(app: Application) {
    let nothing = json!({ "message": "Validation Failed",
        "errors": [{ "message": "No commits between main and fix/login" }] });
    let _http = client::fake()
        .with("github.com/login/device/code", json!({ "device_code": "dc-1", "user_code": "ABCD-1234", "verification_uri": "https://github.com/login/device", "expires_in": 900, "interval": 0 }))
        .with("github.com/login/oauth/access_token", json!({ "access_token": "gho_test_token", "scope": "repo" }))
        .with("api.github.com/user", json!({ "login": "octo-tester" }))
        // Opening it is refused, and the look for one already open finds none.
        .with("api.github.com/repos/example/demo/pulls*", move |request: &client::Request| {
            match request.method().as_str() {
                "POST" => client::response().status(422).json(nothing.clone()),
                _ => client::response().json(json!([])),
            }
        })
        .prevent_stray_requests();
    let (token, mut machine, id) = waiting_session(&app).await;
    let branches = json!({ "current": "fix/login", "names": ["fix/login"] });
    let (opened, _) = tokio::join!(
        app.post(format!("/api/sessions/{id}/pr"))
            .token(&token)
            .json(json!({ "branch": "fix/login" })),
        pushes(&mut machine, branches)
    );
    opened
        .assert_status(409)
        .assert_see("`fix/login` has nothing new for `main`");
}

#[laravel::test]
async fn an_open_pull_request_is_read_edited_and_made_ready(app: Application) {
    let on_github = |title: &str, draft: bool| {
        json!({ "number": 1, "html_url": "https://github.com/example/demo/pull/1", "node_id": "PR_1",
            "title": title, "body": null, "draft": draft })
    };
    let http = client::fake()
        .with("github.com/login/device/code", json!({ "device_code": "dc-1", "user_code": "ABCD-1234", "verification_uri": "https://github.com/login/device", "expires_in": 900, "interval": 0 }))
        .with("github.com/login/oauth/access_token", json!({ "access_token": "gho_test_token", "scope": "repo" }))
        .with("api.github.com/user", json!({ "login": "octo-tester" }))
        .with("api.github.com/repos/example/demo/pulls", json!({ "html_url": "https://github.com/example/demo/pull/1" }))
        .with("api.github.com/repos/example/demo/pulls/1", move |request: &client::Request| {
            match request.method().as_str() {
                "PATCH" => client::response().json(on_github("Fix the login redirect", true)),
                _ => client::response().json(on_github("fix: login", true)),
            }
        })
        .with("api.github.com/graphql", json!({ "data": { "markPullRequestReadyForReview": { "pullRequest": { "isDraft": false } } } }))
        .prevent_stray_requests();
    let (token, mut machine, id) = waiting_session(&app).await;
    let pr = format!("/api/sessions/{id}/pr");

    // Nothing is open yet.
    app.get(&pr).token(&token).await.assert_status(409);
    let branches = json!({ "current": "fix/login", "names": ["fix/login"] });
    let (opened, _) = tokio::join!(
        app.post(&pr).token(&token).json(json!({ "draft": true })),
        pushes(&mut machine, branches)
    );
    opened.assert_ok();

    // Its words as GitHub has them; a description GitHub has none of reads as empty.
    app.get(&pr)
        .token(&token)
        .await
        .assert_ok()
        .assert_json(json!({ "number": 1, "title": "fix: login", "body": "", "draft": true }));
    // A new title alone leaves the description alone, and ready takes it out of draft.
    app.patch(&pr)
        .token(&token)
        .json(json!({ "title": "Fix the login redirect", "ready": true }))
        .await
        .assert_ok()
        .assert_json(json!({ "title": "Fix the login redirect", "draft": false }));
    http.assert_sent(|request| {
        request.method().as_str() == "PATCH"
            && request.data() == json!({ "title": "Fix the login redirect" })
    });
    http.assert_sent(|request| {
        request.url().ends_with("/graphql") && request.data()["variables"]["id"] == "PR_1"
    });
    app.patch(&pr)
        .token(&token)
        .json(json!({ "branch": "fix/other", "title": "x" }))
        .await
        .assert_status(409);

    // The project page drops its cached facts once the words changed.
    let facts = app::project_facts::cache_key("example", "demo");
    laravel::cache::put(&facts, "old", 10.minutes())
        .await
        .unwrap();
    app.patch(&pr)
        .token(&token)
        .json(json!({ "title": "Fix the login redirect" }))
        .await
        .assert_ok();
    assert_eq!(laravel::cache::get::<String>(&facts).await.unwrap(), None);
}

/// Opens the pull request of a session whose project opens drafts, with `asked` as the request,
/// and checks whether it was opened as one.
async fn opens_as(app: Application, asked: serde_json::Value, draft: bool) {
    let http = client::fake()
        .with("github.com/login/device/code", json!({ "device_code": "dc-1", "user_code": "ABCD-1234", "verification_uri": "https://github.com/login/device", "expires_in": 900, "interval": 0 }))
        .with("github.com/login/oauth/access_token", json!({ "access_token": "gho_test_token", "scope": "repo" }))
        .with("api.github.com/user", json!({ "login": "octo-tester" }))
        .with("api.github.com/repos/example/demo/pulls", json!({ "html_url": "https://github.com/example/demo/pull/1" }))
        .prevent_stray_requests();
    let (token, mut machine, id) = waiting_session(&app).await;
    let session = app.get(format!("/api/sessions/{id}")).token(&token).await;
    let project = session.json()["project_id"].as_str().unwrap().to_owned();
    app.patch(format!("/api/projects/{project}"))
        .token(&token)
        .json(json!({ "pr_draft": true }))
        .await
        .assert_ok();
    let (opened, _) = tokio::join!(
        app.post(format!("/api/sessions/{id}/pr"))
            .token(&token)
            .json(asked),
        pushes(
            &mut machine,
            json!({ "current": "fix/login", "names": ["fix/login"] })
        )
    );
    opened.assert_ok();
    http.assert_sent(|request| {
        request.url().ends_with("/repos/example/demo/pulls") && request.data()["draft"] == draft
    });
}

#[laravel::test]
async fn a_pull_request_that_says_nothing_of_drafts_follows_its_project(app: Application) {
    opens_as(app, json!({ "branch": "fix/login" }), true).await;
}

#[laravel::test]
async fn a_pull_request_that_says_no_draft_wins_over_its_project(app: Application) {
    opens_as(app, json!({ "branch": "fix/login", "draft": false }), false).await;
}

#[laravel::test]
async fn what_github_refuses_of_a_pull_request_is_said(app: Application) {
    let _http = client::fake()
        .with("github.com/login/device/code", json!({ "device_code": "dc-1", "user_code": "ABCD-1234", "verification_uri": "https://github.com/login/device", "expires_in": 900, "interval": 0 }))
        .with("github.com/login/oauth/access_token", json!({ "access_token": "gho_test_token", "scope": "repo" }))
        .with("api.github.com/user", json!({ "login": "octo-tester" }))
        .with("api.github.com/repos/example/demo/pulls", json!({ "html_url": "https://github.com/example/demo/pull/1" }))
        .with("api.github.com/repos/example/demo/pulls/1", move |request: &client::Request| {
            match request.method().as_str() {
                "PATCH" => client::response().json(json!({ "number": 1, "html_url": "https://github.com/example/demo/pull/1",
                    "node_id": "PR_1", "title": "x", "body": null, "draft": true })),
                _ => client::response().status(404),
            }
        })
        .with("api.github.com/graphql", json!({ "errors": [{ "message": "no" }] }));
    let (token, mut machine, id) = waiting_session(&app).await;
    let pr = format!("/api/sessions/{id}/pr");
    let branches = json!({ "current": "fix/login", "names": ["fix/login"] });
    let (opened, _) = tokio::join!(
        app.post(&pr).token(&token).json(json!({})),
        pushes(&mut machine, branches)
    );
    opened.assert_ok();

    app.get(&pr).token(&token).await.assert_not_found();
    app.patch(&pr)
        .token(&token)
        .json(json!({ "title": "x", "ready": true }))
        .await
        .assert_status(502)
        .assert_see("Your text was saved");
}

/// A heartbeat that arrives after the machine was revoked says nothing: `runner.online` would put
/// it back on every list.
#[laravel::test]
async fn a_revoked_machines_late_heartbeat_says_nothing(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let online = async || {
        let events = app.get("/api/events").token(&token).await.json();
        (events.as_array().unwrap().iter())
            .filter(|event| event["kind"] == "runner.online")
            .count()
    };
    let before = online().await;
    // Revoked with its link still up, as when the heartbeat was already on its way.
    laravel::db::table("devices")
        .filter(laravel::db::col("id").eq(&runner))
        .update(laravel::db::values! { "revoked_at": laravel::now() })
        .await
        .unwrap();
    let short = Up::Pong {
        free_memory_mb: Some(512),
        low_memory: Some(true),
    };
    up(&mut machine, serde_json::to_value(short).unwrap()).await;
    // Nothing answers a heartbeat, so it is given the time to be handled.
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(online().await, before);
}
