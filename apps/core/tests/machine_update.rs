//! Machines following Core to its version: Update Now, the machine's reports, and the gate on a
//! machine whose API is older than Core's. The machine's own download and swap are in the runner.
#![allow(clippy::unwrap_used)]

use std::time::Duration;

use ainkrad_protocol::api::{MachineUpdate, MachineUpdateState};
use ainkrad_protocol::link::{Down, Up};
use ainkrad_runner::link::{self, Backoff};
use ainkrad_runner::state::Credentials;
use laravel::testing::prelude::*;
use tokio::sync::mpsc;
use tokio::time::timeout;

#[path = "support/terminals.rs"]
mod terminals;
use terminals::{paired, serve, until};

const FAST: Backoff = Backoff {
    min: Duration::from_millis(20),
    max: Duration::from_millis(100),
};
const CORE: &str = env!("CARGO_PKG_VERSION");

/// A linked machine on `version`, speaking `api`: the frames Core sends it, and its way to Core.
async fn linked(
    app: &Application,
    version: &'static str,
    api: Option<u32>,
) -> (String, mpsc::Receiver<Down>, mpsc::Sender<Up>) {
    let (token, id) = paired(app, app::models::Kind::Runner).await;
    let credentials = Credentials {
        core_url: serve(app).await,
        device_id: id.clone().into(),
        token,
        fingerprint: None,
    };
    let (down, mut from_core) = mpsc::channel(8);
    let (to_core, up) = mpsc::channel(8);
    let hello = move || Up::Hello {
        version: version.into(),
        platform: "linux-arm64".into(),
        agents: vec![],
        sessions: vec![],
        slots: None,
        memory_mb: None,
        tools: None,
        renews_github: None,
        terminals: vec![],
        api,
        update: None,
    };
    laravel::task::spawn(async move { link::run(&credentials, hello, down, up, FAST).await });
    let welcome = timeout(Duration::from_secs(5), from_core.recv())
        .await
        .unwrap()
        .unwrap();
    assert!(matches!(welcome, Down::Welcome { .. }));
    (id, from_core, to_core)
}

async fn runner(app: &Application, token: &str, id: &str) -> serde_json::Value {
    let all = app.get("/api/runners").token(token).await.json();
    all.as_array()
        .unwrap()
        .iter()
        .find(|r| r["id"] == id)
        .unwrap()
        .clone()
}

#[laravel::test]
async fn update_now_asks_the_machine_and_shows_what_it_says(app: Application) {
    // A time finer than Postgres keeps, as the real clock's is.
    app.travel_to(
        "2026-12-27T14:49:25.591543225Z"
            .parse::<laravel::time::Timestamp>()
            .unwrap(),
    );
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (id, mut from_core, to_core) = linked(&app, "0.0.1", None).await;

    let asked = app
        .post(format!("/api/runners/{id}/update"))
        .token(&token)
        .json(json!({ "now": true }))
        .await;
    asked.assert_status(202);
    // The machine says how it goes: Core shows nothing until it does.
    assert!(asked.json().get("update").is_none());
    let frame = timeout(Duration::from_secs(5), from_core.recv())
        .await
        .unwrap()
        .unwrap();
    let Down::RunnerUpdate { version, now, .. } = frame else {
        panic!("{frame:?}");
    };
    assert_eq!((version.as_str(), now), (CORE, true));

    let installing = MachineUpdate {
        state: MachineUpdateState::Installing,
        version: CORE.into(),
        error: None,
    };
    to_core.send(Up::RunnerUpdate(installing)).await.unwrap();
    until("the machine's state is shown", async || {
        runner(&app, &token, &id).await["update"]["state"] == "installing"
    })
    .await;

    let failed = MachineUpdate {
        state: MachineUpdateState::Failed,
        version: CORE.into(),
        error: Some("The release isn't signed with Ainkrad's release key".into()),
    };
    to_core.send(Up::RunnerUpdate(failed)).await.unwrap();
    until("the failure is shown", async || {
        runner(&app, &token, &id).await["update"]["state"] == "failed"
    })
    .await;

    // The app keeps the copy with the newer `last_seen_at`: the hello's event and the update's, read back from the
    // database, must agree on it, or the app drops the update as older.
    let events = app.get("/api/events").token(&token).await.json();
    let seen: Vec<String> = events
        .as_array()
        .unwrap()
        .iter()
        .filter(|event| event["kind"] == "runner.online" && event["subject"] == id.as_str())
        .map(|event| event["data"]["last_seen_at"].as_str().unwrap().to_owned())
        .collect();
    assert!(seen.len() >= 3, "{seen:?}");
    let times: Vec<laravel::time::Timestamp> = seen.iter().map(|at| at.parse().unwrap()).collect();
    assert!(
        times.windows(2).all(|pair| pair[0] <= pair[1]),
        "last_seen_at went back: {seen:?}"
    );
}

#[laravel::test]
async fn a_machine_on_core_s_version_has_nothing_to_install(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (id, _from_core, _to_core) = linked(&app, CORE, None).await;
    let asked = app
        .post(format!("/api/runners/{id}/update"))
        .token(&token)
        .json(json!({}))
        .await;
    asked.assert_status(409);
    assert!(runner(&app, &token, &id).await.get("update").is_none());
}

#[laravel::test]
async fn an_offline_machine_can_t_be_asked(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (_, id) = paired(&app, app::models::Kind::Runner).await;
    let mut device = app::models::Device::find(&id).await.unwrap().unwrap();
    laravel::model::update!(device {
        version: Some("0.0.1".to_owned())
    })
    .await
    .unwrap();
    app.post(format!("/api/runners/{id}/update"))
        .token(&token)
        .json(json!({}))
        .await
        .assert_status(503);
}

#[laravel::test]
async fn a_machine_speaking_an_older_api_is_outdated(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (old, _a, _b) = linked(&app, "0.0.1", Some(0)).await;
    let (unsaid, _c, _d) = linked(&app, "0.0.1", None).await;
    assert_eq!(runner(&app, &token, &old).await["outdated"], true);
    // Machines from before the API was said speak API 1, Core's.
    assert!(
        runner(&app, &token, &unsaid)
            .await
            .get("outdated")
            .is_none()
    );
}
