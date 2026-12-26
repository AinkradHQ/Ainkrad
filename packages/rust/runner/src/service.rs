//! The machine service: a LaunchAgent on macOS, a systemd user unit on Linux, both running
//! `ainkrad machine run`. `join` installs and starts it; `start`, `stop` and `leave` manage it.
//! The unit names this binary, the state folder and the `PATH` of whoever installs it, because a
//! service starts with almost no environment and the agents (`npx`, `opencode`) live on `PATH`.

use std::path::{Path, PathBuf};
use std::process::Command;

use crate::state::State;
use crate::{Error, Result};

/// The LaunchAgent's label.
pub const LABEL: &str = "io.ainkrad.machine";
/// The systemd unit's name.
pub const UNIT: &str = "ainkrad.service";

/// Writes the service for this binary and `state`, and (re)starts it. Returns the file written.
pub fn start(state: &State) -> Result<PathBuf> {
    let exe = std::env::current_exe().map_err(|source| Error::Io {
        path: PathBuf::from("ainkrad"),
        source,
    })?;
    let path = std::env::var("PATH").unwrap_or_default();
    let file = file()?;
    let text = if cfg!(target_os = "macos") {
        plist(&exe, state.dir(), &path)
    } else {
        unit(&exe, state.dir(), &path)
    };
    if let Some(folder) = file.parent() {
        std::fs::create_dir_all(folder).map_err(|source| io(folder, source))?;
    }
    std::fs::create_dir_all(state.dir().join("logs")).map_err(|source| io(state.dir(), source))?;
    std::fs::write(&file, text).map_err(|source| io(&file, source))?;
    if cfg!(target_os = "macos") {
        let target = gui()?;
        unload(&target);
        run("launchctl", &["enable", &format!("{target}/{LABEL}")])?;
        run(
            "launchctl",
            &["bootstrap", &target, &file.to_string_lossy()],
        )?;
    } else {
        run("systemctl", &["--user", "daemon-reload"])?;
        run("systemctl", &["--user", "enable", UNIT])?;
        run("systemctl", &["--user", "restart", UNIT])?;
        // Without lingering, a user's services stop at logout and wait for a login after a reboot.
        let _ = quiet("loginctl", &["enable-linger"]);
    }
    Ok(file)
}

/// Stops the service and keeps it stopped across restarts, until `start`.
pub fn stop() -> Result<()> {
    if !file()?.exists() {
        return Ok(());
    }
    if cfg!(target_os = "macos") {
        let target = gui()?;
        unload(&target);
        run("launchctl", &["disable", &format!("{target}/{LABEL}")])
    } else {
        run("systemctl", &["--user", "disable", "--now", UNIT])
    }
}

/// Stops the service and deletes it.
pub fn remove() -> Result<()> {
    stop()?;
    let file = file()?;
    match std::fs::remove_file(&file) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(io(&file, e)),
        _ => {}
    }
    if cfg!(target_os = "macos") {
        // Clears the "disabled" mark `stop` left, so a later join starts cleanly.
        let _ = quiet("launchctl", &["enable", &format!("{}/{LABEL}", gui()?)]);
    } else {
        let _ = quiet("systemctl", &["--user", "daemon-reload"]);
    }
    Ok(())
}

/// Without lingering, a Linux user's services wait for a login after a reboot, and a server
/// without polkit (minimal Ubuntu) refuses `enable-linger` to a normal user. `None` when the
/// service starts at boot; otherwise the command that makes it.
pub fn boot_hint() -> Option<String> {
    if cfg!(target_os = "macos") {
        return None;
    }
    let user = quiet("id", &["-un"])?;
    let user = user.trim();
    let linger = quiet("loginctl", &["show-user", user, "-p", "Linger", "--value"]);
    (linger.as_deref().map(str::trim) != Some("yes"))
        .then(|| format!("sudo loginctl enable-linger {user}"))
}

/// `running`, `stopped` or `not installed`.
pub fn state() -> Result<&'static str> {
    if !file()?.exists() {
        return Ok("not installed");
    }
    let running = if cfg!(target_os = "macos") {
        let out = quiet("launchctl", &["print", &format!("{}/{LABEL}", gui()?)]);
        out.is_some_and(|text| text.contains("state = running"))
    } else {
        quiet("systemctl", &["--user", "is-active", UNIT]).is_some_and(|s| s.trim() == "active")
    };
    Ok(if running { "running" } else { "stopped" })
}

/// Where the service file goes.
fn file() -> Result<PathBuf> {
    let home = std::env::var_os("HOME")
        .filter(|h| !h.is_empty())
        .ok_or(Error::NoHome)?;
    let home = PathBuf::from(home);
    Ok(if cfg!(target_os = "macos") {
        home.join("Library/LaunchAgents")
            .join(format!("{LABEL}.plist"))
    } else {
        let config = std::env::var_os("XDG_CONFIG_HOME")
            .filter(|c| !c.is_empty())
            .map_or_else(|| home.join(".config"), PathBuf::from);
        config.join("systemd/user").join(UNIT)
    })
}

/// The LaunchAgent. It restarts after a failure, not after a clean exit: a machine Core removed
/// exits cleanly under launchd (`AINKRAD_SERVICE`), since launchd can't skip one exit code.
pub fn plist(exe: &Path, dir: &Path, path: &str) -> String {
    let xml = |text: &str| {
        text.replace('&', "&amp;")
            .replace('<', "&lt;")
            .replace('>', "&gt;")
    };
    let (exe, dir, path) = (
        xml(&exe.to_string_lossy()),
        xml(&dir.to_string_lossy()),
        xml(path),
    );
    format!(
        r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>{LABEL}</string>
  <key>ProgramArguments</key>
  <array><string>{exe}</string><string>machine</string><string>run</string></array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>{path}</string>
    <key>AINKRAD_MACHINE_DIR</key><string>{dir}</string>
    <key>AINKRAD_SERVICE</key><string>launchd</string>
    <key>RUST_LOG</key><string>info</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>{dir}/logs/machine.log</string>
  <key>StandardErrorPath</key><string>{dir}/logs/machine.log</string>
</dict>
</plist>
"#
    )
}

/// The systemd user unit. Exit code 3 (removed from Core) is not restarted.
pub fn unit(exe: &Path, dir: &Path, path: &str) -> String {
    // systemd expands `%` and splits on quotes and spaces: quote each value, escape the rest.
    let quote = |text: &str| {
        let text = text
            .replace('\\', "\\\\")
            .replace('"', "\\\"")
            .replace('%', "%%");
        format!("\"{text}\"")
    };
    format!(
        "[Unit]
Description=Ainkrad machine: runs AI sessions for a Core
After=network-online.target
Wants=network-online.target

[Service]
ExecStart={} machine run
Environment={} {} RUST_LOG=info
KillMode=mixed
Restart=on-failure
RestartSec=5
RestartPreventExitStatus=3

[Install]
WantedBy=default.target
",
        quote(&exe.to_string_lossy()),
        quote(&format!("PATH={path}")),
        quote(&format!("AINKRAD_MACHINE_DIR={}", dir.to_string_lossy())),
    )
}

/// Unloads the LaunchAgent and waits until launchd has let it go: `bootout` returns while the
/// job still stops, and loading it again before then fails.
fn unload(target: &str) {
    let job = format!("{target}/{LABEL}");
    if quiet("launchctl", &["bootout", &job]).is_none() {
        return; // It wasn't loaded.
    }
    for _ in 0..100 {
        if quiet("launchctl", &["print", &job]).is_none() {
            return;
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
}

/// `gui/<uid>`, the launchd domain of the logged-in user.
fn gui() -> Result<String> {
    let uid = quiet("id", &["-u"]).ok_or_else(|| Error::Service("`id -u` failed".into()))?;
    Ok(format!("gui/{}", uid.trim()))
}

/// Runs `program`, turning a failure into its own last line.
fn run(program: &str, args: &[&str]) -> Result<()> {
    let out = Command::new(program)
        .args(args)
        .output()
        .map_err(|e| Error::Service(format!("{program} didn't run: {e}")))?;
    if out.status.success() {
        return Ok(());
    }
    let said = String::from_utf8_lossy(&out.stderr);
    let line = said
        .lines()
        .rev()
        .find(|l| !l.trim().is_empty())
        .unwrap_or("no reason given");
    Err(Error::Service(format!(
        "`{program} {}` failed: {}",
        args.join(" "),
        line.trim()
    )))
}

/// Runs `program` and returns its stdout, or `None` if it failed.
fn quiet(program: &str, args: &[&str]) -> Option<String> {
    let out = Command::new(program).args(args).output().ok()?;
    out.status
        .success()
        .then(|| String::from_utf8_lossy(&out.stdout).into_owned())
}

fn io(path: &Path, source: std::io::Error) -> Error {
    Error::Io {
        path: path.to_owned(),
        source,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_unit_quotes_what_systemd_would_split_or_expand() {
        let unit = unit(
            Path::new("/opt/my apps/ainkrad"),
            Path::new("/srv/m"),
            "/usr/bin:/x%y",
        );
        assert!(unit.contains("ExecStart=\"/opt/my apps/ainkrad\" machine run\n"));
        assert!(
            unit.contains("Environment=\"PATH=/usr/bin:/x%%y\" \"AINKRAD_MACHINE_DIR=/srv/m\"")
        );
        assert!(unit.contains("RestartPreventExitStatus=3"));
    }

    #[test]
    fn the_plist_escapes_xml_and_keeps_its_logs_in_the_state_folder() {
        let plist = plist(
            Path::new("/Apps/A&B/ainkrad"),
            Path::new("/Users/me/.ainkrad/machine"),
            "/bin",
        );
        assert!(plist.contains("<string>/Apps/A&amp;B/ainkrad</string>"));
        assert!(plist.contains("<string>/Users/me/.ainkrad/machine/logs/machine.log</string>"));
        assert!(plist.contains("<key>SuccessfulExit</key><false/>"));
    }
}
