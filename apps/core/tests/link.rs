//! The machine link (E2-5): Core served on a real port, the machine's own link code
//! (`ainkrad-runner`) on the other end.
#![allow(clippy::unwrap_used)]

use std::time::Duration;

use ainkrad_protocol::link::{Down, Up};
use ainkrad_runner::link::{self, Backoff, Stopped};
use ainkrad_runner::state::Credentials;
use futures_util::{SinkExt, StreamExt};
use laravel::testing::prelude::*;
use tokio::sync::mpsc;
use tokio::time::timeout;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;

const FAST: Backoff = Backoff {
    min: Duration::from_millis(20),
    max: Duration::from_millis(100),
};

/// Pairs a device of `kind` and returns its token and id.
async fn paired(app: &Application, kind: &str) -> (String, String) {
    let kind_model = if kind == "app" {
        app::models::Kind::App
    } else {
        app::models::Kind::Runner
    };
    let code = app::pairing::issue_code(kind_model, None).await.unwrap().0;
    let response = app
        .post("/api/pair/claim")
        .json(json!({ "code": code, "name": "Box", "kind": kind, "platform": "linux-x64" }))
        .await;
    let json = response.json();
    (
        json["token"].as_str().unwrap().to_owned(),
        json["device"]["id"].as_str().unwrap().to_owned(),
    )
}

/// Serves the application on a random local port; returns its address.
async fn serve(app: &Application) -> String {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = format!("http://{}", listener.local_addr().unwrap());
    let router = app.clone().into_router();
    laravel::task::spawn(async move { axum::serve(listener, router).await.unwrap() });
    address
}

fn hello() -> Up {
    Up::Hello {
        version: "9.9.9".into(),
        platform: "linux-arm64".into(),
        agents: vec![ainkrad_protocol::api::AgentInfo {
            id: "claude".into(),
            name: "Claude Code".into(),
            ready: true,
            error: None,
            installable: false,
            installing: false,
            needs_login: false,
            modes: vec![],
            models: vec![],
            asks: None,
        }],
        sessions: vec![],
        slots: Some(3),
        memory_mb: None,
        tools: Some(vec!["git".into()]),
        renews_github: None,
        terminals: vec![],
        api: None,
        update: None,
    }
}

/// Polls the event log until an event of `kind` about `subject` shows up.
async fn wait_for_event(app: &Application, token: &str, kind: &str, subject: &str) {
    for _ in 0..100 {
        let events = app.get("/api/events").token(token).await.json();
        let found = events
            .as_array()
            .unwrap()
            .iter()
            .any(|event| event["kind"] == kind && event["subject"] == subject);
        if found {
            return;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("no {kind} event for {subject}");
}

#[laravel::test]
async fn a_machine_links_goes_online_and_is_cut_off_when_revoked(app: Application) {
    let (app_token, _) = paired(&app, "app").await;
    let (runner_token, runner_id) = paired(&app, "runner").await;
    let core_url = serve(&app).await;

    let credentials = Credentials {
        core_url,
        device_id: runner_id.clone().into(),
        token: runner_token,
        fingerprint: None,
    };
    let (down, mut from_core) = mpsc::channel(8);
    let (to_core, up) = mpsc::channel(8);
    let machine =
        laravel::task::spawn(async move { link::run(&credentials, hello, down, up, FAST).await });

    let welcome = timeout(Duration::from_secs(5), from_core.recv())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(
        welcome,
        Down::Welcome {
            runner_id: runner_id.clone().into(),
            ack: vec![]
        }
    );

    app.get("/api/runners")
        .token(&app_token)
        .await
        .assert_ok()
        .assert_json(json!([{
            "id": runner_id,
            "online": true,
            "version": "9.9.9",
            "platform": "linux-arm64",
            "slots": 3,
            "tools": ["git"],
            "agents": [{ "id": "claude", "name": "Claude Code", "ready": true }],
        }]));
    wait_for_event(&app, &app_token, "runner.online", &runner_id).await;

    // A heartbeat saying the machine is short of memory shows on it.
    let short = Up::Pong {
        free_memory_mb: Some(512),
        low_memory: Some(true),
    };
    to_core.send(short).await.unwrap();
    let mut machine_now = json!(null);
    for _ in 0..100 {
        machine_now = app.get("/api/runners").token(&app_token).await.json()[0].clone();
        // Its figure, not the flag: this computer may be short of memory itself when it joins.
        if machine_now["free_memory_mb"] == 512 {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert_eq!(
        (&machine_now["low_memory"], &machine_now["free_memory_mb"]),
        (&json!(true), &json!(512))
    );

    // Revoking ends the live link; the machine's reconnect is refused, so it stops for good.
    app.delete(format!("/api/devices/{runner_id}"))
        .token(&app_token)
        .await
        .assert_status(204);
    let stopped = timeout(Duration::from_secs(5), machine)
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    assert_eq!(stopped, Stopped::Revoked);
    wait_for_event(&app, &app_token, "device.revoked", &runner_id).await;
    app.get("/api/runners")
        .token(&app_token)
        .await
        .assert_json_count(0);
}

/// A restarted machine links before it checks its agents: an agent still "Checking…" keeps what Core
/// knew of it, so it stays ready for new AI Sessions; one Core never knew shows the check.
#[laravel::test]
async fn an_agent_still_being_checked_keeps_what_core_knew(app: Application) {
    use ainkrad_protocol::api::{AGENT_CHECKING, AgentInfo};
    let (app_token, _) = paired(&app, "app").await;
    let (runner_token, runner_id) = paired(&app, "runner").await;
    let credentials = Credentials {
        core_url: serve(&app).await,
        device_id: runner_id.clone().into(),
        token: runner_token,
        fingerprint: None,
    };
    let link_with = |hello: fn() -> Up| {
        let credentials = credentials.clone();
        let (down, from_core) = mpsc::channel(8);
        let (to_core, up) = mpsc::channel(8);
        let machine =
            laravel::task::spawn(
                async move { link::run(&credentials, hello, down, up, FAST).await },
            );
        (machine, from_core, to_core)
    };
    let (first, mut from_core, _to_core) = link_with(hello);
    timeout(Duration::from_secs(5), from_core.recv())
        .await
        .unwrap()
        .unwrap();
    first.abort();

    fn restarted() -> Up {
        let checking = |id: &str, name: &str| AgentInfo {
            id: id.into(),
            name: name.into(),
            ready: false,
            error: Some(AGENT_CHECKING.into()),
            installable: false,
            installing: false,
            needs_login: false,
            modes: vec![],
            models: vec![],
            asks: None,
        };
        let Up::Hello {
            version,
            platform,
            sessions,
            slots,
            memory_mb,
            terminals,
            api,
            update,
            ..
        } = hello()
        else {
            unreachable!()
        };
        let agents = vec![
            checking("claude", "Claude Code"),
            checking("codex", "Codex"),
        ];
        Up::Hello {
            version,
            platform,
            agents,
            sessions,
            slots,
            memory_mb,
            tools: None,
            renews_github: None,
            terminals,
            api,
            update,
        }
    }
    let (_second, mut from_core, _to_core) = link_with(restarted);
    timeout(Duration::from_secs(5), from_core.recv())
        .await
        .unwrap()
        .unwrap();

    app.get("/api/runners")
        .token(&app_token)
        .await
        .assert_ok()
        .assert_json(json!([{
            "id": runner_id,
            "online": true,
            "agents": [
                { "id": "claude", "ready": true },
                { "id": "codex", "ready": false, "error": AGENT_CHECKING },
            ],
        }]));
}

#[laravel::test]
async fn a_revoked_machine_says_nothing_when_its_link_ends(app: Application) {
    let (app_token, _) = paired(&app, "app").await;
    let (_, runner_id) = paired(&app, "runner").await;
    let mut device = app::models::Device::find(&runner_id)
        .await
        .unwrap()
        .unwrap();
    app::pairing::revoke(&mut device).await.unwrap();
    // The link handler ends after the revoke with the copy it held: a late `runner.offline` would put the machine
    // back on every list.
    app::hub::offline(device).await.unwrap();
    let events = app.get("/api/events").token(&app_token).await.json();
    let kinds: Vec<&str> = events
        .as_array()
        .unwrap()
        .iter()
        .filter(|e| e["subject"] == runner_id.as_str())
        .filter_map(|e| e["kind"].as_str())
        .collect();
    assert!(
        kinds.contains(&"device.revoked") && !kinds.contains(&"runner.offline"),
        "{kinds:?}"
    );
}

/// A raw WebSocket to the link, as `token`.
async fn raw(
    core_url: &str,
    token: &str,
) -> tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>> {
    let url = format!("{}/api/runner/link", core_url.replacen("http", "ws", 1));
    let mut request = url.into_client_request().unwrap();
    request
        .headers_mut()
        .insert("authorization", format!("Bearer {token}").parse().unwrap());
    tokio_tungstenite::connect_async(request).await.unwrap().0
}

/// The next text frame from Core as `Down`, or `None` once Core closes the link.
async fn next_down(
    socket: &mut tokio_tungstenite::WebSocketStream<
        tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>,
    >,
) -> Option<Down> {
    loop {
        match timeout(Duration::from_secs(5), socket.next())
            .await
            .unwrap()
        {
            Some(Ok(Message::Text(text))) => return Some(serde_json::from_str(&text).unwrap()),
            Some(Ok(Message::Close(_)) | Err(_)) | None => return None,
            Some(Ok(_)) => {}
        }
    }
}

#[laravel::test]
async fn the_first_frame_must_be_hello(app: Application) {
    let (runner_token, _) = paired(&app, "runner").await;
    let core_url = serve(&app).await;
    let mut socket = raw(&core_url, &runner_token).await;
    socket.send(Message::text(r#"{"t":"pong"}"#)).await.unwrap();
    assert_eq!(next_down(&mut socket).await, None);
}

#[laravel::test]
async fn a_newer_link_from_the_same_machine_replaces_the_old_one(app: Application) {
    let (app_token, _) = paired(&app, "app").await;
    let (runner_token, runner_id) = paired(&app, "runner").await;
    let core_url = serve(&app).await;
    let hello = serde_json::to_string(&hello()).unwrap();

    let mut first = raw(&core_url, &runner_token).await;
    first.send(Message::text(hello.clone())).await.unwrap();
    assert!(matches!(
        next_down(&mut first).await,
        Some(Down::Welcome { .. })
    ));

    let mut second = raw(&core_url, &runner_token).await;
    second.send(Message::text(hello)).await.unwrap();
    assert!(matches!(
        next_down(&mut second).await,
        Some(Down::Welcome { .. })
    ));

    // The old link is closed (pings may come first), and the machine stays online.
    while let Some(frame) = next_down(&mut first).await {
        assert_eq!(frame, Down::Ping);
    }
    app.get("/api/runners")
        .token(&app_token)
        .await
        .assert_json(json!([{ "id": runner_id, "online": true }]));
}

#[laravel::test]
async fn app_tokens_cant_open_the_link(app: Application) {
    let (app_token, _) = paired(&app, "app").await;
    app.get("/api/runner/link")
        .token(&app_token)
        .await
        .assert_status(401);
}

#[laravel::test]
async fn slots_change_through_the_link_and_come_back_in_its_hello(app: Application) {
    let (app_token, _) = paired(&app, "app").await;
    let (runner_token, runner_id) = paired(&app, "runner").await;
    let path = format!("/api/runners/{runner_id}");
    // Offline: the house 503.
    app.patch(&path)
        .token(&app_token)
        .json(json!({ "slots": 6 }))
        .await
        .assert_status(503)
        .assert_json(json!({ "error": { "code": "runner_offline" } }));

    let core_url = serve(&app).await;
    let mut socket = raw(&core_url, &runner_token).await;
    let said = serde_json::to_string(&hello()).unwrap();
    socket.send(Message::text(said)).await.unwrap();
    assert!(matches!(
        next_down(&mut socket).await,
        Some(Down::Welcome { .. })
    ));
    for slots in [0, 17] {
        app.patch(&path)
            .token(&app_token)
            .json(json!({ "slots": slots }))
            .await
            .assert_unprocessable();
    }

    // The machine says hello again with the new count, then answers.
    let (changed, ()) = tokio::join!(
        app.patch(&path)
            .token(&app_token)
            .json(json!({ "slots": 6 })),
        async {
            let mut frame = next_down(&mut socket).await;
            while frame == Some(Down::Ping) {
                frame = next_down(&mut socket).await;
            }
            let Some(Down::RunnerSlots { req, slots: 6 }) = frame else {
                panic!("no slots request: {frame:?}")
            };
            let Up::Hello {
                version,
                platform,
                agents,
                sessions,
                ..
            } = hello()
            else {
                unreachable!()
            };
            let again = Up::Hello {
                version,
                platform,
                agents,
                sessions,
                slots: Some(6),
                memory_mb: None,
                tools: None,
                renews_github: None,
                terminals: vec![],
                api: None,
                update: None,
            };
            let reply = Up::Reply {
                req,
                ok: true,
                data: None,
                error: None,
                code: None,
            };
            for frame in [again, reply] {
                let text = serde_json::to_string(&frame).unwrap();
                socket.send(Message::text(text)).await.unwrap();
            }
        }
    );
    changed
        .assert_ok()
        .assert_json(json!({ "id": runner_id, "online": true, "slots": 6 }));
    let events = app.get("/api/events").token(&app_token).await.json();
    let online: Vec<_> = (events.as_array().unwrap().iter())
        .filter(|event| event["kind"] == "runner.online")
        .map(|event| event["data"]["slots"].clone())
        .collect();
    assert_eq!(online, [json!(3), json!(6)]);

    // A linked machine that doesn't answer (an older one skips the frame) is a timeout, not offline.
    let hub = laravel::resolve::<app::hub::Hub>().await.unwrap();
    hub.set_reply_within(Duration::from_millis(200));
    app.patch(&path)
        .token(&app_token)
        .json(json!({ "slots": 2 }))
        .await
        .assert_status(504)
        .assert_json(json!({ "error": { "code": "runner_timeout" } }));
}

#[laravel::test]
async fn a_missing_agent_installs_through_the_link(app: Application) {
    let (app_token, _) = paired(&app, "app").await;
    let (runner_token, runner_id) = paired(&app, "runner").await;
    let path = format!("/api/runners/{runner_id}/agents/gemini/install");
    app.post(&path)
        .token(&app_token)
        .json(json!({}))
        .await
        .assert_status(503);
    app.post("/api/runners/nope/agents/gemini/install")
        .token(&app_token)
        .json(json!({}))
        .await
        .assert_status(404);

    let core_url = serve(&app).await;
    let mut socket = raw(&core_url, &runner_token).await;
    let said = serde_json::to_string(&hello()).unwrap();
    socket.send(Message::text(said)).await.unwrap();
    assert!(matches!(
        next_down(&mut socket).await,
        Some(Down::Welcome { .. })
    ));

    // The machine says hello with the agent installing, then answers; a refusal is a 409.
    for ok in [false, true] {
        let (asked, ()) = tokio::join!(app.post(&path).token(&app_token).json(json!({})), async {
            let mut frame = next_down(&mut socket).await;
            while frame == Some(Down::Ping) {
                frame = next_down(&mut socket).await;
            }
            let Some(Down::AgentInstall { req, agent }) = frame else {
                panic!("no install request: {frame:?}")
            };
            assert_eq!(agent, "gemini");
            let mut frames = vec![];
            if ok {
                let Up::Hello {
                    version,
                    platform,
                    mut agents,
                    sessions,
                    slots,
                    ..
                } = hello()
                else {
                    unreachable!()
                };
                agents.push(ainkrad_protocol::api::AgentInfo {
                    id: "gemini".into(),
                    name: "Gemini CLI".into(),
                    ready: false,
                    error: Some("Not installed on this machine.".into()),
                    installable: true,
                    installing: true,
                    needs_login: false,
                    modes: vec![],
                    models: vec![],
                    asks: None,
                });
                frames.push(Up::Hello {
                    version,
                    platform,
                    agents,
                    sessions,
                    slots,
                    memory_mb: None,
                    tools: None,
                    renews_github: None,
                    terminals: vec![],
                    api: None,
                    update: None,
                });
            }
            frames.push(Up::Reply {
                req,
                ok,
                data: None,
                error: None,
                code: None,
            });
            for frame in frames {
                let text = serde_json::to_string(&frame).unwrap();
                socket.send(Message::text(text)).await.unwrap();
            }
        });
        if ok {
            let runner = asked.assert_status(202).json();
            assert_eq!(runner["agents"][1]["installing"], json!(true));
        } else {
            asked.assert_status(409);
        }
    }
}
