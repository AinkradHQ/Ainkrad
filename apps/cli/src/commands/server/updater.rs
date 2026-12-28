//! Core updating itself. `core install` sets up a root path unit; when the app asks for an update
//! (`POST /api/updates`), Core leaves a request in its folder and the unit runs
//! `ainkrad core update --latest`: the newest signed release is downloaded, checked against the
//! release key and installed as any update is (backup, swap, migrate, check, put back on failure).
//! How it goes is written beside the request, for Core to show after the restart.

use std::path::Path;

use ainkrad_protocol::api::{UpdateRun, UpdateState};
use ainkrad_runner::{Error, Result, release};

use super::files::{CLI, ENV, UNIT, setting, with_setting};
use super::release::build;
use super::system::{Steps, fail, io, owner, read, ready, remove, run, works, write};
use super::unpack_in;
use super::update::update_with;

/// In Core's own folder (`files::HOME`): only Core and root reach it.
const REQUEST: &str = "/var/lib/ainkrad/update-request.json";
/// Written by root, read by Core (`UPDATE_REQUEST_FILE`'s folder).
const STATUS: &str = "/var/lib/ainkrad/update-status.json";
const PATH_UNIT: &str = "ainkrad-update.path";
/// A unit file and the function that writes its text.
type Unit = (&'static str, fn() -> String);
const UNITS: [Unit; 2] = [
    ("/etc/systemd/system/ainkrad-update.service", service_unit),
    ("/etc/systemd/system/ainkrad-update.path", path_unit),
];

/// The server set up to update when the app asks; whether Core's `.env` changed (Core restarts).
pub fn set_up(steps: &Steps) -> Result<bool> {
    let env = read(ENV)?.unwrap_or_default();
    let env_ready = setting(&env, "UPDATE_REQUEST_FILE").as_deref() == Some(REQUEST);
    let units_ready = UNITS
        .iter()
        .all(|(path, text)| read(path).ok().flatten().as_deref() == Some(&text()));
    if env_ready && units_ready && works("systemctl", &["is-enabled", "--quiet", PATH_UNIT]) {
        steps.fine("Core can update itself when the app asks");
        return Ok(false);
    }
    steps.step("let Core update itself when the app asks", || {
        for (path, text) in UNITS {
            write(path, &text(), 0o644, None)?;
        }
        run("systemctl", &["daemon-reload"])?;
        run("systemctl", &["enable", "--now", PATH_UNIT])?;
        if !env_ready {
            write(
                ENV,
                &with_setting(&env, "UPDATE_REQUEST_FILE", REQUEST),
                0o600,
                Some(owner()?),
            )?;
        }
        Ok(())
    })?;
    Ok(!env_ready)
}

/// Takes the update service away.
pub fn remove_all(steps: &Steps) -> Result<()> {
    if UNITS.iter().any(|(path, _)| Path::new(path).exists()) {
        steps.step("remove Core's update service", || {
            let _ = run("systemctl", &["disable", "--now", PATH_UNIT]);
            for (path, _) in UNITS {
                let _ = remove(path);
            }
            run("systemctl", &["daemon-reload"]).map(drop)
        })?;
    }
    Ok(())
}

/// `sudo ainkrad core update --latest`: the newest signed release, if it is newer than Core. A dry
/// run only says what it would do: it leaves Core's request, downloads nothing and writes no status.
pub fn latest(dry: bool) -> Result<()> {
    ready("update")?;
    if !dry {
        // Gone first, so a request that fails never fires the path unit again.
        let _ = remove(REQUEST);
    }
    // Core wrote "running" when it asked, so every way out of here says how it ended; the version
    // is the one Core asked for until the manifest names it.
    let mut version = asked().unwrap_or_default();
    let result = install_latest(dry, &mut version);
    if !dry {
        match &result {
            Ok(()) => status(UpdateState::Done, &version, None, None),
            Err(error) => status(UpdateState::Failed, &version, None, Some(error.to_string())),
        }
    }
    result
}

/// Installs the newest release; `version` becomes the one it is about.
fn install_latest(dry: bool, version: &mut String) -> Result<()> {
    // Where Core looks (`UPDATES_URL`), so this installs the release Core found; GitHub's when unset.
    let base = read(ENV)?
        .and_then(|env| setting(&env, "UPDATES_URL"))
        .filter(|url| !url.is_empty())
        .unwrap_or_else(release::base);
    let manifest = release::latest(&base).map_err(Error::Cli)?;
    let installed = || build(Path::new(super::BIN)).unwrap_or_default();
    let current = installed();
    let current = current
        .split_whitespace()
        .next()
        .unwrap_or_default()
        .to_owned();
    if !manifest.newer_than(&current) {
        // Core saw a newer release that the address here doesn't serve yet (a cache behind):
        // a failure, so Core waits for Try Again instead of asking every minute.
        if !version.is_empty() && *version != current {
            return fail(format!(
                "Core {version} isn't at the release address yet; it has {}. Try again in a few minutes.",
                manifest.version
            ));
        }
        version.clone_from(&current);
        // Run once by hand on a server set up before Core could update itself, it sets that up.
        let steps = Steps::new(dry);
        if set_up(&steps)? {
            steps.step("restart Core with its new setting", || {
                run("systemctl", &["restart", UNIT]).map(drop)
            })?;
        }
        println!("Core {current} is the newest release.");
        return Ok(());
    }
    version.clone_from(&manifest.version);
    if dry {
        println!("Core {current} would update to {}.", manifest.version);
        return Ok(());
    }
    let wanted = manifest.version.clone();
    let say = move |step: &str| status(UpdateState::Running, &wanted, Some(step), None);
    say("download the new version");
    let name = release::asset().map_or_else(|| fail("There is no build for this server."), Ok)?;
    let bytes = release::fetch(&base, &manifest, &name).map_err(Error::Cli)?;
    // In root's own folder, never a shared one another user could plant a link in.
    let tarball = unpack_in(false).join(format!(".download-{}.tar.gz", std::process::id()));
    std::fs::write(&tarball, bytes).map_err(|source| io(&tarball, source))?;
    let done = update_with(&tarball, &Steps::new(false).reporting(say));
    let _ = std::fs::remove_file(&tarball);
    done?;
    // A release whose Core says another version would look newer every day: it isn't a success.
    let now = installed();
    if now.split_whitespace().next() != Some(manifest.version.as_str()) {
        return fail(format!(
            "The release says {}, but the Core it installed is {now}.",
            manifest.version
        ));
    }
    Ok(())
}

/// The version Core asked for, from the "running" status it wrote.
fn asked() -> Option<String> {
    let text = read(STATUS).ok().flatten()?;
    serde_json::from_str::<UpdateRun>(&text)
        .ok()
        .map(|run| run.version)
}

/// Writes how the update goes, for Core to show; an update never fails because it couldn't be shown.
fn status(state: UpdateState, version: &str, step: Option<&str>, error: Option<String>) {
    let run = UpdateRun {
        state,
        version: version.to_owned(),
        step: step.map(str::to_owned),
        error,
        at: jiff::Timestamp::now(),
    };
    if let Ok(json) = serde_json::to_string(&run) {
        let _ = write(STATUS, &json, 0o644, None);
    }
}

fn service_unit() -> String {
    format!(
        "# Written by `ainkrad core install`, which overwrites it.
[Unit]
Description=Ainkrad: update Core to the newest release, as Core asked
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart={CLI} core update --latest
"
    )
}

fn path_unit() -> String {
    format!(
        "# Written by `ainkrad core install`, which overwrites it.
[Unit]
Description=Ainkrad: wait for Core to ask for an update

[Path]
PathExists={REQUEST}

[Install]
WantedBy=multi-user.target
"
    )
}
