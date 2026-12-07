//! `ainkrad` on a connected computer (E4-1): the connection file, and the commands that read or
//! change what Core holds. Every list and show command prints JSON with `--json`.

use std::fs;
use std::io::{BufRead, IsTerminal, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::PathBuf;
use std::time::{Duration, Instant};

use ainkrad_protocol::api::{
    Claim, DeviceKind, Event, GitHubCode, GitHubStatus, Health, LoginInfo, LoginVersion, Paired,
    Project, Runner, Session,
};
use ainkrad_runner::join::{Core, core_url, host_name, platform};
use ainkrad_runner::state::State;
use ainkrad_runner::{Error, Result};
use serde::{Deserialize, Serialize};
use serde_json::json;

/// What `connect` saved: `~/.config/ainkrad/cli.json`, 0600.
#[derive(Serialize, Deserialize)]
pub struct Connection {
    pub(crate) core_url: String,
    core_name: String,
    device_id: String,
    pub(crate) token: String,
}

/// `$AINKRAD_CLI_CONFIG`, or `cli.json` in `$XDG_CONFIG_HOME/ainkrad` or `~/.config/ainkrad`.
fn path() -> Result<PathBuf> {
    if let Some(path) = std::env::var_os("AINKRAD_CLI_CONFIG") {
        return Ok(PathBuf::from(path));
    }
    let base = match std::env::var_os("XDG_CONFIG_HOME") {
        Some(dir) => PathBuf::from(dir),
        None => PathBuf::from(std::env::var_os("HOME").ok_or(Error::NoHome)?).join(".config"),
    };
    Ok(base.join("ainkrad").join("cli.json"))
}

fn io(path: &std::path::Path) -> impl FnOnce(std::io::Error) -> Error + '_ {
    move |source| Error::Io {
        path: path.to_owned(),
        source,
    }
}

impl Connection {
    pub(crate) fn load() -> Result<Self> {
        let path = path()?;
        let text = match fs::read_to_string(&path) {
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Err(Error::NotConnected),
            other => other.map_err(io(&path))?,
        };
        serde_json::from_str(&text).map_err(|_| {
            Error::Cli(format!(
                "{} isn't readable; run ainkrad connect again",
                path.display()
            ))
        })
    }

    fn save(&self) -> Result<()> {
        let path = path()?;
        if let Some(dir) = path.parent() {
            fs::DirBuilder::new()
                .recursive(true)
                .mode(0o700)
                .create(dir)
                .map_err(io(dir))?;
        }
        let text = serde_json::to_string_pretty(self).unwrap_or_default();
        fs::OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(&path)
            .and_then(|mut file| file.write_all(text.as_bytes()))
            .map_err(io(&path))
    }

    pub(crate) fn get<T: serde::de::DeserializeOwned>(&self, path: &str) -> Result<T> {
        Core::new(&self.core_url).call("GET", path, Some(&self.token), None::<&()>)
    }

    pub(crate) fn send<T: serde::de::DeserializeOwned>(
        &self,
        method: &str,
        path: &str,
        body: Option<&serde_json::Value>,
    ) -> Result<T> {
        Core::new(&self.core_url).call(method, path, Some(&self.token), body)
    }
}

/// Prints `value` as JSON, or the lines `human` makes of it.
pub(crate) fn show<T: Serialize>(json: bool, value: &T, human: impl FnOnce(&T) -> Vec<String>) {
    if json {
        println!(
            "{}",
            serde_json::to_string_pretty(value).unwrap_or_default()
        );
    } else {
        for line in human(value) {
            println!("{line}");
        }
    }
}

/// Columns padded to their widest cell.
pub(crate) fn table(rows: &[Vec<String>]) -> Vec<String> {
    let widths: Vec<usize> = (0..rows.first().map_or(0, Vec::len))
        .map(|i| rows.iter().map(|r| r[i].chars().count()).max().unwrap_or(0))
        .collect();
    rows.iter()
        .map(|row| {
            let cells: Vec<String> = row
                .iter()
                .zip(&widths)
                .map(|(cell, width)| format!("{cell:<width$}"))
                .collect();
            cells.join("  ").trim_end().to_owned()
        })
        .collect()
}

/// `ainkrad connect <url> --code XXXX-XXXX`: pairs this computer as an app.
pub fn connect(url: &str, code: &str, name: Option<String>, json: bool) -> Result<()> {
    let url = core_url(url)?;
    let core = Core::new(&url);
    let health: Health = core.call("GET", "/api/health", None, None::<&()>)?;
    let paired: Paired = core.call(
        "POST",
        "/api/pair/claim",
        None,
        Some(&Claim {
            code: code.trim().to_owned(),
            name: name.unwrap_or_else(host_name),
            kind: DeviceKind::App,
            platform: platform(),
        }),
    )?;
    let connection = Connection {
        core_url: url,
        core_name: health.name.clone(),
        device_id: paired.device.id.to_string(),
        token: paired.token,
    };
    connection.save()?;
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
    let github: GitHubStatus = connection.get("/api/github")?;
    let running = sessions
        .iter()
        .filter(|s| {
            matches!(
                s.state,
                ainkrad_protocol::api::SessionState::Working
                    | ainkrad_protocol::api::SessionState::Asking
                    | ainkrad_protocol::api::SessionState::Starting
            )
        })
        .count();
    let shown = json!({
        "core": { "url": connection.core_url, "name": health.name, "version": health.version },
        "machines": machines, "sessions_running": running, "logins": logins, "github": github,
    });
    show(json, &shown, |_| {
        let online: Vec<&str> = machines
            .iter()
            .filter(|m| m.online)
            .map(|m| m.name.as_str())
            .collect();
        let mut names: Vec<String> = logins.iter().map(|l| l.agent.clone()).collect();
        if let Some(login) = &github.login {
            names.push(format!("github ({login})"));
        }
        vec![
            format!(
                "Core      {} {} at {}",
                health.name, health.version, connection.core_url
            ),
            format!(
                "Machines  {} of {} online{}",
                online.len(),
                machines.len(),
                if online.is_empty() {
                    String::new()
                } else {
                    format!(": {}", online.join(", "))
                }
            ),
            format!("Sessions  {running} running"),
            format!(
                "Logins    {}",
                if names.is_empty() {
                    "none yet: ainkrad login <agent>".to_owned()
                } else {
                    names.join(", ")
                }
            ),
        ]
    });
    Ok(())
}

/// `ainkrad projects`.
pub fn projects(json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let projects: Vec<Project> = connection.get("/api/projects")?;
    let machines: Vec<Runner> = connection.get("/api/runners")?;
    show(json, &projects, |projects| {
        if projects.is_empty() {
            return vec![
                "No projects yet. Add one: ainkrad project add <name> --repo owner/name".into(),
            ];
        }
        let mut rows = vec![
            ["NAME", "REPO", "BRANCH", "MACHINE"]
                .map(String::from)
                .to_vec(),
        ];
        rows.extend(projects.iter().map(|p| {
            vec![
                p.name.clone(),
                p.repo_url.clone().unwrap_or_else(|| "-".into()),
                p.default_branch.clone().unwrap_or_else(|| "default".into()),
                machine_name(&machines, p.runner_id.as_ref().map(ToString::to_string)),
            ]
        }));
        table(&rows)
    });
    Ok(())
}

pub(crate) fn machine_name(machines: &[Runner], id: Option<String>) -> String {
    match id {
        None => "any".into(),
        Some(id) => machines
            .iter()
            .find(|m| m.id.to_string() == id)
            .map_or(id, |m| m.name.clone()),
    }
}

/// `ainkrad project add <name> [--repo owner/name|URL] [-m machine]`.
pub fn project_add(
    name: &str,
    repo: Option<&str>,
    machine: Option<&str>,
    json: bool,
) -> Result<()> {
    let connection = Connection::load()?;
    let runner_id = machine
        .map(|wanted| machine_id(&connection, wanted))
        .transpose()?;
    let body = json!({ "name": name, "repo_url": repo.map(repo_url), "runner_id": runner_id });
    let project: Project = connection.send("POST", "/api/projects", Some(&body))?;
    show(json, &project, |p| {
        vec![format!(
            "Added {}{}. Start a session: ainkrad run -p {} \"<prompt>\"",
            p.name,
            p.default_branch
                .as_ref()
                .map_or(String::new(), |b| format!(" (branch {b})")),
            p.name
        )]
    });
    Ok(())
}

/// The id of the machine named `wanted` (or with that id).
pub(crate) fn machine_id(connection: &Connection, wanted: &str) -> Result<String> {
    let machines: Vec<Runner> = connection.get("/api/runners")?;
    machines
        .iter()
        .find(|m| m.name.eq_ignore_ascii_case(wanted) || m.id.to_string() == wanted)
        .map(|m| m.id.to_string())
        .ok_or_else(|| {
            Error::Cli(format!(
                "No machine named `{wanted}`. See: ainkrad machines"
            ))
        })
}

/// `owner/name` is a GitHub repo; anything else is taken as a URL.
fn repo_url(repo: &str) -> String {
    let plain = repo.split('/').count() == 2 && !repo.contains(':') && !repo.starts_with('.');
    if plain {
        format!("https://github.com/{}.git", repo.trim_end_matches(".git"))
    } else {
        repo.to_owned()
    }
}

/// `ainkrad machines`.
pub fn machines(json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let machines: Vec<Runner> = connection.get("/api/runners")?;
    show(json, &machines, |machines| {
        if machines.is_empty() {
            return vec!["No machines yet. Add one: ainkrad machine add".into()];
        }
        let mut rows = vec![
            ["NAME", "STATUS", "PLATFORM", "AGENTS READY"]
                .map(String::from)
                .to_vec(),
        ];
        rows.extend(machines.iter().map(|m| {
            let ready: Vec<&str> = m
                .agents
                .iter()
                .filter(|a| a.ready)
                .map(|a| a.id.as_str())
                .collect();
            vec![
                m.name.clone(),
                if m.online { "online" } else { "offline" }.into(),
                m.platform.clone(),
                if ready.is_empty() {
                    "-".into()
                } else {
                    ready.join(", ")
                },
            ]
        }));
        table(&rows)
    });
    Ok(())
}

/// `ainkrad logins`: which logins Core holds, never their values.
pub fn logins(json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let logins: Vec<LoginInfo> = connection.get("/api/logins")?;
    let github: GitHubStatus = connection.get("/api/github")?;
    let shown = json!({ "agents": logins, "github": github });
    show(json, &shown, |_| {
        let mut rows = vec![["LOGIN", "KIND", "UPDATED"].map(String::from).to_vec()];
        rows.extend(logins.iter().map(|l| {
            vec![
                l.agent.clone(),
                l.kind.clone(),
                format!("{} (version {})", l.updated_at, l.version),
            ]
        }));
        if let Some(login) = &github.login {
            rows.push(vec![
                "github".into(),
                format!("oauth ({login})"),
                "-".into(),
            ]);
        }
        if rows.len() == 1 {
            return vec!["No logins yet. Add one: ainkrad login claude | codex | github".into()];
        }
        table(&rows)
    });
    Ok(())
}

/// `ainkrad login <name> [--api-key]`.
pub fn login(name: &str, api_key: bool) -> Result<()> {
    if name == "github" {
        return login_github();
    }
    let connection = match Connection::load() {
        // A joined machine without a connection stores it with its own token, as before.
        Err(Error::NotConnected) if !api_key => {
            let state = State::locate()?;
            if state.credentials()?.is_some() {
                let version = ainkrad_runner::logins::capture(&state, name)?;
                println!(
                    "Stored the {name} login on Core (version {version}). Every machine uses it from its next session."
                );
                return Ok(());
            }
            return Err(Error::NotConnected);
        }
        other => other?,
    };
    let body = if api_key {
        json!({ "kind": "api_key", "value": read_secret(&format!("Paste the {name} API key, then press Enter: "))? })
    } else {
        let scratch = path()?.with_file_name(format!(".capture-{name}"));
        let value = ainkrad_runner::logins::capture_value(&State::locate()?, name, &scratch)?;
        serde_json::to_value(&value).map_err(|e| Error::Login(e.to_string()))?
    };
    let stored: LoginVersion =
        connection.send("PUT", &format!("/api/logins/{name}"), Some(&body))?;
    println!(
        "Stored the {name} login on Core (version {}). Every machine uses it from its next session.",
        stored.version
    );
    Ok(())
}

/// A line from stdin, unechoed on a terminal. Never from argv, where `ps` would show it.
fn read_secret(prompt: &str) -> Result<String> {
    let tty = std::io::stdin().is_terminal();
    let echo = |on: bool| {
        let _ = std::process::Command::new("stty")
            .arg(if on { "echo" } else { "-echo" })
            .stdin(std::process::Stdio::inherit())
            .status();
    };
    if tty {
        eprint!("{prompt}");
        echo(false);
    }
    let mut line = String::new();
    let read = std::io::stdin().lock().read_line(&mut line);
    if tty {
        echo(true);
        eprintln!();
    }
    read.map_err(|e| Error::Login(e.to_string()))?;
    let value = line.trim().to_owned();
    if value.is_empty() {
        return Err(Error::Login("No key was given.".into()));
    }
    Ok(value)
}

/// GitHub's device login, done by Core: shows the code, then waits for Core's event.
fn login_github() -> Result<()> {
    let connection = Connection::load()?;
    // Opened first, so the result can't slip past between the start and the wait.
    let stream = Core::new(&connection.core_url).stream(&connection.token)?;
    let code: GitHubCode = connection.send("POST", "/api/github/login", None)?;
    println!(
        "Open {} and enter the code {}",
        code.verification_uri, code.user_code
    );
    let opener = if cfg!(target_os = "macos") {
        "open"
    } else {
        "xdg-open"
    };
    let _ = std::process::Command::new(opener)
        .arg(&code.verification_uri)
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .status();
    println!(
        "Waiting for GitHub (the code works for {} minutes)…",
        code.expires_in / 60
    );
    // The stream has no keepalive, and a login replaced by another one ends without an event:
    // read it on its own thread so the wait still ends when the code expires.
    let (lines, received) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        for line in stream.lines() {
            if lines.send(line).is_err() {
                return;
            }
        }
    });
    let deadline = Instant::now() + Duration::from_secs(code.expires_in + 30);
    while let Ok(line) = received.recv_timeout(deadline.saturating_duration_since(Instant::now())) {
        let line = line.map_err(|e| Error::Core(format!("the event stream broke: {e}")))?;
        let Some(data) = line.strip_prefix("data:") else {
            continue;
        };
        let Ok(event) = serde_json::from_str::<Event>(data.trim()) else {
            continue;
        };
        match event.kind.as_str() {
            "github.logged_in" => {
                let who = event.data["login"].as_str().unwrap_or("GitHub");
                println!("Logged in to GitHub as {who}. Every machine can now clone and push.");
                return Ok(());
            }
            "github.login_failed" => {
                let reason = event.data["reason"]
                    .as_str()
                    .unwrap_or("GitHub refused the login.");
                return Err(Error::Login(reason.to_owned()));
            }
            _ => {}
        }
    }
    Err(Error::Login(
        "The code expired. Run: ainkrad login github".into(),
    ))
}

/// `ainkrad logout <name>`.
pub fn logout(name: &str) -> Result<()> {
    let connection = Connection::load()?;
    let path = if name == "github" {
        "/api/github".to_owned()
    } else {
        format!("/api/logins/{name}")
    };
    let _: Option<serde_json::Value> = connection.send("DELETE", &path, None)?;
    println!(
        "Removed the {name} login from Core. Machines use their own login from their next session."
    );
    Ok(())
}

/// `ainkrad core <command>`: runs `ainkrad-core`, installed in /opt/ainkrad/bin or beside this
/// binary. Never returns on success: the process becomes `ainkrad-core`.
pub fn core(args: &[String]) -> Result<()> {
    use std::os::unix::process::CommandExt;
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn owner_slash_name_is_a_github_repo() {
        assert_eq!(
            repo_url("example/demo"),
            "https://github.com/example/demo.git"
        );
        assert_eq!(
            repo_url("example/demo.git"),
            "https://github.com/example/demo.git"
        );
        assert_eq!(repo_url("git@gitlab.com:a/b.git"), "git@gitlab.com:a/b.git");
        assert_eq!(repo_url("https://gitlab.com/a/b"), "https://gitlab.com/a/b");
    }

    #[test]
    fn tables_line_up() {
        let rows = vec![
            vec!["NAME".to_owned(), "STATUS".to_owned()],
            vec!["MacBookPro".to_owned(), "online".to_owned()],
        ];
        assert_eq!(table(&rows), ["NAME        STATUS", "MacBookPro  online"]);
    }
}
