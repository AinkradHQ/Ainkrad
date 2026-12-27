//! Machines updating to Core's version. Core updates first; each linked machine is then checked
//! shortly after it links and hourly, and one on an older version is asked to update when updates
//! are automatic. Update Now asks at once (`POST /api/runners/{device}/update`). The machine
//! downloads its own build, checks it against the release key, swaps it in when no AI Session runs
//! there, and restarts; its next hello carries the new version.

use std::time::Duration;

use ainkrad_protocol::api::{MachineUpdate, MachineUpdateState};
use ainkrad_protocol::link::Down;

use crate::config::core::Core;
use crate::http::errors::problem;
use crate::hub::Hub;
use crate::models::Device;

/// How long after it links a machine is first checked: once it has said what it runs.
pub const FIRST_CHECK: Duration = Duration::from_secs(60);
/// How often a linked machine is checked after that.
pub const CHECK_EVERY: Duration = Duration::from_secs(3600);

/// The update `runner` should be asked for on its own: it is behind Core, updates are automatic,
/// and it isn't on one already (a failed one waits for Update Now).
pub async fn due(runner: &str) -> laravel::Result<Option<Down>> {
    let Some(device) = Device::find(runner).await? else {
        return Ok(None);
    };
    if !behind(&device) || !crate::updates::state().await?.auto {
        return Ok(None);
    }
    let asked = device
        .to_runner(true)
        .update
        .is_some_and(|update| update.version == CORE);
    Ok((!asked).then(|| frame(false)))
}

/// Update Now: asks the linked machine to update to Core's version; with `now`, without waiting
/// for its AI Sessions.
pub async fn ask(device: &Device, now: bool) -> laravel::Result<()> {
    if !behind(device) {
        return Err(problem(409, "This machine is on Core's version already."));
    }
    let hub = laravel::resolve::<Hub>().await?;
    if !hub.send(&device.id, frame(now)).await {
        return Err(problem(503, "That machine isn't connected."));
    }
    let waiting = MachineUpdate {
        state: if now {
            MachineUpdateState::Installing
        } else {
            MachineUpdateState::Waiting
        },
        version: CORE.to_owned(),
        error: None,
    };
    crate::hub::update_state(&device.id, waiting).await
}

const CORE: &str = env!("CARGO_PKG_VERSION");

/// On an older version than Core's.
fn behind(device: &Device) -> bool {
    device
        .version
        .as_deref()
        .is_some_and(|version| ainkrad_update::newer(CORE, version))
}

fn frame(now: bool) -> Down {
    Down::RunnerUpdate {
        version: CORE.to_owned(),
        url: release_url(&laravel::config().section::<Core>().updates_url, CORE),
        now,
    }
}

/// Core's own release, not the newest: machines follow Core, which updates first. GitHub's
/// `…/releases/latest/download` becomes `…/releases/download/v<version>`; any other folder (a
/// mirror, a test release) is used as it is.
fn release_url(updates_url: &str, version: &str) -> String {
    let url = updates_url.trim_end_matches('/');
    match url.strip_suffix("/releases/latest/download") {
        Some(repo) => format!("{repo}/releases/download/v{version}"),
        None => url.to_owned(),
    }
}

#[cfg(test)]
mod tests {
    use super::release_url;

    #[test]
    fn machines_get_core_s_own_release() {
        assert_eq!(
            release_url(
                "https://github.com/AinkradHQ/Ainkrad/releases/latest/download",
                "0.2.0"
            ),
            "https://github.com/AinkradHQ/Ainkrad/releases/download/v0.2.0"
        );
        assert_eq!(
            release_url("https://mirror.test/r/", "0.2.0"),
            "https://mirror.test/r"
        );
    }
}
