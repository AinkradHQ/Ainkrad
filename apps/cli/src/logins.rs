//! `ainkrad login`, `logout` and `logins`: logins stored once on Core, for every machine.

use std::io::{BufRead, IsTerminal};
use std::time::{Duration, Instant};

use ainkrad_protocol::api::{Event, GitHubCode, GitHubStatus, LoginInfo, LoginVersion};
use ainkrad_runner::join::Core;
use ainkrad_runner::state::State;
use ainkrad_runner::{Error, Result};
use serde_json::json;

use crate::app::{Connection, path, show, table};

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
