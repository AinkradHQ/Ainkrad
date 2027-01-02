//! Terminals at the edges: a paused job, a removed machine, a warning across a Core restart,
//! an exit while the link was down, and names with control characters.
#![allow(clippy::unwrap_used)]

use ainkrad_protocol::link::term;
use laravel::testing::prelude::*;

#[path = "support/terminals.rs"]
mod support;
use support::*;

/// Core on a port, a linked machine and one terminal: (app token, runner id, terminal id).
async fn running(
    app: &Application,
) -> (
    String,
    String,
    String,
    String,
    ainkrad_runner::terminal::Terminals,
) {
    let (token, _) = paired(app, app::models::Kind::App).await;
    let (runner_token, runner_id) = paired(app, app::models::Kind::Runner).await;
    let core = serve(app).await;
    let (terminals, machine_task) = machine(&core, &runner_id, &runner_token);
    std::mem::forget(machine_task); // lives for the test
    until("the machine is online", async || {
        app.get("/api/runners").token(&token).await.json()[0]["online"] == true
    })
    .await;
    let id = open(app, &token, &runner_id).await;
    until("it runs", async || !terminals.marks().is_empty()).await;
    (token, runner_id, id, core, terminals)
}

#[laravel::test]
async fn a_stopped_job_shows_as_paused_until_fg(app: Application) {
    let (token, _, id, core, _terminals) = running(&app).await;
    let mut viewer = Viewer::attach(&core, &token, &id, None).await;
    viewer.until_seen("live").await;
    // The terminal echoes a typed line before the shell starts it: wait for the job itself to
    // print (the echo holds `st%s` and `arted` apart), so TSTP reaches the job, not the shell.
    viewer
        .type_line("sh -c 'printf \"st%s\\n\" arted; exec sleep 47151'")
        .await;
    viewer.until_output("started").await;
    app.post(format!("/api/terminals/{id}/signal"))
        .token(&token)
        .json(json!({ "signal": "TSTP" }))
        .await
        .assert_status(204);
    until("paused", async || {
        terminal(&app, &token, &id).await["paused"] == true
    })
    .await;
    viewer.type_line("fg").await;
    until("resumed", async || {
        terminal(&app, &token, &id).await.get("paused").is_none()
    })
    .await;
    let events = app
        .get("/api/events")
        .token(&token)
        .await
        .json()
        .to_string();
    assert!(!events.contains("paused"), "paused is never in an event");
}

#[laravel::test]
async fn ending_if_idle_keeps_a_busy_shell_and_ends_an_idle_one(app: Application) {
    let (token, _, id, core, _terminals) = running(&app).await;
    let mut viewer = Viewer::attach(&core, &token, &id, None).await;
    viewer.until_seen("live").await;
    viewer
        .type_line("sh -c 'printf \"st%s\\n\" arted; exec sleep 47152' &")
        .await;
    viewer.until_output("started").await;
    let ask = async || {
        app.post(format!("/api/terminals/{id}/end-if-idle"))
            .token(&token)
            .await
            .assert_status(200)
            .json()["state"]
            .clone()
    };
    // Past the quiet the machine wants after typing, so only the job can keep it.
    tokio::time::sleep(std::time::Duration::from_millis(2100)).await;
    assert_eq!(ask().await, "running", "a background job keeps it");
    viewer.type_line("kill %1; wait").await;
    until("idle, so ended", async || ask().await == "ended").await;
    assert_eq!(terminal(&app, &token, &id).await["reason"], "ended");
}

#[laravel::test]
async fn removing_a_machine_ends_its_terminals(app: Application) {
    let (token, runner_id, id, _core, _terminals) = running(&app).await;
    app.delete(format!("/api/devices/{runner_id}"))
        .token(&token)
        .await
        .assert_status(204);
    let gone = terminal(&app, &token, &id).await;
    assert_eq!(
        (&gone["state"], &gone["reason"]),
        (&json!("ended"), &json!("machine_removed"))
    );
}

#[laravel::test]
async fn a_warning_from_before_a_core_restart_clears_once_busy(app: Application) {
    let (token, runner_id, id, _core, terminals) = running(&app).await;
    // As after a restart: the row holds a warning this Core never gave.
    let mut row = app::models::Terminal::find(&id).await.unwrap().unwrap();
    let soon = Some(laravel::now().timestamp() + 60.seconds());
    laravel::model::update!(row { closes_at: soon })
        .await
        .unwrap();
    // The machine says hello again (what a Core restart brings).
    app::terminals::on_hello(&runner_id, &terminals.marks())
        .await
        .unwrap();
    // Busy (it was just opened): the sweep takes the warning back instead of closing it.
    app::terminals::sweep_with(app::terminals::Limits::default())
        .await
        .unwrap();
    let after = terminal(&app, &token, &id).await;
    assert!(
        after["closes_at"].is_null() && after["state"] == "running",
        "{after}"
    );
}

#[laravel::test]
async fn an_exit_from_while_the_link_was_down_is_kept(app: Application) {
    let (token, runner_id, id, _core, _terminals) = running(&app).await;
    // The new link's hello came first, without it: ended as restarted…
    app::terminals::on_hello(&runner_id, &[]).await.unwrap();
    assert_eq!(
        terminal(&app, &token, &id).await["reason"],
        "machine_restarted"
    );
    // …then the exit the machine kept while it was away.
    let exit = term::Exit {
        term_id: id.clone().into(),
        reason: ainkrad_protocol::api::EndReason::Exited,
        code: Some(7),
        signal: None,
        error: None,
    };
    app::terminals::exited(&runner_id, exit).await.unwrap();
    let ended = terminal(&app, &token, &id).await;
    assert_eq!(
        (&ended["reason"], &ended["exit_code"]),
        (&json!("exited"), &json!(7))
    );
}

#[laravel::test]
async fn names_with_control_characters_are_refused(app: Application) {
    let (token, runner_id, id, _core, _terminals) = running(&app).await;
    app.patch(format!("/api/terminals/{id}"))
        .token(&token)
        .json(json!({ "title": "evil\u{1b}[2J" }))
        .await
        .assert_status(422);
    let body = json!({ "runner_id": runner_id, "folder": { "kind": "home" }, "cols": 80, "rows": 24, "title": "a\nb" });
    app.post("/api/terminals")
        .token(&token)
        .json(body)
        .await
        .assert_status(422);
}
