//! The machine updating itself when Core asks ([`Down::RunnerUpdate`](ainkrad_protocol::link::Down)):
//! its build of Core's version is downloaded and checked against the release key, unpacked beside
//! this binary and tried, then swapped in once no AI Session runs here (at once when asked "now").
//! The machine then stops with [`Error::Updated`], and its service starts the new binary.
//! A machine inside the Mac app is the app's to update: it only says so.

use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use ainkrad_protocol::api::{MachineUpdate, MachineUpdateState, SessionState};
use ainkrad_protocol::link::Up;
use tokio::sync::{Notify, mpsc};

use crate::outbox::Outbox;
use crate::release;

/// One update at a time; a second ask only can make the waiting one go now.
static RUNNING: AtomicBool = AtomicBool::new(false);
static NOW: AtomicBool = AtomicBool::new(false);
/// The last state said to Core, said again in every hello (`state`).
static STATE: Mutex<Option<MachineUpdate>> = Mutex::new(None);
/// Told once the new binary is in place: the machine stops for its service to restart it.
pub(crate) static RESTART: Notify = Notify::const_new();
/// How often a waiting update looks whether the AI Sessions here are done.
const QUIET_CHECK: Duration = Duration::from_secs(10);

/// The update this machine is on, for its hello.
pub(crate) fn state() -> Option<MachineUpdate> {
    STATE
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .clone()
}

/// Starts the update Core asked for, unless one runs already.
pub(crate) fn start(
    version: String,
    url: String,
    now: bool,
    up: mpsc::Sender<Up>,
    outbox: Arc<Outbox>,
) {
    if now {
        NOW.store(true, Ordering::SeqCst);
    }
    if RUNNING.swap(true, Ordering::SeqCst) {
        return;
    }
    tokio::spawn(async move {
        let say = |state, error| {
            let up = up.clone();
            let update = MachineUpdate {
                state,
                version: version.clone(),
                error,
            };
            *STATE
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(update.clone());
            async move {
                let _ = up.send(Up::RunnerUpdate(update)).await;
            }
        };
        let result = install(&version, &url, &outbox, &say).await;
        if let Err(error) = result {
            tracing::warn!(%error, "the update didn't go in");
            say(MachineUpdateState::Failed, Some(error)).await;
            NOW.store(false, Ordering::SeqCst);
            RUNNING.store(false, Ordering::SeqCst);
        }
    });
}

async fn install<F, Fut>(version: &str, url: &str, outbox: &Outbox, say: &F) -> Result<(), String>
where
    F: Fn(MachineUpdateState, Option<String>) -> Fut,
    Fut: std::future::Future<Output = ()>,
{
    // The file itself, not a link to it: a link replaced by the new binary would stop being a link.
    let exe = std::env::current_exe()
        .and_then(std::fs::canonicalize)
        .map_err(|error| format!("This machine can't find its own binary: {error}"))?;
    if exe.to_string_lossy().contains("/Cellar/") {
        return Err(
            "Homebrew installed this machine: update it with brew upgrade ainkrad.".to_owned(),
        );
    }
    if in_app(&exe) {
        say(MachineUpdateState::WithApp, None).await;
        RUNNING.store(false, Ordering::SeqCst);
        return Ok(());
    }
    let (version_owned, url_owned, exe_owned) = (version.to_owned(), url.to_owned(), exe.clone());
    let new = tokio::task::spawn_blocking(move || unpack(&version_owned, &url_owned, &exe_owned))
        .await
        .map_err(|_| "The download stopped unexpectedly.".to_owned())??;
    let mut said = false;
    while !NOW.load(Ordering::SeqCst) && busy(outbox) {
        if !said {
            say(MachineUpdateState::Waiting, None).await;
            said = true;
        }
        tokio::time::sleep(QUIET_CHECK).await;
    }
    say(MachineUpdateState::Installing, None).await;
    std::fs::rename(&new, &exe).map_err(|error| {
        let _ = std::fs::remove_file(&new);
        format!("The new version couldn't be put in place: {error}")
    })?;
    tracing::info!(%version, "updated; stopping for the service to start the new version");
    RESTART.notify_one();
    Ok(())
}

/// Inside an app bundle: the app updates it (and its signature covers it).
fn in_app(exe: &Path) -> bool {
    exe.to_string_lossy().contains(".app/Contents/")
}

/// An AI Session here is starting, working or asking.
fn busy(outbox: &Outbox) -> bool {
    outbox.marks().iter().any(|mark| {
        matches!(
            mark.state,
            SessionState::Starting | SessionState::Working | SessionState::Asking
        )
    })
}

/// This computer's build of `version`, checked and tried, beside `exe` (so the swap is one rename).
fn unpack(version: &str, url: &str, exe: &Path) -> Result<PathBuf, String> {
    let manifest = release::latest(url)?;
    if manifest.version != version {
        return Err(format!(
            "The release there is {}, not {version}.",
            manifest.version
        ));
    }
    let name = release::asset().ok_or("There is no build for this computer.")?;
    let bytes = release::fetch(url, &manifest, &name)?;
    let dir = exe.parent().ok_or("This machine's binary has no folder.")?;
    let folder = dir.join(format!(".update-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&folder);
    std::fs::create_dir_all(&folder).map_err(|error| format!("{}: {error}", folder.display()))?;
    let result = (|| {
        let tarball = folder.join(&name);
        std::fs::write(&tarball, bytes)
            .map_err(|error| format!("{}: {error}", tarball.display()))?;
        let unpacked = Command::new("tar")
            .arg("-xzf")
            .arg(&tarball)
            .arg("-C")
            .arg(&folder)
            .arg("ainkrad")
            .status()
            .map_err(|error| format!("tar didn't run: {error}"))?;
        let binary = folder.join("ainkrad");
        if !unpacked.success() || !binary.is_file() {
            return Err("The download has no ainkrad in it.".to_owned());
        }
        let said = Command::new(&binary)
            .arg("--version")
            .output()
            .map_err(|error| format!("The new version doesn't run here: {error}"))?;
        // The exact word: "0.1.1" is in "0.1.10" too.
        if !String::from_utf8_lossy(&said.stdout)
            .split_whitespace()
            .any(|word| word == version)
        {
            return Err(format!("The new binary isn't {version}."));
        }
        let new = dir.join(".ainkrad-new");
        std::fs::rename(&binary, &new).map_err(|error| format!("{}: {error}", new.display()))?;
        Ok(new)
    })();
    let _ = std::fs::remove_dir_all(&folder);
    result
}

#[cfg(test)]
mod tests {
    use super::in_app;
    use std::path::Path;

    #[test]
    fn a_machine_inside_the_mac_app_is_the_app_s_to_update() {
        assert!(in_app(Path::new(
            "/Applications/Ainkrad.app/Contents/Resources/ainkrad"
        )));
        assert!(!in_app(Path::new("/usr/local/bin/ainkrad")));
    }
}
