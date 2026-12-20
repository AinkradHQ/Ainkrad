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
        agents: vec![],
        sessions: vec![],
        slots: None,
        terminals: vec![],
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
async fn the_machine_must_be_clear(app: Application) {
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
    let (first, _) = paired(&app, "runner").await;
    let (second, _) = paired(&app, "runner").await;
    let _a = linked(&core, &first).await;
    let _b = linked(&core, &second).await;
    let two = app.post("/api/sessions").token(&token).json(body).await;
    two.assert_unprocessable().assert_json(
        json!({ "error": { "message": "More than one machine is online. Pick one." } }),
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
    // An agent without accounts runs on the machine's own login.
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
    for attachments in [json!([pdf]), json!([png, png, png, png, png])] {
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
