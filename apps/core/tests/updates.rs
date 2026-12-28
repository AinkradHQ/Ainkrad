//! Ainkrad updating itself (`/api/updates`): the signed release Core finds, the request it leaves
//! for its server's update service, and how the run is read back. The service itself, as root,
//! is `ainkrad core update --latest`; the whole round trip runs on a test server.
#![allow(clippy::unwrap_used)]

use std::path::{Path, PathBuf};
use std::sync::LazyLock;
use std::sync::atomic::{AtomicUsize, Ordering};

use app::models::Kind;
use laravel::http::client;
use laravel::testing::prelude::*;

#[path = "support/terminals.rs"]
mod terminals;
use terminals::paired;

const URL: &str = "https://releases.test/download";

static NEXT: AtomicUsize = AtomicUsize::new(0);

/// An empty folder of its own, inside the build folder.
fn scratch() -> PathBuf {
    let n = NEXT.fetch_add(1, Ordering::Relaxed);
    let dir =
        Path::new(env!("CARGO_TARGET_TMPDIR")).join(format!("updates-{}-{n}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

/// The tests' release key: its private half and its public half.
static KEY: LazyLock<(String, String)> = LazyLock::new(|| ainkrad_update::new_key().unwrap());

/// Core trusting the tests' key, on a server without the update service.
fn trusting() -> Application {
    app::testing::configure()
        .with_env("UPDATES_URL", URL)
        .with_env("UPDATE_KEY", &KEY.1)
        .create()
}

/// [`trusting`], on a server with the update service: its request file in a folder of its own.
fn installable() -> Application {
    let file = scratch().join("update-request.json");
    app::testing::configure()
        .with_env("UPDATES_URL", URL)
        .with_env("UPDATE_KEY", &KEY.1)
        .with_env("UPDATE_REQUEST_FILE", file.to_str().unwrap())
        .create()
}

/// Release `version` served at [`URL`], signed with `key`.
fn serving(key: &str, version: &str) -> client::HttpFake {
    let manifest = ainkrad_update::from_sums(version, 1, "Faster.", "");
    let json = serde_json::to_string(&manifest).unwrap();
    let signature = ainkrad_update::sign(key, json.as_bytes()).unwrap();
    client::fake()
        .with("releases.test/download/latest.json.sig", signature)
        .with("releases.test/download/latest.json", json)
}

/// The update request file of this app.
fn request_file() -> PathBuf {
    PathBuf::from(
        &laravel::config()
            .section::<app::config::core::Core>()
            .update_request_file,
    )
}

#[laravel::test(app = trusting)]
async fn a_signed_newer_release_is_available(app: Application) {
    let _http = serving(&KEY.0, "99.0.0");
    let (token, _) = paired(&app, Kind::App).await;

    let before = app.get("/api/updates").token(&token).await;
    before.assert_ok();
    let before = before.json();
    assert_eq!(before["current"], env!("CARGO_PKG_VERSION"));
    assert_eq!(before["auto"], true, "automatic is the default");
    assert_eq!(before["installable"], false);
    assert!(before.get("available").is_none() && before.get("checked_at").is_none());

    let looked = app.post("/api/updates/check").token(&token).await;
    looked.assert_ok();
    let looked = looked.json();
    assert_eq!(
        looked["available"],
        json!({ "version": "99.0.0", "notes": "Faster." })
    );
    assert!(looked["checked_at"].is_string());
    // Kept: an update restarts Core, and the app still knows after.
    assert_eq!(
        app.get("/api/updates").token(&token).await.json()["available"]["version"],
        "99.0.0"
    );
}

#[laravel::test(app = trusting)]
async fn a_release_signed_with_another_key_is_never_offered(app: Application) {
    let (other, _) = ainkrad_update::new_key().unwrap();
    let _http = serving(&other, "99.0.0");
    let (token, _) = paired(&app, Kind::App).await;

    let looked = app.post("/api/updates/check").token(&token).await.json();
    assert!(looked.get("available").is_none());
    assert!(
        looked["check_error"]
            .as_str()
            .unwrap()
            .contains("release key"),
        "{looked}"
    );
}

#[laravel::test(app = installable)]
async fn the_same_or_an_older_release_is_nothing_to_install(app: Application) {
    let file = request_file();
    let _http = serving(&KEY.0, env!("CARGO_PKG_VERSION"));
    let (token, _) = paired(&app, Kind::App).await;

    assert!(
        app.post("/api/updates/check")
            .token(&token)
            .await
            .json()
            .get("available")
            .is_none()
    );
    let install = app.post("/api/updates").token(&token).await;
    install.assert_status(409);
    assert!(
        install.json()["error"]["message"]
            .as_str()
            .unwrap()
            .contains("newest")
    );
    assert!(!file.exists());
}

#[laravel::test(app = trusting)]
async fn automatic_updates_turn_off_and_stay_off(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let off = app
        .patch("/api/updates")
        .token(&token)
        .json(json!({ "auto": false }))
        .await;
    off.assert_ok();
    assert_eq!(off.json()["auto"], false);
    assert_eq!(
        app.get("/api/updates").token(&token).await.json()["auto"],
        false
    );
    app.patch("/api/updates")
        .token(&token)
        .json(json!({}))
        .await
        .assert_status(422);
}

#[laravel::test(app = trusting)]
async fn a_server_without_the_update_service_says_how_to_update_there(app: Application) {
    let _http = serving(&KEY.0, "99.0.0");
    let (token, _) = paired(&app, Kind::App).await;
    app.post("/api/updates/check")
        .token(&token)
        .await
        .assert_ok();

    let install = app.post("/api/updates").token(&token).await;
    install.assert_status(409);
    let message = install.json()["error"]["message"]
        .as_str()
        .unwrap()
        .to_owned();
    assert!(
        message.contains("sudo ainkrad core update --latest"),
        "{message}"
    );
}

#[laravel::test(app = installable)]
async fn install_leaves_one_request_and_shows_the_run(app: Application) {
    let file = request_file();
    let dir = file.parent().unwrap().to_owned();
    let _http = serving(&KEY.0, "99.0.0");
    let (token, _) = paired(&app, Kind::App).await;
    app.post("/api/updates/check")
        .token(&token)
        .await
        .assert_ok();

    let asked = app.post("/api/updates").token(&token).await;
    asked.assert_status(202);
    let asked = asked.json();
    assert_eq!(asked["installable"], true);
    assert_eq!(asked["run"]["state"], "running");
    assert_eq!(asked["run"]["version"], "99.0.0");
    assert!(
        file.exists(),
        "the update service's path unit fires on this file"
    );
    assert!(
        !dir.join("update-request.tmp").exists(),
        "written whole, then moved into place"
    );

    let again = app.post("/api/updates").token(&token).await;
    again.assert_status(409);
    assert!(
        again.json()["error"]["message"]
            .as_str()
            .unwrap()
            .contains("updating already")
    );

    // The service writes how it went; Core reads it back after its restart.
    let failed = json!({ "state": "failed", "version": "99.0.0", "error": "Core 99.0.0 didn't come up.", "at": "2026-12-27T10:00:00Z" });
    std::fs::write(dir.join("update-status.json"), failed.to_string()).unwrap();
    assert_eq!(
        app.get("/api/updates").token(&token).await.json()["run"],
        failed
    );
}

#[laravel::test(app = installable)]
async fn a_run_that_stopped_saying_running_long_ago_failed(app: Application) {
    let dir = request_file().parent().unwrap().to_owned();
    let (token, _) = paired(&app, Kind::App).await;
    let stuck = json!({ "state": "running", "version": "99.0.0", "step": "back up the database", "at": "2026-01-01T00:00:00Z" });
    std::fs::write(dir.join("update-status.json"), stuck.to_string()).unwrap();

    let run = &app.get("/api/updates").token(&token).await.json()["run"];
    assert_eq!(run["state"], "failed");
    assert!(run.get("step").is_none());
    assert!(
        run["error"]
            .as_str()
            .unwrap()
            .contains("journalctl -u ainkrad-update")
    );
}

#[laravel::test(app = trusting)]
async fn only_apps_see_updates(app: Application) {
    let (runner, _) = paired(&app, Kind::Runner).await;
    app.get("/api/updates")
        .token(&runner)
        .await
        .assert_status(401);
    app.get("/api/updates").await.assert_status(401);
}
