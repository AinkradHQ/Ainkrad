//! Terminals over their life: a machine going offline and restarting, the checks when one
//! opens, the per-machine cap, and the idle sweep.
#![allow(clippy::unwrap_used)]

use ainkrad_protocol::api::{CLOSE_BEHIND, CLOSE_OFFLINE};
use laravel::testing::prelude::*;
use serde_json::Value;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;

#[path = "support/terminals.rs"]
mod support;
use support::*;

#[laravel::test]
async fn a_machine_offline_then_restarted_ends_its_terminals(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner_id) = paired(&app, app::models::Kind::Runner).await;
    let core = serve(&app).await;
    let (terminals, machine_task) = machine(&core, &runner_id, &runner_token);
    until("the machine is online", async || {
        app.get("/api/runners").token(&token).await.json()[0]["online"] == true
    })
    .await;
    let id = open(&app, &token, &runner_id).await;
    let mut viewer = Viewer::attach(&core, &token, &id, None).await;
    viewer.until_seen("live").await;

    // The link drops: viewers close with 4002, the terminal shows machine_offline.
    machine_task.abort();
    assert_eq!(viewer.until_closed().await, CLOSE_OFFLINE);
    until("machine_offline", async || {
        terminal(&app, &token, &id).await["state"] == "machine_offline"
    })
    .await;
    let url = format!(
        "{}/api/terminals/{id}/attach",
        core.replacen("http", "ws", 1)
    );
    let mut request = url.into_client_request().unwrap();
    request
        .headers_mut()
        .insert("authorization", format!("Bearer {token}").parse().unwrap());
    match tokio_tungstenite::connect_async(request).await {
        Err(tokio_tungstenite::tungstenite::Error::Http(response)) => {
            assert_eq!(response.status(), 503)
        }
        other => panic!("attached while the machine is offline: {other:?}"),
    }
    terminals.end_all();

    // The machine comes back without it: it ended because the machine restarted.
    let (_fresh, _machine) = machine(&core, &runner_id, &runner_token);
    until("machine_restarted", async || {
        terminal(&app, &token, &id).await["reason"] == "machine_restarted"
    })
    .await;
    assert_eq!(terminal(&app, &token, &id).await["state"], "ended");
}

#[laravel::test]
async fn opening_checks_the_machine_folder_and_cap(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner_id) = paired(&app, app::models::Kind::Runner).await;
    let home = json!({ "kind": "home" });
    let post = |body: Value| app.post("/api/terminals").token(&token).json(body);
    post(json!({ "runner_id": runner_id, "folder": home, "cols": 80, "rows": 24 }))
        .await
        .assert_status(503);
    // Refused, nothing half-made: no row, no event.
    app.get("/api/terminals")
        .token(&token)
        .await
        .assert_json_count(0);
    let events = app
        .get("/api/events")
        .token(&token)
        .await
        .json()
        .to_string();
    assert!(!events.contains("terminal."), "{events}");

    let core = serve(&app).await;
    let (_terminals, _machine) = machine(&core, &runner_id, &runner_token);
    until("the machine is online", async || {
        app.get("/api/runners").token(&token).await.json()[0]["online"] == true
    })
    .await;
    post(json!({ "runner_id": runner_id, "folder": home, "cols": 0, "rows": 24 }))
        .await
        .assert_status(422);
    let project = json!({ "kind": "project", "id": "prj_01JF8Z5Q7K3M9N2P4R6T8V0W1X" });
    post(json!({ "runner_id": runner_id, "folder": project, "cols": 80, "rows": 24 }))
        .await
        .assert_status(422);
    post(
        json!({ "runner_id": runner_id, "folder": { "kind": "session" }, "cols": 80, "rows": 24 }),
    )
    .await
    .assert_status(422);

    // Ending a running one: ended at once, the machine kills it.
    let id = open(&app, &token, &runner_id).await;
    let ended = app
        .delete(format!("/api/terminals/{id}"))
        .token(&token)
        .await;
    ended.assert_ok();
    assert_eq!(
        (
            ended.json()["state"].clone(),
            ended.json()["reason"].clone()
        ),
        (json!("ended"), json!("ended"))
    );
    until("the machine closed it", async || {
        _terminals.marks().is_empty()
    })
    .await;

    for _ in 0..ainkrad_protocol::link::term::MAX_PER_MACHINE {
        laravel::model::create!(app::models::Terminal {
            id: ainkrad_protocol::ids::TerminalId::generate().to_string(),
            runner_id: runner_id.clone(),
            folder: laravel::db::Json(ainkrad_protocol::api::TerminalFolder::Home),
            title: "Home".to_owned(),
            renamed: false,
            state: app::models::TermState::Running,
        })
        .await
        .unwrap();
    }
    let refused =
        post(json!({ "runner_id": runner_id, "folder": home, "cols": 80, "rows": 24 })).await;
    refused.assert_status(409);
    assert_eq!(
        refused.json()["error"]["message"],
        ainkrad_protocol::link::term::too_many(),
        "the same sentence as the machine's"
    );
}

#[laravel::test]
async fn idle_unwatched_terminals_are_warned_closed_then_removed(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner_id) = paired(&app, app::models::Kind::Runner).await;
    let core = serve(&app).await;
    let (terminals, _machine) = machine(&core, &runner_id, &runner_token);
    until("the machine is online", async || {
        app.get("/api/runners").token(&token).await.json()[0]["online"] == true
    })
    .await;
    let id = open(&app, &token, &runner_id).await;
    until("it runs", async || !terminals.marks().is_empty()).await;

    let idle = app::terminals::Limits {
        ended_kept: 3600,
        idle_after: 0,
        warn_for: 3600,
    };
    app::terminals::sweep_with(idle).await.unwrap();
    let warned = terminal(&app, &token, &id).await;
    assert!(
        warned["closes_at"].is_string() && warned["state"] == "running",
        "{warned}"
    );

    // Attaching counts as use: the warning is gone at once ("Keep Open").
    let mut viewer = Viewer::attach(&core, &token, &id, None).await;
    viewer.until_seen("live").await;
    assert!(terminal(&app, &token, &id).await["closes_at"].is_null());
    viewer.ws.close(None).await.unwrap();
    until("the viewer left", async || {
        app::terminals::sweep_with(idle).await.unwrap();
        terminal(&app, &token, &id).await["closes_at"].is_string()
    })
    .await;

    // Its warning runs out.
    let mut row = app::models::Terminal::find(&id).await.unwrap().unwrap();
    let past = Some(laravel::now().timestamp() - 1.seconds());
    laravel::model::update!(row { closes_at: past })
        .await
        .unwrap();
    app::terminals::sweep_with(idle).await.unwrap();
    assert_eq!(terminal(&app, &token, &id).await["reason"], "idle");
    until("the machine closed it", async || {
        terminals.marks().is_empty()
    })
    .await;

    app::terminals::sweep_with(app::terminals::Limits {
        ended_kept: 0,
        ..idle
    })
    .await
    .unwrap();
    app.get(format!("/api/terminals/{id}"))
        .token(&token)
        .await
        .assert_status(404);
    let events = app
        .get("/api/events")
        .token(&token)
        .await
        .json()
        .to_string();
    assert!(events.contains("terminal.deleted"));
}

#[laravel::test]
async fn shell_titles_show_until_renamed_and_are_never_stored(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner_id) = paired(&app, app::models::Kind::Runner).await;
    let core = serve(&app).await;
    let (_terminals, _machine) = machine(&core, &runner_id, &runner_token);
    until("the machine is online", async || {
        app.get("/api/runners").token(&token).await.json()[0]["online"] == true
    })
    .await;
    let id = open(&app, &token, &runner_id).await;
    let mut viewer = Viewer::attach(&core, &token, &id, None).await;
    viewer.until_seen("live").await;

    // The shell's title (OSC 2, often the command typed) comes beside the stored label…
    viewer
        .type_line("printf '\\033]2;%s\\007' 'mysql -psecret'")
        .await;
    until("the shell's title", async || {
        terminal(&app, &token, &id).await["shell_title"] == "mysql -psecret"
    })
    .await;
    assert_eq!(
        terminal(&app, &token, &id).await["title"],
        "Home",
        "title is the stored one"
    );
    // …and lives in memory only: the row keeps the label, no event carries it.
    let row = app::models::Terminal::find(&id).await.unwrap().unwrap();
    assert_eq!(row.title, "Home");
    let events = app
        .get("/api/events")
        .token(&token)
        .await
        .json()
        .to_string();
    assert!(
        !events.contains("mysql"),
        "a shell title reached the event log"
    );
    assert!(
        events.contains("\"title\":\"Home\""),
        "events carry the stored title"
    );

    // A person's name wins over every shell title.
    app.patch(format!("/api/terminals/{id}"))
        .token(&token)
        .json(json!({ "title": "Mine" }))
        .await
        .assert_ok();
    // The machine says its last line and title before the exit, so the exit settles both.
    viewer
        .type_line("printf '\\033]2;%s\\007' ignored; echo about to fail; exit 1")
        .await;
    viewer.until_seen("exit").await;
    let ended = terminal(&app, &token, &id).await;
    assert_eq!(
        (&ended["state"], &ended["exit_code"]),
        (&json!("ended"), &json!(1))
    );
    assert_eq!(ended["title"], "Mine");
    assert!(
        ended.get("shell_title").is_none(),
        "a rename hides the shell's title"
    );
    // The last line it printed stays on its row after it ends.
    assert_eq!(ended["last_line"], "about to fail");
    let listed = app.get("/api/terminals").token(&token).await.json();
    assert_eq!(listed[0]["last_line"], "about to fail");
    let events = app
        .get("/api/events")
        .token(&token)
        .await
        .json()
        .to_string();
    assert!(!events.contains("ignored") && !events.contains("about to fail"));
}

#[laravel::test]
async fn when_the_sizing_viewer_leaves_the_newest_one_left_takes_over(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner_id) = paired(&app, app::models::Kind::Runner).await;
    let core = serve(&app).await;
    let (_terminals, _machine) = machine(&core, &runner_id, &runner_token);
    until("the machine is online", async || {
        app.get("/api/runners").token(&token).await.json()[0]["online"] == true
    })
    .await;
    let id = open(&app, &token, &runner_id).await;

    // A types, so its 100x30 is in use; B attaches at 90x20 and is letterboxed.
    let mut a = Viewer::attach(&core, &token, &id, None).await;
    a.until_seen("live").await;
    a.resize(100, 30).await;
    a.type_line("stty size").await;
    a.until_output("30 100").await;
    let mut b = Viewer::attach(&core, &token, &id, None).await;
    b.until_seen("live").await;
    b.starts_in_order();
    b.resize(90, 20).await;

    // A leaves: B sets the size now, with its own, and the shell sees it.
    a.ws.close(None).await.unwrap();
    let mine = json!({ "t": "size", "cols": 90, "rows": 20, "mine": true });
    while !b.texts.contains(&mine) {
        b.step().await;
    }
    b.type_line("stty size").await;
    b.until_output("20 90").await;
}

/// A raw `GET` to a streaming route, left open once its 200 head arrived.
async fn stream(core: &str, token: &str, path: &str) -> tokio::net::TcpStream {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let host = core.trim_start_matches("http://");
    let mut socket = tokio::net::TcpStream::connect(host).await.unwrap();
    let request =
        format!("GET {path} HTTP/1.1\r\nHost: {host}\r\nAuthorization: Bearer {token}\r\n\r\n");
    socket.write_all(request.as_bytes()).await.unwrap();
    let mut head = Vec::new();
    while !head.ends_with(b"\r\n\r\n") {
        let mut byte = [0u8; 1];
        socket.read_exact(&mut byte).await.unwrap();
        head.push(byte[0]);
    }
    assert!(
        head.starts_with(b"HTTP/1.1 200"),
        "{}",
        String::from_utf8_lossy(&head)
    );
    socket
}

#[laravel::test]
async fn long_lived_streams_hold_no_database_connection(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner_id) = paired(&app, app::models::Kind::Runner).await;
    let core = serve(&app).await;
    let (_terminals, _machine) = machine(&core, &runner_id, &runner_token);
    until("the machine is online", async || {
        app.get("/api/runners").token(&token).await.json()[0]["online"] == true
    })
    .await;
    let id = open(&app, &token, &runner_id).await;

    // Three times the pool's default of 10, of each kind of long-lived stream.
    let mut open_streams = Vec::new();
    let mut viewers = Vec::new();
    for _ in 0..30 {
        open_streams.push(stream(&core, &token, "/api/events/stream").await);
        open_streams.push(stream(&core, &token, "/api/terminals/lines").await);
        let mut viewer = Viewer::attach(&core, &token, &id, None).await;
        viewer.until_seen("live").await;
        viewers.push(viewer);
    }
    // Requests that need the database still answer at once.
    let answered = tokio::time::timeout(std::time::Duration::from_secs(5), async {
        app.get("/api/devices").token(&token).await.assert_ok();
        app.get("/api/terminals").token(&token).await.assert_ok();
    })
    .await;
    assert!(answered.is_ok(), "a request waited for a pooled connection");
}

fn served() -> Application {
    app::serving(
        app::testing::configure(),
        std::time::Duration::from_millis(100),
    )
    .create()
}

#[laravel::test(app = served)]
async fn core_runs_its_cleanup_by_itself(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (_, runner_id) = paired(&app, app::models::Kind::Runner).await;
    // Ended two hours ago: the cleanup removes it, unprompted.
    let two_hours_ago = laravel::now().timestamp() - 7200.seconds();
    let row = laravel::model::create!(app::models::Terminal {
        id: ainkrad_protocol::ids::TerminalId::generate().to_string(),
        runner_id: runner_id.clone(),
        folder: laravel::db::Json(ainkrad_protocol::api::TerminalFolder::Home),
        title: "Home".to_owned(),
        renamed: false,
        state: app::models::TermState::Ended,
        ended_at: Some(two_hours_ago),
    })
    .await
    .unwrap();
    until("the cleanup removed it", async || {
        app.get(format!("/api/terminals/{}", row.id))
            .token(&token)
            .await
            .status()
            == 404
    })
    .await;
}

#[laravel::test]
async fn a_failed_open_says_why_on_the_attach_socket(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner_id) = paired(&app, app::models::Kind::Runner).await;
    let core = serve(&app).await;
    let (_terminals, _machine) = machine_with(
        &core,
        &runner_id,
        &runner_token,
        std::time::Duration::from_millis(800),
    );
    until("the machine is online", async || {
        app.get("/api/runners").token(&token).await.json()[0]["online"] == true
    })
    .await;
    // A repo server that accepts and never answers: the clone hangs past the limit.
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}/stuck.git", listener.local_addr().unwrap());
    let held = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let holder = std::sync::Arc::clone(&held);
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            holder.lock().unwrap().push(stream);
        }
    });
    let project = app
        .post("/api/projects")
        .token(&token)
        .json(json!({ "name": "stuck", "repo_url": url }))
        .await
        .json();
    let body = json!({ "runner_id": runner_id, "folder": { "kind": "project", "id": project["id"] }, "cols": 80, "rows": 24 });
    let created = app
        .post("/api/terminals")
        .token(&token)
        .json(body)
        .await
        .json();
    let id = created["id"].as_str().unwrap();

    let mut viewer = Viewer::attach(&core, &token, id, None).await;
    let exit = viewer.until_seen("exit").await;
    assert_eq!(exit["reason"], "failed");
    assert!(
        exit["error"].as_str().unwrap().contains("took longer"),
        "{exit}"
    );
    assert_eq!(viewer.until_closed().await, 1000);
    held.lock().unwrap().clear();
}

#[laravel::test]
async fn a_big_paste_echoed_back_keeps_its_viewer(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner_id) = paired(&app, app::models::Kind::Runner).await;
    let core = serve(&app).await;
    let (_terminals, _machine) = machine(&core, &runner_id, &runner_token);
    until("the machine is online", async || {
        app.get("/api/runners").token(&token).await.json()[0]["online"] == true
    })
    .await;
    let id = open(&app, &token, &runner_id).await;
    let mut viewer = Viewer::attach(&core, &token, &id, None).await;
    viewer.until_seen("live").await;
    // A big paste is paced in while the viewer keeps reading, then output floods back faster
    // than one socket can take. `head` swallows exactly the paste (raw, no echo) and exits, so
    // no shell edits a 1 MiB line and no ⌃C is needed (on Linux ⌃C flushes what was typed after
    // it). The paste starts once the terminal is raw (`raw-2`): before that, Linux's line
    // editing throws away what doesn't fit its line.
    let flood = "stty -icanon -echo; echo raw-$((1+1)); head -c 1048576 >/dev/null; stty sane; head -c 4000000 /dev/zero | tr '\\0' y; echo; echo flood-$((2+2))";
    viewer.type_line(flood).await;
    viewer.until_output("raw-2").await;
    viewer
        .type_while_reading(vec![vec![b'x'; 64 * 1024]; 16])
        .await;
    // A burst faster than one socket can take (localhost delivers megabytes in milliseconds)
    // may drop the viewer as fallen behind: like the app, it attaches again after its last byte
    // and carries on, missing nothing.
    let (mut resumed, mut searched) = (0, 0_usize);
    loop {
        // A reset cleared the output: search it from its start again.
        if searched > viewer.out.len() {
            searched = 0;
        }
        let from = searched.saturating_sub("flood-4".len());
        if String::from_utf8_lossy(&viewer.out[from..]).contains("flood-4") {
            break;
        }
        searched = viewer.out.len();
        if viewer.closed == Some(CLOSE_BEHIND) {
            resumed += 1;
            assert!(resumed <= 8, "fell behind again and again");
            viewer = Viewer::attach(&core, &token, &id, Some(viewer.end())).await;
            searched = 0;
            continue;
        }
        viewer.step().await;
    }
    viewer.type_line("echo paste-$((1+1))").await;
    viewer.until_output("paste-2").await;
    assert!(viewer.closed.is_none(), "dropped after the flood");
}
