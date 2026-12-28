//! Ainkrad updating itself. Core looks for a new release once a day (from [`crate::background`])
//! and on Check Now: `latest.json` and its signature, checked against the release key. To install,
//! Core leaves a request in `UPDATE_REQUEST_FILE`; its server's root update service runs
//! `ainkrad core update --latest` and writes how it went beside the request, which Core reads back
//! after the restart. Core itself never runs as root.

use std::fs;
use std::io::Write;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::time::Duration;

use ainkrad_protocol::api::{Release, UpdateRun, UpdateState, Updates};
use ainkrad_update::Manifest;
use laravel::http::client;
use laravel::time::Timestamp;
use serde::{Deserialize, Serialize};

use crate::config::core::Core;
use crate::http::errors::problem;
use crate::models::{Session, State};
use crate::settings;

const AUTO: &str = "updates.auto";
/// The last look, kept across restarts: an update restarts Core.
const LAST: &str = "updates.last";
/// Written by the update service beside the request.
const STATUS: &str = "update-status.json";
/// A run that says "running" for longer than this died with its server.
const STALE_RUN: i64 = 30 * 60;
const DAY: i64 = 86_400;
/// A failed look is tried again after this, not every minute.
const RETRY: i64 = 3600;

/// One daily run at a time: a look can outlast the minute tick (two 30 s downloads).
static DAILY: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

/// One look for a release: when, and the newest release or why there was none.
#[derive(Debug, Serialize, Deserialize)]
struct Look {
    at: Timestamp,
    #[serde(default)]
    release: Option<Release>,
    #[serde(default)]
    error: Option<String>,
}

/// What `GET /api/updates` says.
pub async fn state() -> laravel::Result<Updates> {
    let current = env!("CARGO_PKG_VERSION");
    let last = last().await?;
    Ok(Updates {
        current: current.to_owned(),
        available: last
            .as_ref()
            .and_then(|look| look.release.clone())
            .filter(|release| ainkrad_update::newer(&release.version, current)),
        checked_at: last.as_ref().map(|look| look.at),
        check_error: last.and_then(|look| look.error),
        auto: settings::get(AUTO)
            .await?
            .and_then(|v| v.as_bool())
            .unwrap_or(true),
        installable: request_file().is_some(),
        run: run(),
    })
}

/// Looks for a new release now.
pub async fn check() -> laravel::Result<Updates> {
    let found = fetch().await;
    if let Err(error) = &found {
        tracing::warn!(%error, "couldn't look for a new release");
    }
    let look = Look {
        at: laravel::now().timestamp(),
        release: found.as_ref().ok().map(|manifest| Release {
            version: manifest.version.clone(),
            notes: manifest.notes.clone(),
        }),
        error: found.err(),
    };
    settings::set(LAST, serde_json::to_value(&look).map_err(failed)?).await?;
    state().await
}

/// Asks the server's update service to install the newer release.
pub async fn install() -> laravel::Result<Updates> {
    let Some(request) = request_file() else {
        return Err(problem(
            409,
            "This Core's server can't update itself. Update it there: sudo ainkrad core update --latest",
        ));
    };
    let now = state().await?;
    if now
        .run
        .as_ref()
        .is_some_and(|run| run.state == UpdateState::Running)
    {
        return Err(problem(409, "Core is updating already."));
    }
    let Some(release) = now.available else {
        return Err(problem(409, "Core is the newest release."));
    };
    let running = UpdateRun {
        state: UpdateState::Running,
        version: release.version,
        step: Some("start the update".to_owned()),
        error: None,
        at: laravel::now().timestamp(),
    };
    let status = status_file(&request);
    put(&status, &serde_json::to_vec(&running).map_err(failed)?)?;
    if let Err(error) = put(&request, b"{}") {
        // Nothing will run: a "running" left behind would hold off every try for half an hour.
        let _ = fs::remove_file(&status);
        return Err(error);
    }
    tracing::info!(version = %running.version, "asked the update service for a new release");
    state().await
}

/// Turns automatic updates on or off.
pub async fn set_auto(on: bool) -> laravel::Result<Updates> {
    settings::set(AUTO, serde_json::Value::Bool(on)).await?;
    state().await
}

/// From Core's minute tick: the daily look when it is due, then the install when updates are
/// automatic and no AI Session is busy. On its own task, so the tick goes on.
pub fn tick() {
    if laravel::config().section::<Core>().updates_url.is_empty() {
        return;
    }
    laravel::task::spawn(async {
        let Ok(_one) = DAILY.try_lock() else {
            return;
        };
        if let Err(error) = daily().await {
            tracing::warn!(%error, "the daily update didn't run");
        }
    });
}

/// The look when it is due, then the install when it can run on its own: every minute, so a release
/// found earlier installs soon after updates are turned on, or once the AI Sessions finish.
async fn daily() -> laravel::Result<()> {
    let last = last()
        .await?
        .map(|look| (look.at.as_second(), look.error.is_none()));
    let now = if due(laravel::now().timestamp().as_second(), last) {
        check().await?
    } else {
        state().await?
    };
    if on_its_own(&now) && quiet().await? {
        install().await?;
    }
    Ok(())
}

/// Automatic, installable and newer, not running already, and not a release that failed here: that
/// one waits for Try Again, or it would back up, fail and roll back every minute.
fn on_its_own(now: &Updates) -> bool {
    let Some(release) = &now.available else {
        return false;
    };
    let busy_or_failed = now.run.as_ref().is_some_and(|run| {
        run.state == UpdateState::Running
            || (run.state == UpdateState::Failed && run.version == release.version)
    });
    now.auto && now.installable && !busy_or_failed
}

/// No AI Session is starting, working or asking.
async fn quiet() -> laravel::Result<bool> {
    Ok(!Session::query()
        .filter(Session::state.is_in(State::BUSY))
        .exists()
        .await?)
}

/// Due with no look yet, a day after a good one, or an hour after a failed one.
fn due(now: i64, last: Option<(i64, bool)>) -> bool {
    match last {
        None => true,
        Some((at, ok)) => now - at >= if ok { DAY } else { RETRY },
    }
}

async fn last() -> laravel::Result<Option<Look>> {
    Ok(settings::get(LAST)
        .await?
        .and_then(|value| serde_json::from_value(value).ok()))
}

/// The newest release's manifest, once its signature checks out.
async fn fetch() -> Result<Manifest, String> {
    let (url, key) = {
        let config = laravel::config();
        let core = config.section::<Core>();
        (
            core.updates_url.trim_end_matches('/').to_owned(),
            core.update_key.clone(),
        )
    };
    if url.is_empty() {
        return Err("No release address is set (UPDATES_URL).".to_owned());
    }
    let json = download(&format!("{url}/latest.json")).await?;
    let signature = download(&format!("{url}/latest.json.sig")).await?;
    let key = if cfg!(debug_assertions) && !key.is_empty() {
        &key
    } else {
        ainkrad_update::RELEASE_KEY
    };
    Manifest::verify_with(key, &json, &String::from_utf8_lossy(&signature))
        .map_err(|error| error.to_string())
}

async fn download(url: &str) -> Result<Vec<u8>, String> {
    let response = client::get(url)
        .timeout(Duration::from_secs(30))
        .await
        .map_err(|error| format!("The release couldn't be reached: {error}"))?;
    if !response.successful() {
        return Err(format!(
            "The release answered {}.",
            response.status().as_u16()
        ));
    }
    Ok(response.bytes().to_vec())
}

/// The request's file, when this Core's server is set up for it: the setting is there, and so is
/// its folder.
fn request_file() -> Option<PathBuf> {
    let path = PathBuf::from(&laravel::config().section::<Core>().update_request_file);
    path.parent()
        .is_some_and(|dir| dir.is_dir())
        .then_some(path)
}

fn status_file(request: &Path) -> PathBuf {
    request.with_file_name(STATUS)
}

/// The last update on this server. One that has said "running" for too long died with it.
fn run() -> Option<UpdateRun> {
    let text = fs::read(status_file(&request_file()?)).ok()?;
    let mut run: UpdateRun = serde_json::from_slice(&text).ok()?;
    let age = laravel::now().timestamp().as_second() - run.at.as_second();
    if run.state == UpdateState::Running && age > STALE_RUN {
        run.state = UpdateState::Failed;
        run.step = None;
        run.error = Some("The update stopped without saying how it went. Check: sudo journalctl -u ainkrad-update".to_owned());
    }
    Some(run)
}

/// Written whole, then moved into place: the path unit fires on the rename, never on half a file.
fn put(path: &Path, bytes: &[u8]) -> laravel::Result<()> {
    let temp = path.with_extension("tmp");
    let mut out = fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o644)
        .open(&temp)
        .map_err(failed)?;
    out.write_all(bytes).map_err(failed)?;
    drop(out);
    fs::rename(&temp, path).map_err(failed)
}

fn failed(error: impl std::fmt::Display) -> laravel::Error {
    laravel::Error::msg(format!("Couldn't ask for the update: {error}"))
}

#[cfg(test)]
mod tests {
    use ainkrad_protocol::api::{Release, UpdateRun, UpdateState, Updates};

    use super::{DAY, RETRY, due, on_its_own};

    #[test]
    fn looks_daily_and_retries_hourly() {
        assert!(due(0, None));
        assert!(!due(DAY - 1, Some((0, true))));
        assert!(due(DAY, Some((0, true))));
        assert!(!due(RETRY - 1, Some((0, false))));
        assert!(due(RETRY, Some((0, false))));
    }

    #[test]
    fn installs_on_its_own_only_what_can_and_never_twice() {
        let run = |state, version: &str| {
            Some(UpdateRun {
                state,
                version: version.into(),
                step: None,
                error: None,
                at: laravel::time::Timestamp::UNIX_EPOCH,
            })
        };
        let ready = Updates {
            current: "0.1.0".into(),
            available: Some(Release {
                version: "0.1.1".into(),
                notes: String::new(),
            }),
            checked_at: None,
            check_error: None,
            auto: true,
            installable: true,
            run: None,
        };
        assert!(on_its_own(&ready));
        assert!(!on_its_own(&Updates {
            auto: false,
            ..ready.clone()
        }));
        assert!(!on_its_own(&Updates {
            installable: false,
            ..ready.clone()
        }));
        assert!(!on_its_own(&Updates {
            available: None,
            ..ready.clone()
        }));
        assert!(!on_its_own(&Updates {
            run: run(UpdateState::Running, "0.1.1"),
            ..ready.clone()
        }));
        assert!(!on_its_own(&Updates {
            run: run(UpdateState::Failed, "0.1.1"),
            ..ready.clone()
        }));
        assert!(
            on_its_own(&Updates {
                run: run(UpdateState::Failed, "0.1.0"),
                ..ready.clone()
            }),
            "a newer release after a failure"
        );
        assert!(on_its_own(&Updates {
            run: run(UpdateState::Done, "0.1.0"),
            ..ready
        }));
    }
}
