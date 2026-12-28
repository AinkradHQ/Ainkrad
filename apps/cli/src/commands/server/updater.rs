//! Core updating itself. `core install` sets up a root path unit; when the app asks for an update
//! (`POST /api/updates`), Core leaves a request in its folder and the unit runs
//! `ainkrad core update --latest`: the newest signed release is downloaded, checked against the
//! release key and installed as any update is (backup, swap, migrate, check, put back on failure).
//! How it goes is written beside the request, for Core to show after the restart.

use std::path::Path;
use std::rc::Rc;

use ainkrad_protocol::api::{UpdateRun, UpdateState};
use ainkrad_runner::{Error, Result, release};

use super::files::{CLI, ENV, setting, with_setting};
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

/// `sudo ainkrad core update --latest`: the newest signed release, if it is newer than Core.
pub fn latest(dry: bool) -> Result<()> {
    ready("update")?;
    // Gone first, so a request that fails never fires the path unit again.
    let _ = remove(REQUEST);
    // Where Core looks (`UPDATES_URL`), so this installs the release Core found; GitHub's when unset.
    let base = read(ENV)?
        .and_then(|env| setting(&env, "UPDATES_URL"))
        .filter(|url| !url.is_empty())
        .unwrap_or_else(release::base);
    let manifest = release::latest(&base).map_err(Error::Cli)?;
    let current = build(Path::new(super::BIN)).unwrap_or_default();
    let current = current.split_whitespace().next().unwrap_or_default();
    if !manifest.newer_than(current) {
        println!("Core {current} is the newest release.");
        return Ok(());
    }
    let version = manifest.version.clone();
    let say = Rc::new(move |state, step: Option<&str>, error: Option<String>| {
        if dry {
            return;
        }
        let run = UpdateRun {
            state,
            version: version.clone(),
            step: step.map(str::to_owned),
            error,
            at: jiff::Timestamp::now(),
        };
        // Core shows it; an update never fails because it couldn't be shown.
        if let Ok(json) = serde_json::to_string(&run) {
            let _ = write(STATUS, &json, 0o644, None);
        }
    });
    say(UpdateState::Running, Some("download the new version"), None);
    let result = (|| {
        let name =
            release::asset().map_or_else(|| fail("There is no build for this server."), Ok)?;
        let bytes = release::fetch(&base, &manifest, &name).map_err(Error::Cli)?;
        let tarball = unpack_in(dry).join(format!(".download-{}.tar.gz", std::process::id()));
        std::fs::write(&tarball, bytes).map_err(|source| io(&tarball, source))?;
        let report = Rc::clone(&say);
        let steps =
            Steps::new(dry).reporting(move |what| report(UpdateState::Running, Some(what), None));
        let done = update_with(&tarball, &steps);
        let _ = std::fs::remove_file(&tarball);
        done
    })();
    match &result {
        Ok(()) => say(UpdateState::Done, None, None),
        Err(error) => say(UpdateState::Failed, None, Some(error.to_string())),
    }
    result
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
