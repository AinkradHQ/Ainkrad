//! `ainkrad login`, `logout` and `logins`: logins stored once on Core, for every machine.

use std::time::{Duration, Instant};

use ainkrad_protocol::api::{GitHubCode, GitHubStatus, LoginInfo, LoginVersion};
use ainkrad_runner::state::State;
use ainkrad_runner::{Error, Result};
use serde_json::json;

use crate::connection::{Connection, path};
use crate::output::{show, table};
use crate::{events, terminal};

/// `ainkrad logins`: which logins Core holds, never their values.
pub fn list(json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let logins: Vec<LoginInfo> = connection.get("/api/logins")?;
    let github: GitHubStatus = connection.get("/api/github")?;
    let shown = json!({ "agents": logins, "github": github });
    show(json, &shown, |_| {
        let mut rows: Vec<Vec<String>> = logins
            .iter()
            .map(|l| {
                vec![
                    l.agent.clone(),
                    l.kind.clone(),
                    format!("{} (version {})", l.updated_at, l.version),
                ]
            })
            .collect();
        if let Some(login) = &github.login {
            rows.push(vec![
                "github".into(),
                format!("oauth ({login})"),
                "-".into(),
            ]);
        }
        if rows.is_empty() {
            return vec!["No logins yet. Add one: ainkrad login claude | codex | github".into()];
        }
        table(&["LOGIN", "KIND", "UPDATED"], rows)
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
        json!({ "kind": "api_key", "value": terminal::read_secret(&format!("Paste the {name} API key, then press Enter: "))? })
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

/// GitHub's device login, done by Core: shows the code, then waits for Core's event.
fn login_github() -> Result<()> {
    let connection = Connection::load()?;
    // Opened first, so the result can't slip past between the start and the wait. The stream has
    // no keepalive, and a login replaced by another one ends without an event: the wait still
    // ends when the code expires.
    let (lines, received) = std::sync::mpsc::channel();
    events::read(&connection, lines, |line| line)?;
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
    let deadline = Instant::now() + Duration::from_secs(code.expires_in + 30);
    while let Ok(line) = received.recv_timeout(deadline.saturating_duration_since(Instant::now())) {
        let line = line.map_err(|e| Error::Core(format!("the event stream broke: {e}")))?;
        let Some(event) = events::parse(&line) else {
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
    connection.request("DELETE", &path, None)?;
    println!(
        "Removed the {name} login from Core. Machines use their own login from their next session."
    );
    Ok(())
}
