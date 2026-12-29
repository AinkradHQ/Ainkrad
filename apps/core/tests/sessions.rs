//! Sessions, first half (E2-6a): create, list, and `session.start` reaching the machine, at once
//! when it is linked and on its next hello when it isn't.
#![allow(clippy::unwrap_used)]

use std::time::Duration;

use ainkrad_protocol::link::{Down, Up};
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

/// A machine's link that has said hello and read its welcome.
async fn linked(core: &str, token: &str) -> Socket {
    let mut request = format!("{core}/api/runner/link")
        .into_client_request()
        .unwrap();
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
    socket
        .send(Message::text(serde_json::to_string(&hello).unwrap()))
        .await
        .unwrap();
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

async fn project(app: &Application, token: &str) -> String {
    let body = json!({ "name": "demo", "repo_url": "https://github.com/example/demo.git", "default_branch": "main" });
    app.post("/api/projects")
        .token(token)
        .json(body)
        .await
        .json()["id"]
        .as_str()
        .unwrap()
        .to_owned()
}

#[laravel::test]
async fn a_start_waits_for_an_offline_machine_and_goes_out_on_its_hello(app: Application) {
    let (token, _) = paired(&app, "app").await;
    let (runner_token, runner) = paired(&app, "runner").await;
    let project = project(&app, &token).await;

    let created = app
        .post("/api/sessions")
        .token(&token)
        .json(json!({ "project_id": project, "agent": "claude", "prompt": "Fix the login redirect\nIt loops.", "runner_id": runner }))
        .await;
    created.assert_created().assert_json(json!({
        "project_id": project,
        "runner_id": runner,
        "agent": "claude",
        "title": "Fix the login redirect",
        "state": "starting",
        // No branch yet: the agent makes its own as it works.
        "branch": null,
        "branches": [],
        "pending_ask": null,
        "usage": { "input": 0, "output": 0, "cached": 0, "cost_usd": null },
    }));
    let id = created.json()["id"].as_str().unwrap().to_owned();
    let events = app.get("/api/events").token(&token).await.json();
    assert_eq!(
        events.as_array().unwrap().last().unwrap()["kind"],
        "session.created"
    );

    let mut machine = linked(&serve(&app).await, &runner_token).await;
    let Down::SessionStart(start) = next(&mut machine).await else {
        panic!("not a start")
    };
    assert_eq!(start.session_id.as_str(), id);
    assert_eq!(start.prompt, "Fix the login redirect\nIt loops.");
    assert_eq!(
        start.repo_url.as_deref(),
        Some("https://github.com/example/demo.git")
    );
    assert_eq!((start.branch, start.base.as_str()), (None, "main"));
    assert!(
        start.notes,
        "AI access is on by default: the notes tools go along"
    );
}

#[laravel::test]
async fn a_linked_machine_gets_its_start_at_once(app: Application) {
    let (token, _) = paired(&app, "app").await;
    let (runner_token, runner) = paired(&app, "runner").await;
    let project = project(&app, &token).await;
    let mut machine = linked(&serve(&app).await, &runner_token).await;

    // No machine named: the only online one runs it. A branch named at the start is where it begins.
    for branch in [None, Some("fix/add-tests")] {
        let created = app
            .post("/api/sessions")
            .token(&token)
            .json(json!({ "project_id": project, "agent": "codex", "prompt": "Add tests", "branch": branch }))
            .await;
        created
            .assert_created()
            .assert_json(json!({ "runner_id": runner, "branch": branch }));
        let Down::SessionStart(start) = next(&mut machine).await else {
            panic!("not a start")
        };
        assert_eq!(start.branch.as_deref(), branch);
    }

    app.get(format!("/api/sessions?project={project}&state=starting"))
        .token(&token)
        .await
        .assert_json_count(2);
    app.get("/api/sessions?state=working")
        .token(&token)
        .await
        .assert_json_count(0);
    app.get("/api/sessions?project=prj_other")
        .token(&token)
        .await
        .assert_json_count(0);
}

#[laravel::test]
async fn core_picks_a_machine_that_fits(app: Application) {
    let (token, app_id) = paired(&app, "app").await;
    let project = project(&app, &token).await;
    let body = json!({ "project_id": project, "agent": "claude", "prompt": "Hi" });

    let none = app
        .post("/api/sessions")
        .token(&token)
        .json(body.clone())
        .await;
    none.assert_unprocessable().assert_json(json!({ "error": { "message": "No machine is online. Join one, or start one that has joined." } }));

    let core = serve(&app).await;
    let (first, a_id) = paired(&app, "runner").await;
    let (second, b_id) = paired(&app, "runner").await;
    let _a = linked(&core, &first).await;
    let _b = linked(&core, &second).await;
    // Several online: Core picks, the one with a free slot first, so two sessions spread out.
    let mut on = vec![];
    for _ in 0..2 {
        let created = app
            .post("/api/sessions")
            .token(&token)
            .json(body.clone())
            .await;
        created.assert_created();
        on.push(created.json()["runner_id"].as_str().unwrap().to_owned());
    }
    assert_ne!(on[0], on[1], "both went to one machine");
    // Slots alike: the machine that ran the project before, whatever the names.
    let other = app
        .post("/api/projects")
        .token(&token)
        .json(json!({ "name": "other", "repo_url": "https://github.com/example/other.git", "default_branch": "main" }))
        .await
        .json()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let start = async |project: &str, runner: Option<&str>| {
        let body = json!({ "project_id": project, "agent": "claude", "prompt": "Hi", "runner_id": runner });
        let created = app.post("/api/sessions").token(&token).json(body).await;
        created.assert_created();
        created.json()["runner_id"].as_str().unwrap().to_owned()
    };
    let end_all = async || {
        laravel::db::table("sessions")
            .update(laravel::db::values! { "state": "ended" })
            .await
            .unwrap();
    };
    end_all().await;
    laravel::db::table("sessions").delete().await.unwrap();
    start(&other, Some(&a_id)).await;
    start(&project, Some(&b_id)).await;
    end_all().await;
    assert_eq!(start(&project, None).await, b_id);
    end_all().await;
    assert_eq!(start(&other, None).await, a_id);
    // None has the agent: refused, saying why.
    let gemini = json!({ "project_id": project, "agent": "gemini", "prompt": "Hi" });
    app.post("/api/sessions").token(&token).json(gemini).await.assert_unprocessable().assert_json(
        json!({ "error": { "message": "No online machine has gemini ready. Install it on one in Machines." } }),
    );

    for bad in [
        json!({ "project_id": project, "agent": "Claude Code", "prompt": "Hi" }),
        json!({ "project_id": project, "agent": "claude", "prompt": "" }),
        json!({ "project_id": "prj_nope", "agent": "claude", "prompt": "Hi" }),
        json!({ "project_id": project, "agent": "claude", "prompt": "Hi", "runner_id": app_id }),
        json!({ "project_id": project, "agent": "claude", "prompt": "Hi", "branch": "a..b" }),
    ] {
        app.post("/api/sessions")
            .token(&token)
            .json(bad)
            .await
            .assert_unprocessable();
    }
}

#[laravel::test]
async fn a_session_is_shown_by_id(app: Application) {
    let (token, _) = paired(&app, "app").await;
    let (_, runner) = paired(&app, "runner").await;
    let project = project(&app, &token).await;
    let body = json!({ "project_id": project, "agent": "claude", "prompt": "Hi", "runner_id": runner, "branch": "feature/x", "mode": "plan" });
    let id = app
        .post("/api/sessions")
        .token(&token)
        .json(body)
        .await
        .json()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    app.get(format!("/api/sessions/{id}"))
        .token(&token)
        .await
        .assert_ok()
        .assert_json(
            json!({ "id": id, "branch": "feature/x", "mode": "plan", "state": "starting", "prompt": "Hi" }),
        );
    app.get("/api/sessions/ses_nope")
        .token(&token)
        .await
        .assert_not_found();
}

#[laravel::test]
async fn a_start_carries_the_first_usable_account_or_the_pinned_one(app: Application) {
    let (token, _) = paired(&app, "app").await;
    let (runner_token, _) = paired(&app, "runner").await;
    let project = project(&app, &token).await;
    let mut machine = linked(&serve(&app).await, &runner_token).await;
    let mut ids = Vec::new();
    for key in ["sk-proj-one", "sk-proj-two", "sk-proj-three"] {
        let added = app
            .post("/api/logins")
            .token(&token)
            .json(json!({ "agent": "codex", "kind": "api_key", "value": key }))
            .await;
        ids.push(added.json()["id"].as_str().unwrap().to_owned());
    }
    let set = async |id: &str, state: &str, until: Option<&str>| {
        laravel::db::query!(
            "UPDATE logins SET state = {state}, limited_until = {until}::timestamptz WHERE id = {id}"
        )
        .statement()
        .await
        .unwrap();
    };
    // Which key a new session starts with, and the account it shows.
    let mut started = async |agent: &str, extra: Value| -> (Option<String>, Value) {
        let mut body = json!({ "project_id": project, "agent": agent, "prompt": "Hi" });
        body.as_object_mut()
            .unwrap()
            .extend(extra.as_object().unwrap().clone());
        let created = app.post("/api/sessions").token(&token).json(body).await;
        created.assert_created();
        let Down::SessionStart(start) = next(&mut machine).await else {
            panic!("not a start")
        };
        let key = start.login.map(|login| login.env["CODEX_API_KEY"].clone());
        (key, created.json()["login_id"].clone())
    };

    assert_eq!(
        started("codex", json!({})).await,
        (Some("sk-proj-one".into()), json!(ids[0]))
    );
    // A limited account waits, an expired one is skipped.
    set(&ids[0], "limited", Some("2999-01-01T00:00:00Z")).await;
    set(&ids[1], "expired", None).await;
    assert_eq!(
        started("codex", json!({})).await,
        (Some("sk-proj-three".into()), json!(ids[2]))
    );
    // A limit that has passed is usable again.
    set(&ids[0], "limited", Some("2000-01-01T00:00:00Z")).await;
    app.get("/api/logins")
        .token(&token)
        .await
        .assert_json(json!([{ "id": ids[0], "state": "ready", "limited_until": null }]));
    assert_eq!(
        started("codex", json!({})).await.0.as_deref(),
        Some("sk-proj-one")
    );
    // Pinned: that account, whatever its state.
    let pinned = started("codex", json!({ "login_id": ids[1] })).await;
    assert_eq!(pinned, (Some("sk-proj-two".into()), json!(ids[1])));
    // An agent its machine says needs no account starts without one.
    assert_eq!(started("claude", json!({})).await, (None, Value::Null));
    app.post("/api/sessions")
        .token(&token)
        .json(
            json!({ "project_id": project, "agent": "claude", "prompt": "Hi", "login_id": ids[0] }),
        )
        .await
        .assert_unprocessable();

    // Accounts Core can no longer read (APP_KEY changed) are left out, and can still be deleted.
    laravel::db::table("logins")
        .update(laravel::db::values! { "value": "not-ciphertext" })
        .await
        .unwrap();
    assert_eq!(started("codex", json!({})).await, (None, Value::Null));
    app.delete(format!("/api/logins/{}", ids[0]))
        .token(&token)
        .await
        .assert_status(204);
}

#[laravel::test]
async fn a_session_is_renamed_archived_deleted_and_restored(app: Application) {
    let (token, _) = paired(&app, "app").await;
    let (_, runner) = paired(&app, "runner").await;
    let project = project(&app, &token).await;
    let body =
        json!({ "project_id": project, "agent": "claude", "prompt": "Hi", "runner_id": runner });
    let id = app
        .post("/api/sessions")
        .token(&token)
        .json(body)
        .await
        .json()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    app.patch(format!("/api/sessions/{id}"))
        .token(&token)
        .json(json!({ "title": "  Login fix  ", "archived": true }))
        .await
        .assert_ok()
        .assert_json(json!({ "title": "Login fix", "archived": true }));
    app.patch(format!("/api/sessions/{id}"))
        .token(&token)
        .json(json!({ "title": " " }))
        .await
        .assert_ok()
        .assert_json(json!({ "title": "Login fix" }));
    // Not deleted: nothing to restore, and no second `session.created`.
    app.post(format!("/api/sessions/{id}/restore"))
        .token(&token)
        .await
        .assert_status(409);
    // Still running: it must be ended first.
    app.delete(format!("/api/sessions/{id}"))
        .token(&token)
        .await
        .assert_status(409);
    laravel::db::table("sessions")
        .filter(laravel::db::col("id").eq(id.as_str()))
        .update(laravel::db::values! { "state": "ended" })
        .await
        .unwrap();
    app.delete(format!("/api/sessions/{id}"))
        .token(&token)
        .await
        .assert_status(204);
    app.get(format!("/api/sessions/{id}"))
        .token(&token)
        .await
        .assert_not_found();
    let listed = app.get("/api/sessions").token(&token).await.json();
    assert!(
        listed
            .as_array()
            .unwrap()
            .iter()
            .all(|s| s["id"] != id.as_str())
    );
    app.post(format!("/api/sessions/{id}/restore"))
        .token(&token)
        .await
        .assert_ok()
        .assert_json(json!({ "id": id, "title": "Login fix" }));
}

#[laravel::test]
async fn a_pull_request_needs_a_started_session_and_its_machine(app: Application) {
    let (token, _) = paired(&app, "app").await;
    let (_, runner) = paired(&app, "runner").await;
    let project = project(&app, &token).await;
    let body =
        json!({ "project_id": project, "agent": "claude", "prompt": "Hi", "runner_id": runner });
    let id = app
        .post("/api/sessions")
        .token(&token)
        .json(body)
        .await
        .json()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    // Still starting: nothing to push yet.
    app.post(format!("/api/sessions/{id}/pr"))
        .token(&token)
        .await
        .assert_status(409);
    laravel::db::table("sessions")
        .filter(laravel::db::col("id").eq(id.as_str()))
        .update(laravel::db::values! { "state": "waiting" })
        .await
        .unwrap();
    // Its machine isn't linked.
    app.post(format!("/api/sessions/{id}/pr"))
        .token(&token)
        .await
        .assert_status(503);
    // Renaming the branch goes to the machine too; a name git can't take never leaves Core.
    app.post(format!("/api/sessions/{id}/branch"))
        .token(&token)
        .json(json!({ "name": "fix/login" }))
        .await
        .assert_status(503);
    app.post(format!("/api/sessions/{id}/branch"))
        .token(&token)
        .json(json!({ "name": "has space" }))
        .await
        .assert_status(422);
}

#[laravel::test]
async fn images_in_a_prompt_are_checked(app: Application) {
    let (token, _) = paired(&app, "app").await;
    let (_, runner) = paired(&app, "runner").await;
    let project = project(&app, &token).await;
    let body =
        json!({ "project_id": project, "agent": "claude", "prompt": "Hi", "runner_id": runner });
    let id = app
        .post("/api/sessions")
        .token(&token)
        .json(body)
        .await
        .json()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    laravel::db::table("sessions")
        .filter(laravel::db::col("id").eq(id.as_str()))
        .update(laravel::db::values! { "state": "waiting" })
        .await
        .unwrap();
    let png = json!({ "type": "image", "mime_type": "image/png", "data": "iVBORw0KGgo=", "name": "a.png" });
    let pdf = json!({ "type": "image", "mime_type": "application/pdf", "data": "JVBE" });
    // A file of a type that isn't offered, and an image typed as a file, are refused too.
    let exe = json!({ "type": "file", "mime_type": "application/x-msdownload", "data": "TVo=", "name": "a.exe" });
    let fake = json!({ "type": "file", "mime_type": "image/png", "data": "iVBORw0KGgo=" });
    for attachments in [
        json!([pdf]),
        json!([exe]),
        json!([fake]),
        json!([png, png, png, png, png]),
    ] {
        app.post(format!("/api/sessions/{id}/prompt"))
            .token(&token)
            .json(json!({ "text": "Look", "attachments": attachments }))
            .await
            .assert_status(422);
    }
    // A good one passes the check; its machine isn't linked.
    app.post(format!("/api/sessions/{id}/prompt"))
        .token(&token)
        .json(json!({ "text": "Look", "attachments": [png] }))
        .await
        .assert_status(503);
    // So does a text file or a PDF.
    let notes =
        json!({ "type": "file", "mime_type": "text/plain", "data": "aGk=", "name": "notes.txt" });
    let paper =
        json!({ "type": "file", "mime_type": "application/pdf", "data": "JVBE", "name": "a.pdf" });
    app.post(format!("/api/sessions/{id}/prompt"))
        .token(&token)
        .json(json!({ "text": "Read", "attachments": [notes, paper] }))
        .await
        .assert_status(503);
}

#[laravel::test]
async fn a_new_session_checks_the_attachments_of_its_first_prompt(app: Application) {
    let (token, _) = paired(&app, "app").await;
    let (_, runner) = paired(&app, "runner").await;
    let project = project(&app, &token).await;
    let exe = json!({ "type": "file", "mime_type": "application/x-msdownload", "data": "TVo=", "name": "a.exe" });
    app.post("/api/sessions")
        .token(&token)
        .json(json!({ "project_id": project, "agent": "claude", "prompt": "Hi", "runner_id": runner, "attachments": [exe] }))
        .await
        .assert_status(422);
    let png = json!({ "type": "image", "mime_type": "image/png", "data": "iVBORw0KGgo=", "name": "a.png" });
    app.post("/api/sessions")
        .token(&token)
        .json(json!({ "project_id": project, "agent": "claude", "prompt": "Hi", "runner_id": runner, "attachments": [png] }))
        .await
        .assert_status(201);
}

#[laravel::test]
async fn a_branch_is_used_by_one_session_per_repo(app: Application) {
    let (token, _) = paired(&app, "app").await;
    let (_, runner) = paired(&app, "runner").await;
    // Two projects on one repo share its clone on the machine.
    let (first, second) = (project(&app, &token).await, project(&app, &token).await);
    for (project, status) in [(first, 201), (second, 422)] {
        app.post("/api/sessions")
            .token(&token)
            .json(json!({ "project_id": project, "agent": "claude", "prompt": "Hi", "runner_id": runner, "branch": "fix/login" }))
            .await
            .assert_status(status);
    }
}

#[laravel::test]
async fn an_agent_that_needs_an_account_starts_only_with_one_of_cores(app: Application) {
    let (token, _) = paired(&app, "app").await;
    let (runner_token, runner) = paired(&app, "runner").await;
    let project = project(&app, &token).await;
    let mut machine = linked(&serve(&app).await, &runner_token).await;
    let agent = |id: &str, name: &str, needs_login: bool| ainkrad_protocol::api::AgentInfo {
        id: id.into(),
        name: name.into(),
        ready: true,
        error: None,
        installable: false,
        installing: false,
        needs_login,
        modes: vec![],
        models: vec![],
    };
    let hello = Up::Hello {
        version: "1".into(),
        platform: "linux-x64".into(),
        agents: vec![
            agent("claude", "Claude Code", true),
            agent("opencode", "OpenCode", false),
        ],
        sessions: vec![],
        slots: None,
        memory_mb: None,
        terminals: vec![],
        api: None,
        update: None,
    };
    machine
        .send(Message::text(serde_json::to_string(&hello).unwrap()))
        .await
        .unwrap();
    for _ in 0..50 {
        let runners = app.get("/api/runners").token(&token).await.json();
        if runners[0]["agents"]
            .as_array()
            .is_some_and(|a| !a.is_empty())
        {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    let start = |agent: &str| {
        app.post("/api/sessions").token(&token).json(
            json!({ "project_id": project, "agent": agent, "prompt": "Hi", "runner_id": runner }),
        )
    };

    // No account in Core: refused, never the machine's own login.
    let refused = start("claude").await;
    refused.assert_status(422);
    let said = refused.json()["error"]["message"]
        .as_str()
        .unwrap()
        .to_owned();
    assert!(said.contains("Add a Claude Code account"), "{said}");
    // An agent with free use starts without one.
    start("opencode").await.assert_created();

    let account = json!({ "agent": "claude", "kind": "subscription", "env": { "CLAUDE_CODE_OAUTH_TOKEN": "sk-ant-oat01-test-0123456789abcdef" } });
    app.post("/api/logins")
        .token(&token)
        .json(account)
        .await
        .assert_created();
    start("claude").await.assert_created();

    // Every account limited, or refused: each says what to do.
    let later = laravel::now()
        .timestamp()
        .checked_add(Duration::from_secs(3600))
        .unwrap();
    let refused_with = async |state: &str| {
        laravel::db::table("logins")
            .update(laravel::db::values! { "state": state, "limited_until": later })
            .await
            .unwrap();
        let response = start("claude").await;
        response.assert_status(422);
        response.json()["error"]["message"]
            .as_str()
            .unwrap()
            .to_owned()
    };
    let limited = refused_with("limited").await;
    assert!(limited.contains("usage limit"), "{limited}");
    let expired = refused_with("expired").await;
    assert!(expired.contains("Log in to Claude Code again"), "{expired}");
}

/// GitHub is Core's: a project terminal's open carries Core's token for the repo, so the machine
/// never needs a GitHub login of its own.
#[laravel::test]
async fn a_project_terminal_gets_cores_github_token(app: Application) {
    let (token, device) = paired(&app, "app").await;
    let (runner_token, runner) = paired(&app, "runner").await;
    let project = project(&app, &token).await;
    let mut machine = linked(&serve(&app).await, &runner_token).await;
    github_login("octo-tester", 1, "gho_made_up_token_for_tests", &device).await;

    let body = json!({ "runner_id": runner, "folder": { "kind": "project", "id": project }, "cols": 80, "rows": 24 });
    app.post("/api/terminals")
        .token(&token)
        .json(body)
        .await
        .assert_created();
    let Down::TermOpen(open) = next(&mut machine).await else {
        panic!("not a terminal open")
    };
    assert_eq!(open.github.unwrap().token, "gho_made_up_token_for_tests");
}

/// Core holds a GitHub connection for `owner` (an account), as the device flow would leave it.
async fn github_login(owner: &str, priority: i32, token: &str, device: &str) {
    laravel::model::create!(app::models::Login {
        id: format!("lgn_{owner}"),
        agent: "github".to_owned(),
        label: owner.to_owned(),
        priority,
        state: app::models::AccountState::Ready,
        limited_until: None,
        kind: "oauth".to_owned(),
        value: (app::models::Secret {
            agent: "github".to_owned(),
            env: [("GH_TOKEN".to_owned(), token.to_owned())].into(),
            files: Default::default(),
        }),
        version: 1,
        updated_by: device.to_owned(),
        meta: Some(json!({ "login": owner, "owners": [owner] })),
    })
    .await
    .unwrap();
}

/// A project whose repos have different owners: its sessions get each owner's token, the first
/// repo's as the main one.
#[laravel::test]
async fn a_start_carries_a_github_token_for_each_repo_owner(app: Application) {
    let (token, device) = paired(&app, "app").await;
    let (runner_token, _) = paired(&app, "runner").await;
    github_login("harbor-labs", 1, "gho_made_up_harbor", &device).await;
    github_login("acme", 2, "gho_made_up_acme", &device).await;
    let repos = json!([
        { "url": "https://github.com/acme/api.git", "name": "api", "default_branch": "main" },
        { "url": "https://github.com/Harbor-Labs/web.git", "name": "web", "default_branch": "main" },
    ]);
    let project = app
        .post("/api/projects")
        .token(&token)
        .json(json!({ "name": "split", "repos": repos }))
        .await
        .json()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let mut machine = linked(&serve(&app).await, &runner_token).await;
    app.post("/api/sessions")
        .token(&token)
        .json(json!({ "project_id": project, "agent": "codex", "prompt": "Ship it" }))
        .await
        .assert_created();
    let Down::SessionStart(start) = next(&mut machine).await else {
        panic!("not a start")
    };
    let github = start.github.unwrap();
    assert_eq!(github.token, "gho_made_up_acme");
    assert_eq!(
        github.owners,
        [
            ("acme".to_owned(), "gho_made_up_acme".to_owned()),
            ("harbor-labs".to_owned(), "gho_made_up_harbor".to_owned()),
        ]
        .into()
    );
}

/// A machine's daily clean is due once a day, and carries tokens only for the owners of repos its
/// sessions worked on.
#[laravel::test]
async fn a_machines_clean_is_due_daily_with_only_its_owners_tokens(app: Application) {
    let (token, device) = paired(&app, "app").await;
    let (runner_token, runner) = paired(&app, "runner").await;
    github_login("example", 1, "gho_made_up_example", &device).await;
    github_login("elsewhere", 2, "gho_made_up_elsewhere", &device).await;
    // Nothing ran there yet: nothing to lend.
    let Some(Down::WorkspaceClean { github: None }) =
        app::machine_clean::due(&runner).await.unwrap()
    else {
        panic!("a first clean is due, without tokens")
    };
    laravel::db::table("devices")
        .update(laravel::db::values! { "cleaned_at": None::<laravel::time::Timestamp> })
        .await
        .unwrap();
    let project = project(&app, &token).await;
    let _machine = linked(&serve(&app).await, &runner_token).await;
    app.post("/api/sessions")
        .token(&token)
        .json(json!({ "project_id": project, "agent": "codex", "prompt": "Hi" }))
        .await
        .assert_created();
    let Some(Down::WorkspaceClean {
        github: Some(github),
    }) = app::machine_clean::due(&runner).await.unwrap()
    else {
        panic!("a clean with tokens")
    };
    assert_eq!(github.token, "gho_made_up_example");
    assert_eq!(
        github.owners,
        [("example".to_owned(), "gho_made_up_example".to_owned())].into()
    );
    assert!(
        app::machine_clean::due(&runner).await.unwrap().is_none(),
        "once a day"
    );
}
