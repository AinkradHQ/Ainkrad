//! Sessions across repos (M2 E3-5 P3): a start carries every repo of the project and its focus,
//! branches keep their repo, and a change in a session across repos names its repo. Against a
//! linked fake machine and faked GitHub.
#![allow(clippy::unwrap_used)]

use std::time::Duration;

use ainkrad_protocol::link::{Down, StartRepo, Up};
use futures_util::{SinkExt, StreamExt};
use laravel::http::client;
use laravel::testing::prelude::*;
use serde_json::Value;
use tokio::time::timeout;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;

type Socket =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

const API: &str = "https://github.com/example/lanterna-api.git";
const WEB: &str = "https://github.com/example/lanterna-web.git";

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

/// A project on lanterna-api (`api`, from main) and lanterna-web (`web`, from dev).
async fn two_repos(app: &Application, token: &str) -> String {
    let repos = json!([{ "url": API, "name": "api", "default_branch": "main" },
        { "url": WEB, "name": "web", "default_branch": "dev" }]);
    let project = app
        .post("/api/projects")
        .token(token)
        .json(json!({ "name": "lanterna", "repos": repos }))
        .await;
    project.json()["id"].as_str().unwrap().to_owned()
}

/// Starts a session and reads its start; it is left waiting, so its files may change.
async fn start(
    app: &Application,
    machine: &mut Socket,
    token: &str,
    body: Value,
) -> (String, Box<ainkrad_protocol::link::SessionStart>) {
    let created = app.post("/api/sessions").token(token).json(body).await;
    created.assert_created();
    let id = created.json()["id"].as_str().unwrap().to_owned();
    let Down::SessionStart(start) = next(machine).await else {
        panic!("not a start")
    };
    set_state(&id, "waiting").await;
    (id, start)
}

#[laravel::test]
async fn a_session_starts_on_every_repo_with_its_focus(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let project = two_repos(&app, &token).await;
    let mut machine = linked(&app, &runner_token).await;

    let body = json!({ "project_id": project, "agent": "claude", "prompt": "Fix login", "runner_id": runner, "focus": { "repo": "web", "branch": "dev", "pr": 7 } });
    let (_, start) = self::start(&app, &mut machine, &token, body).await;
    let repo = |name: &str, url: &str, base: &str| StartRepo {
        name: name.into(),
        url: url.into(),
        base: Some(base.into()),
        start: None,
    };
    assert_eq!(
        start.repos,
        [repo("api", API, "main"), repo("web", WEB, "dev")]
    );
    assert_eq!(start.focus.as_deref(), Some("web"));
    // A machine from before repos still gets the first.
    assert_eq!(start.repo_url.as_deref(), Some(API));

    // A branch other than the repo's default one: its folder starts on it, and the branch is the
    // session's own from the first moment. While that session lives, the next one asked onto the
    // branch starts as every session does.
    let on = json!({ "project_id": project, "agent": "claude", "prompt": "Go on", "runner_id": runner, "focus": { "repo": "web", "branch": "feat/cache", "pr": 7 } });
    let (id, start) = self::start(&app, &mut machine, &token, on.clone()).await;
    assert_eq!(
        start.repos[1],
        StartRepo {
            start: Some("feat/cache".into()),
            ..repo("web", WEB, "dev")
        }
    );
    assert_eq!((start.repos[0].start.as_ref(), start.branch), (None, None));
    let session = app.get(format!("/api/sessions/{id}")).token(&token).await;
    assert_eq!(
        session.json()["branches"],
        json!([{ "repo": "web", "name": "feat/cache" }])
    );
    let (_, start) = self::start(&app, &mut machine, &token, on).await;
    assert_eq!(start.repos[1], repo("web", WEB, "dev"));

    for (body, field, message) in [
        (
            json!({ "focus": { "repo": "docs" } }),
            "focus.repo",
            "Pick one of the project's repos.",
        ),
        (
            json!({ "focus": {} }),
            "focus.repo",
            "The focus.repo field is required.",
        ),
    ] {
        let mut body = body;
        body["project_id"] = json!(project);
        body["agent"] = json!("claude");
        body["prompt"] = json!("Hi");
        app.post("/api/sessions")
            .token(&token)
            .json(body)
            .await
            .assert_unprocessable()
            .assert_json(json!({ "error": { "fields": { field: [message] } } }));
    }
    app.post("/api/sessions")
        .token(&token)
        .json(json!({ "project_id": project, "agent": "claude", "prompt": "Hi", "branch": "fix/a" }))
        .await
        .assert_unprocessable()
        .assert_json(json!({ "error": { "message": "A session across repos makes its own branches. Leave out the branch." } }));
}

#[laravel::test]
async fn branches_keep_their_repo_and_a_pull_request_opens_on_its_own(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let project = two_repos(&app, &token).await;
    let _http = client::fake()
        .with("github.com/login/device/code", json!({ "device_code": "dc-1", "user_code": "ABCD-1234", "verification_uri": "https://github.com/login/device", "expires_in": 900, "interval": 0 }))
        .with("github.com/login/oauth/access_token", json!({ "access_token": "gho_test_token", "scope": "repo" }))
        .with("api.github.com/user", json!({ "login": "octo-tester" }))
        // Only lanterna-web answers: a pull request opened on lanterna-api fails the test.
        .with("api.github.com/repos/example/lanterna-web/pulls", json!({ "html_url": "https://github.com/example/lanterna-web/pull/3" }))
        .prevent_stray_requests();
    app.post("/api/github/login")
        .token(&token)
        .await
        .assert_ok();
    logged_in(&app, &token).await;
    let mut machine = linked(&app, &runner_token).await;
    let body = json!({ "project_id": project, "agent": "claude", "prompt": "Fix login", "runner_id": runner, "focus": { "repo": "web" } });
    let (id, _) = start(&app, &mut machine, &token, body).await;

    // The machine reports each repo's branches in one row.
    let row = json!({ "seq": 1, "at": "2026-12-04T14:24:51Z", "kind": "branches", "data": { "names": [], "repos": [
        { "repo": "api", "current": "feat/x", "names": ["feat/x"] },
        { "repo": "web", "current": "feat/y", "names": ["feat/y"] } ] } });
    up(
        &mut machine,
        json!({ "t": "session.events", "session_id": id, "events": [row] }),
    )
    .await;
    assert!(matches!(next(&mut machine).await, Down::Ack(_)));
    let shown = app.get(format!("/api/sessions/{id}")).token(&token).await;
    shown.assert_json(json!({
        "branch": "feat/y",
        "branches": [{ "repo": "api", "name": "feat/x" }, { "repo": "web", "name": "feat/y" }],
    }));

    // Across repos, a change must name its repo, and one the session has.
    for (path, body) in [
        ("pr", json!({})),
        ("branch", json!({ "name": "fix/z" })),
        ("revert", json!({ "patch": "@@ -1 +1 @@" })),
    ] {
        app.post(format!("/api/sessions/{id}/{path}"))
            .token(&token)
            .json(body)
            .await
            .assert_unprocessable()
            .assert_json(json!({ "error": { "message": "Pick which of the session's repos this is for.", "fields": { "repo": ["Pick which of the session's repos this is for."] } } }));
    }
    app.post(format!("/api/sessions/{id}/pr"))
        .token(&token)
        .json(json!({ "repo": "docs" }))
        .await
        .assert_unprocessable()
        .assert_json(json!({ "error": { "message": "This AI Session has no such repo." } }));

    // A rename goes to that repo's worktree, from the branch checked out there.
    let (named, ()) = tokio::join!(
        app.post(format!("/api/sessions/{id}/branch"))
            .token(&token)
            .json(json!({ "repo": "api", "name": "feat/api" })),
        async {
            let Down::SessionBranch {
                req, from, repo, ..
            } = next(&mut machine).await
            else {
                panic!("no branch request")
            };
            assert_eq!(
                (from.as_deref(), repo.as_deref()),
                (Some("feat/x"), Some("api"))
            );
            let data = json!({ "repos": [
                { "repo": "api", "current": "feat/api", "names": ["feat/api"] },
                { "repo": "web", "current": "feat/y", "names": ["feat/y"] } ] });
            up(
                &mut machine,
                json!({ "t": "reply", "req": req, "ok": true, "data": data }),
            )
            .await;
        }
    );
    named.assert_ok().assert_json(json!({
        "branches": [{ "repo": "web", "name": "feat/y" }, { "repo": "api", "name": "feat/api" }],
    }));

    let (opened, ()) = tokio::join!(
        app.post(format!("/api/sessions/{id}/pr"))
            .token(&token)
            .json(json!({ "repo": "web" })),
        async {
            let Down::SessionPush { req, repo, .. } = next(&mut machine).await else {
                panic!("no push request")
            };
            assert_eq!(repo.as_deref(), Some("web"));
            let data = json!({ "branch": "feat/y", "subject": "feat: y" });
            up(
                &mut machine,
                json!({ "t": "reply", "req": req, "ok": true, "data": data }),
            )
            .await;
        }
    );
    opened.assert_ok().assert_json(json!({
        "branches": [
            { "repo": "web", "name": "feat/y", "pr_url": "https://github.com/example/lanterna-web/pull/3" },
            { "repo": "api", "name": "feat/api" },
        ],
    }));
    // The project's timeline hears of the new pull request, with its repo and number.
    let events = app.get("/api/events").token(&token).await.json();
    let opened: Vec<_> = (events.as_array().unwrap().iter())
        .filter(|e| e["kind"] == "session.pr_opened")
        .map(|e| e["data"].clone())
        .collect();
    assert_eq!(
        opened,
        [
            json!({ "repo": "web", "number": 3, "url": "https://github.com/example/lanterna-web/pull/3" })
        ]
    );
}

#[laravel::test]
async fn a_single_repo_session_names_no_repo_to_its_machine(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let body = json!({ "name": "demo", "repo_url": API, "default_branch": "main" });
    let project = app.post("/api/projects").token(&token).json(body).await;
    let project = project.json()["id"].as_str().unwrap().to_owned();
    let mut machine = linked(&app, &runner_token).await;
    let body =
        json!({ "project_id": project, "agent": "claude", "prompt": "Fix", "runner_id": runner });
    let (id, start) = start(&app, &mut machine, &token, body).await;
    assert_eq!((start.repos.len(), start.focus), (1, None));

    // Its repo may be named or not; the machine hears neither.
    for repo in [None, Some("lanterna-api")] {
        let (named, ()) = tokio::join!(
            app.post(format!("/api/sessions/{id}/branch"))
                .token(&token)
                .json(json!({ "repo": repo, "name": "fix/a" })),
            async {
                let Down::SessionBranch { req, repo, .. } = next(&mut machine).await else {
                    panic!("no branch request")
                };
                assert_eq!(repo, None);
                let data = json!({ "current": "fix/a", "names": ["fix/a"] });
                up(
                    &mut machine,
                    json!({ "t": "reply", "req": req, "ok": true, "data": data }),
                )
                .await;
            }
        );
        named.assert_ok().assert_json(json!({
            "branch": "fix/a",
            "branches": [{ "repo": "lanterna-api", "name": "fix/a" }],
        }));
    }
}

#[laravel::test]
async fn sessions_from_before_repos_get_their_projects_first(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (_, runner) = paired(&app, app::models::Kind::Runner).await;
    let body = json!({ "name": "demo", "repo_url": API, "default_branch": "main" });
    let project = app.post("/api/projects").token(&token).json(body).await;
    let project = project.json()["id"].as_str().unwrap().to_owned();
    let body =
        json!({ "project_id": project, "agent": "claude", "prompt": "Fix", "runner_id": runner });
    let id = app
        .post("/api/sessions")
        .token(&token)
        .json(body)
        .await
        .json()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    // As sessions were stored before repos: no repos, branches without one.
    let old =
        json!([{ "name": "fix/a", "pr_url": "https://github.com/example/lanterna-api/pull/1" },
        { "name": "fix/b" }])
        .to_string();
    laravel::db::query!(
        "UPDATE sessions SET repos = '[]'::jsonb, branches = CAST({old} AS jsonb) WHERE id = {id}"
    )
    .statement()
    .await
    .unwrap();

    app::sessions::backfill_repos().await.unwrap();
    app::sessions::backfill_repos().await.unwrap();

    app.get(format!("/api/sessions/{id}"))
        .token(&token)
        .await
        .assert_json(json!({ "branches": [
            { "repo": "lanterna-api", "name": "fix/a", "pr_url": "https://github.com/example/lanterna-api/pull/1" },
            { "repo": "lanterna-api", "name": "fix/b" },
        ] }));
    let session = app::models::Session::find(&id).await.unwrap().unwrap();
    assert_eq!(
        (session.repos.0.len(), session.repos.0[0].url.as_str()),
        (1, API)
    );
}

#[laravel::test]
async fn a_branch_a_live_session_of_another_project_has_is_not_gone_on_with(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let mut starts = vec![];
    for _ in 0..2 {
        let project = two_repos(&app, &token).await;
        let body = json!({ "project_id": project, "agent": "claude", "prompt": "Go on", "runner_id": runner, "focus": { "repo": "web", "branch": "feat/cache" } });
        let (_, start) = self::start(&app, &mut machine, &token, body).await;
        starts.push(start.repos[1].start.clone());
    }
    assert_eq!(starts, [Some("feat/cache".to_owned()), None]);
}

#[laravel::test]
async fn a_pull_request_of_a_branch_two_repos_share_needs_its_repo(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let project = two_repos(&app, &token).await;
    let mut machine = linked(&app, &runner_token).await;
    let body =
        json!({ "project_id": project, "agent": "claude", "prompt": "Fix", "runner_id": runner });
    let (id, _) = self::start(&app, &mut machine, &token, body).await;
    let mut session = app::models::Session::find(&id).await.unwrap().unwrap();
    let branches = ["api", "web"].map(|repo| ainkrad_protocol::api::SessionBranch {
        repo: Some(repo.into()),
        name: "fix/login".into(),
        pr_url: Some(format!("https://github.com/example/lanterna-{repo}/pull/1")),
        base: None,
        checks: None,
    });
    laravel::model::update!(session {
        branches: laravel::db::Json(branches.to_vec())
    })
    .await
    .unwrap();

    let pr = format!("/api/sessions/{id}/pr");
    app.get(format!("{pr}?branch=fix/login"))
        .token(&token)
        .await
        .assert_unprocessable()
        .assert_see("Say which repo.");
    // Named, the pull request is found; with no GitHub login it goes no further.
    app.get(format!("{pr}?repo=web&branch=fix/login"))
        .token(&token)
        .await
        .assert_status(409)
        .assert_see("Log in to GitHub first.");

    // A deleted session has no pull request to read or edit.
    set_state(&id, "ended").await;
    app.delete(format!("/api/sessions/{id}"))
        .token(&token)
        .await;
    app.get(&pr).token(&token).await.assert_not_found();
    app.patch(&pr)
        .token(&token)
        .json(json!({ "title": "x" }))
        .await
        .assert_not_found();
}
