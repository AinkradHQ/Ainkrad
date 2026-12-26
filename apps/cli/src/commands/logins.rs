//! `ainkrad login`, `logout` and `logins`: logins stored once on Core, for every machine.

use std::io::{BufRead, Write};
use std::time::{Duration, Instant};

use ainkrad_protocol::api::{GitHubCode, GitHubConnection, LoginInfo, LoginState};
use ainkrad_runner::logins::Prompt;
use ainkrad_runner::state::State;
use ainkrad_runner::{Error, Result};
use serde_json::json;

use crate::connection::{Connection, path};
use crate::output::{show, table};
use crate::{events, terminal};

/// `ainkrad logins`: which accounts Core holds, never their values.
pub fn list(json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let logins: Vec<LoginInfo> = connection.get("/api/logins")?;
    let github: Vec<GitHubConnection> = connection.get("/api/github")?;
    let shown = json!({ "agents": logins, "github": github });
    show(json, &shown, |_| {
        let mut rows: Vec<Vec<String>> = logins
            .iter()
            .map(|l| {
                let state = match (&l.state, l.limited_until) {
                    (LoginState::Limited, Some(until)) => format!("limited until {until}"),
                    (state, _) => state_name(state),
                };
                vec![
                    l.agent.clone(),
                    l.priority.to_string(),
                    l.label.clone(),
                    l.kind.clone(),
                    state,
                    l.id.to_string(),
                ]
            })
            .collect();
        rows.extend(github.iter().map(|c| {
            vec![
                "github".into(),
                c.priority.to_string(),
                c.login.clone(),
                format!("{} repos", c.repos),
                state_name(&c.state),
                c.id.to_string(),
            ]
        }));
        if rows.is_empty() {
            return vec!["No logins yet. Add one: ainkrad login claude | codex | github".into()];
        }
        table(&["AGENT", "ORDER", "ACCOUNT", "KIND", "STATE", "ID"], rows)
    });
    Ok(())
}

fn state_name(state: &LoginState) -> String {
    serde_json::to_value(state)
        .ok()
        .and_then(|v| v.as_str().map(str::to_owned))
        .unwrap_or_default()
}

/// `ainkrad login <name> [--api-key] [--label] [--account]`: adds an account after the agent's
/// others, or logs in to `account` again.
pub fn login(
    name: &str,
    api_key: bool,
    label: Option<&str>,
    account: Option<&str>,
    via: &[String],
    json: bool,
) -> Result<()> {
    if name == "github" && json {
        let error = Error::Login(
            "GitHub connects from the app's Logins page, or run ainkrad login github in a terminal."
                .into(),
        );
        say(&json!({ "step": "error", "message": error.to_string() }));
        return Err(error);
    }
    if name == "github" {
        return login_github();
    }
    let target = Target {
        label,
        account,
        via,
    };
    if json && !api_key {
        return login_for_app(name, &target);
    }
    let connection = match Connection::load() {
        // A joined machine without a connection adds it with its own token, as before.
        Err(Error::NotConnected) if !api_key && account.is_none() => {
            let state = State::locate()?;
            if state.credentials()?.is_some() {
                let added = ainkrad_runner::logins::capture(&state, name, label)?;
                print_added(&added);
                return Ok(());
            }
            return Err(Error::NotConnected);
        }
        other => other?,
    };
    let (value, email) = if api_key {
        let key = terminal::read_secret(&format!("Paste the {name} API key, then press Enter: "))?;
        (json!({ "kind": "api_key", "value": key }), None)
    } else {
        let scratch = path()?.with_file_name(format!(".capture-{name}"));
        let (value, email) =
            ainkrad_runner::logins::capture_value(&State::locate()?, name, &scratch)?;
        let value = serde_json::to_value(&value).map_err(|e| Error::Login(e.to_string()))?;
        (value, email)
    };
    print_added(&store(&connection, name, &target, email.as_deref(), value)?);
    Ok(())
}

/// `ainkrad login opencode --integrations`: the providers OpenCode can use, as one JSON list.
pub fn integrations(name: &str) -> Result<()> {
    if name != "opencode" {
        return Err(Error::Login("Only opencode lists providers.".into()));
    }
    let list = ainkrad_runner::logins::opencode::integrations()?;
    say(&serde_json::to_value(list).map_err(|e| Error::Login(e.to_string()))?);
    Ok(())
}

/// Where a login goes: a new account (with its label), or an existing one logged in again; and
/// what to add to the login command (OpenCode's provider sign-in).
struct Target<'a> {
    label: Option<&'a str>,
    account: Option<&'a str>,
    via: &'a [String],
}

/// `--provider P --method M [--answer k=v]…` as the arguments `opencode auth login` takes. Only
/// plain words: nothing passes for another flag of OpenCode's, or for a provider's address (a
/// URL there makes OpenCode run what that server advertises).
pub fn opencode_via(
    name: &str,
    provider: Option<String>,
    method: Option<String>,
    answers: Vec<String>,
) -> Result<Vec<String>> {
    let (Some(provider), Some(method)) = (provider, method) else {
        return Ok(Vec::new());
    };
    let plain = |word: &str| {
        !word.is_empty()
            && word.len() <= 200
            && !word.starts_with('-')
            && (word.chars()).all(|c| c.is_ascii_alphanumeric() || "-_.=@".contains(c))
    };
    if name != "opencode" {
        return Err(Error::Login("Only opencode signs in to a provider.".into()));
    }
    if !plain(&provider) || !plain(&method) || !answers.iter().all(|a| plain(a) && a.contains('='))
    {
        return Err(Error::Login(
            "A provider, method or answer has characters OpenCode doesn't use.".into(),
        ));
    }
    let mut via = vec![provider, "--method".into(), method];
    for answer in answers {
        via.extend(["--answer".into(), answer]);
    }
    Ok(via)
}

fn print_added(added: &LoginInfo) {
    println!(
        "Stored {} as {} account {}. Sessions use it in that order, from their next start.",
        added.label, added.agent, added.priority
    );
}

/// `PUT /api/logins/{account}` with the value, or `POST /api/logins` with its agent and label
/// (`--label`, else the email the login printed).
fn store(
    connection: &Connection,
    agent: &str,
    target: &Target,
    email: Option<&str>,
    mut value: serde_json::Value,
) -> Result<LoginInfo> {
    value["agent"] = agent.into();
    if let Some(account) = target.account {
        return connection.send("PUT", &format!("/api/logins/{account}"), Some(&value));
    }
    if let Some(label) = target.label.or(email) {
        value["label"] = label.into();
    }
    connection.send("POST", "/api/logins", Some(&value))
}

/// `ainkrad login <agent> --json`: the app's login, with no terminal. Says each step as a JSON
/// line on stdout (`open`, `device`, `code`, `done`, `error`) and reads the code from stdin. Nothing the
/// agent prints reaches stdout: it holds the token.
fn login_for_app(name: &str, target: &Target) -> Result<()> {
    let result = capture_for_app(name, target);
    let step = match &result {
        Ok(added) => {
            json!({ "step": "done", "version": added.version, "id": added.id, "label": added.label })
        }
        Err(error) => json!({ "step": "error", "message": error.to_string() }),
    };
    say(&step);
    result.map(drop)
}

fn capture_for_app(name: &str, target: &Target) -> Result<LoginInfo> {
    let connection = Connection::load()?;
    let scratch = path()?.with_file_name(format!(".capture-{name}"));
    let state = State::locate()?;
    let opens_browser = state
        .config()
        .ok()
        .and_then(|c| {
            c.agents
                .get(name)
                .and_then(|a| a.login.as_ref())
                .map(|l| l.opens_browser)
        })
        .unwrap_or(false);
    let (value, email) = ainkrad_runner::logins::capture_value_on_pty(
        &state,
        name,
        &scratch,
        target.via,
        move |prompt| match prompt {
            Prompt::Open(url) => {
                say(&json!({ "step": "open", "url": url }));
                if !opens_browser {
                    open(&url);
                }
                None
            }
            Prompt::Device(code) => {
                say(&json!({ "step": "device", "code": code }));
                None
            }
            Prompt::Code => {
                say(&json!({ "step": "code" }));
                let mut line = String::new();
                let read = std::io::stdin().lock().read_line(&mut line).ok()?;
                (read > 0).then_some(line)
            }
        },
    )?;
    let value = serde_json::to_value(&value).map_err(|e| Error::Login(e.to_string()))?;
    store(&connection, name, target, email.as_deref(), value)
}

/// One JSON line, flushed at once: the app reads them as they come.
fn say(step: &serde_json::Value) {
    let mut out = std::io::stdout().lock();
    let _ = writeln!(out, "{step}").and_then(|()| out.flush());
}

/// Opens `url` in the browser, quietly.
fn open(url: &str) {
    let opener = if cfg!(target_os = "macos") {
        "open"
    } else {
        "xdg-open"
    };
    let _ = std::process::Command::new(opener)
        .arg(url)
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .status();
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
    open(&code.verification_uri);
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
                let owners: Vec<&str> = (event.data["owners"].as_array().into_iter().flatten())
                    .filter_map(|owner| owner.as_str())
                    .collect();
                println!(
                    "Connected GitHub as {who}, for repos of {}. Every machine can now clone and push them.",
                    owners.join(", ")
                );
                return Ok(());
            }
            // One with an id is a connection GitHub refused, not this login.
            "github.login_failed" if event.data["id"].is_null() => {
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

/// `ainkrad logout <account>`: by id, by label, or an agent that has one account.
pub fn logout(name: &str) -> Result<()> {
    let connection = Connection::load()?;
    let github: Vec<GitHubConnection> = connection.get("/api/github")?;
    let connected: Vec<&GitHubConnection> = (github.iter())
        .filter(|c| {
            c.id.as_str() == name || c.login == name || (name == "github" && github.len() == 1)
        })
        .collect();
    if let [one] = connected.as_slice() {
        connection.request("DELETE", &format!("/api/github/{}", one.id), None)?;
        println!("Removed the GitHub connection {} from Core.", one.login);
        return Ok(());
    }
    if name == "github" {
        return Err(Error::Cli(
            "Core holds no GitHub connection, or more than one. Pick one by its login or id: ainkrad logins".into(),
        ));
    }
    let accounts: Vec<LoginInfo> = connection.get("/api/logins")?;
    let by_id_or_label: Vec<&LoginInfo> = (accounts.iter())
        .filter(|a| a.id.as_str() == name || a.label == name)
        .collect();
    let found: Vec<&LoginInfo> = if by_id_or_label.is_empty() {
        accounts.iter().filter(|a| a.agent == name).collect()
    } else {
        by_id_or_label
    };
    let account = match found.as_slice() {
        [one] => *one,
        [] => {
            return Err(Error::Cli(format!(
                "Core holds no account called {name}. See: ainkrad logins"
            )));
        }
        _ => {
            return Err(Error::Cli(format!(
                "{name} names more than one account. Pick one by its id: ainkrad logins"
            )));
        }
    };
    connection.request("DELETE", &format!("/api/logins/{}", account.id), None)?;
    println!(
        "Removed {} ({}) from Core. Sessions use the agent's next account, or the machine's own login.",
        account.label, account.agent
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::opencode_via;

    #[test]
    fn a_provider_sign_in_becomes_opencodes_arguments_and_nothing_else() {
        let via = opencode_via(
            "opencode",
            Some("github-copilot".into()),
            Some("device".into()),
            vec!["deploymentType=github.com".into()],
        )
        .unwrap();
        assert_eq!(
            via,
            [
                "github-copilot",
                "--method",
                "device",
                "--answer",
                "deploymentType=github.com"
            ]
        );
        assert!(
            opencode_via("opencode", None, None, vec![])
                .unwrap()
                .is_empty()
        );
        let flag = opencode_via(
            "opencode",
            Some("--server".into()),
            Some("x".into()),
            vec![],
        );
        assert!(flag.is_err());
        let spaced = opencode_via(
            "opencode",
            Some("openai".into()),
            Some("a b".into()),
            vec![],
        );
        assert!(spaced.is_err());
        let url = opencode_via(
            "opencode",
            Some("https://x.dev/a".into()),
            Some("device".into()),
            vec![],
        );
        assert!(url.is_err());
        let other = opencode_via(
            "claude",
            Some("openai".into()),
            Some("device".into()),
            vec![],
        );
        assert!(other.is_err());
    }
}
