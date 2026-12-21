//! This computer and its Core: `connect`, `status`, `disconnect`, and `core` on the Core box.

use std::path::PathBuf;

use ainkrad_protocol::api::{
    Claim, DeviceKind, GitHubConnection, Health, LoginInfo, Paired, Runner, Session, SessionState,
    build_text,
};
use ainkrad_runner::join::{Core, core_url, host_name, platform};
use ainkrad_runner::{Error, Result};
use serde_json::json;

use crate::connection::Connection;
use crate::output::show;

/// `ainkrad connect <url> --code XXXX-XXXX`: pairs this computer as an app.
pub fn connect(url: &str, code: &str, name: Option<String>, json: bool) -> Result<()> {
    let url = core_url(url)?;
    let core = Core::new(&url);
    let health: Health = core.call("GET", "/api/health", None, None::<&()>)?;
    let claim = Claim {
        code: code.trim().to_owned(),
        name: name.unwrap_or_else(host_name),
        kind: DeviceKind::App,
        platform: platform(),
    };
    let paired: Paired = core.call("POST", "/api/pair/claim", None, Some(&claim))?;
    Connection {
        core_url: url,
        core_name: health.name.clone(),
        device_id: paired.device.id.to_string(),
        token: paired.token,
    }
    .save()?;
    let shown = json!({ "core": health, "device": paired.device });
    show(json, &shown, |_| {
        vec![format!(
            "Connected to {} as {}. Next: ainkrad status",
            health.name, paired.device.name
        )]
    });
    Ok(())
}

/// `ainkrad status`.
pub fn status(json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let health: Health = connection.get("/api/health")?;
    let machines: Vec<Runner> = connection.get("/api/runners")?;
    let sessions: Vec<Session> = connection.get("/api/sessions")?;
    let logins: Vec<LoginInfo> = connection.get("/api/logins")?;
    let github: Vec<GitHubConnection> = connection.get("/api/github")?;
    let running = sessions
        .iter()
        .filter(|s| {
            matches!(
                s.state,
                SessionState::Working | SessionState::Asking | SessionState::Starting
            )
        })
        .count();
    let shown = json!({
        "core": {
            "url": connection.core_url, "name": health.name,
            "version": health.version, "commit": health.commit,
        },
        "machines": machines, "sessions_running": running, "logins": logins, "github": github,
    });
    show(json, &shown, |_| {
        let online: Vec<&str> = machines
            .iter()
            .filter(|m| m.online)
            .map(|m| m.name.as_str())
            .collect();
        let listed = match online.as_slice() {
            [] => String::new(),
            names => format!(": {}", names.join(", ")),
        };
        let mut names: Vec<String> = logins.iter().map(|l| l.agent.clone()).collect();
        names.dedup();
        names.extend(github.iter().map(|c| format!("github ({})", c.login)));
        let logins = match names.as_slice() {
            [] => "none yet: ainkrad login <agent>".to_owned(),
            names => names.join(", "),
        };
        let mut lines = vec![
            format!(
                "Core      {} {} at {}",
                health.name,
                build_text(&health.version, health.commit.as_deref()),
                connection.core_url
            ),
            format!(
                "Machines  {} of {} online{listed}",
                online.len(),
                machines.len()
            ),
            format!("Sessions  {running} running"),
            format!("Logins    {logins}"),
        ];
        lines.extend(super::server::other_build(&health));
        lines
    });
    Ok(())
}

/// `ainkrad disconnect`: revokes this computer's token and forgets the Core here.
pub fn disconnect() -> Result<()> {
    let connection = Connection::load()?;
    // Already revoked elsewhere: forgetting it here is all that is left.
    match connection.request("DELETE", "/api/me", None) {
        Ok(()) | Err(Error::Unauthenticated(_)) => {}
        Err(error) => return Err(error),
    }
    Connection::forget()?;
    println!("Disconnected from {}.", connection.core_url);
    Ok(())
}

/// `ainkrad core <command>`: runs `ainkrad-core`, installed in /opt/ainkrad/bin or beside this
/// binary. Never returns on success: the process becomes `ainkrad-core`. `backup` and `backups`
/// go through Core's API instead when this computer is connected to a Core, so they work from
/// anywhere; `restore` always runs here, on the Core box. Where Core is a service, its commands
/// run as its user ([`super::server`]).
pub fn core(args: &[String], json: bool) -> Result<()> {
    use std::os::unix::process::CommandExt;
    // `--json` after `core` lands in `args` (they are passed through as typed).
    let json = json || args.iter().any(|arg| arg == "--json");
    let asked: Vec<&str> = (args.iter().map(String::as_str))
        .filter(|arg| *arg != "--json")
        .collect();
    if let [command @ ("backup" | "backups")] = asked.as_slice()
        && let Ok(connection) = Connection::load()
    {
        return match *command {
            "backup" => super::backups::backup(&connection, json),
            _ => super::backups::list(&connection, json),
        };
    }
    if super::server::installed() {
        return super::server::passthrough(args);
    }
    let beside = std::env::current_exe()
        .ok()
        .and_then(|exe| exe.parent().map(|dir| dir.join("ainkrad-core")));
    let found = [Some(PathBuf::from("/opt/ainkrad/bin/ainkrad-core")), beside]
        .into_iter()
        .flatten()
        .find(|path| path.is_file())
        .ok_or_else(|| {
            Error::Cli(
                "ainkrad-core isn't installed here (not in /opt/ainkrad/bin, nor beside ainkrad). Run this on the Core box."
                    .into(),
            )
        })?;
    let error = std::process::Command::new(&found).args(args).exec();
    Err(Error::Io {
        path: found,
        source: error,
    })
}
