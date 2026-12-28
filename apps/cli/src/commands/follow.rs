//! Following a session: its history, then its live rows, until the turn settles. Keys answer an
//! open question; the first Ctrl-C cancels the turn, the second stops following.

use std::io::{IsTerminal, Read};
use std::sync::mpsc::{Receiver, channel};

use ainkrad_protocol::api::{Ask, Runner, Session, SessionState, SessionUpdateRow, Update};
use ainkrad_runner::{Error, Result};
use serde_json::{Value, json};

use crate::connection::Connection;
use crate::events;
use crate::lookup::machine_name;
use crate::render::{Renderer, keys, per_repo};
use crate::terminal::RawKeys;

/// What the follow loop waits on.
pub enum Input {
    Line(std::io::Result<String>),
    Key(u8),
    Interrupt,
}

/// Opens the event stream, before the action whose rows it must not miss, and reads it, the
/// keyboard (on a terminal) and Ctrl-C on their own threads.
pub fn listen(connection: &Connection) -> Result<Receiver<Input>> {
    let (send, inputs) = channel();
    events::read(connection, send.clone(), Input::Line)?;
    if std::io::stdin().is_terminal() {
        let keys = send.clone();
        std::thread::spawn(move || {
            for byte in std::io::stdin()
                .lock()
                .bytes()
                .map_while(std::result::Result::ok)
            {
                if keys.send(Input::Key(byte)).is_err() {
                    return;
                }
            }
        });
    }
    std::thread::spawn(move || {
        let Ok(runtime) = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
        else {
            return;
        };
        runtime.block_on(async {
            while tokio::signal::ctrl_c().await.is_ok() {
                if send.send(Input::Interrupt).is_err() {
                    return;
                }
            }
        });
    });
    Ok(inputs)
}

/// What to show while following.
#[derive(PartialEq)]
pub enum Follow {
    /// The history, then live rows; stop at once if the session is already settled.
    All,
    /// A turn an action just started: the history, then live rows until the turn settles.
    Turn,
    /// The same, without the history (`say`: it was shown before).
    NewTurn,
}

/// The session's branch for its header: across repos, each repo's branches.
fn branches(session: &Session) -> String {
    let made = || session.branches.iter();
    let mut repos = made().filter_map(|b| b.repo.as_deref());
    let first = repos.next();
    if repos.any(|repo| Some(repo) != first) {
        let named = made().filter_map(|b| Some((b.repo.as_deref()?, b.name.as_str())));
        return format!(", branches {}", per_repo(named));
    }
    session
        .branch
        .as_deref()
        .map(|branch| format!(", branch {branch}"))
        .unwrap_or_default()
}

/// Prints the session's history, then its live rows, until it waits for the next message, ends
/// or fails.
pub fn session(
    connection: &Connection,
    id: &str,
    inputs: Receiver<Input>,
    mode: Follow,
) -> Result<()> {
    let session: Session = connection.get(&format!("/api/sessions/{id}"))?;
    let machines: Vec<Runner> = connection.get("/api/runners")?;
    let tty = std::io::stdout().is_terminal();
    let mut renderer = Renderer::new(tty && std::env::var_os("NO_COLOR").is_none(), tty);
    let title = if session.title.is_empty() {
        "New session"
    } else {
        &session.title
    };
    let branch = branches(&session);
    println!(
        "● {title}  ({} on {}{branch})",
        session.agent,
        machine_name(&machines, Some(session.runner_id.to_string())),
    );
    let mut last = 0;
    let mut more = mode != Follow::NewTurn;
    while more {
        let page: Value = connection.get(&format!("/api/sessions/{id}/updates?after={last}"))?;
        for row in page["updates"].as_array().into_iter().flatten() {
            if let Ok(row) = serde_json::from_value::<SessionUpdateRow>(row.clone()) {
                last = row.seq;
                print!("{}", renderer.row(&row));
            }
        }
        more = !page["next"].is_null();
    }
    let mut ask = session.pending_ask.clone();
    if mode == Follow::All
        && let Some(done) = settled(&session)
    {
        return done;
    }
    if let Some(ask) = &ask {
        hint(id, ask);
    }
    let _keys = RawKeys::new();
    let mut interrupts = 0;
    for input in inputs {
        match input {
            Input::Line(line) => {
                let line = line.map_err(|e| Error::Core(format!("the event stream broke: {e}")))?;
                let Some(event) = events::parse(&line).filter(|event| event.subject == id) else {
                    continue;
                };
                match event.kind.as_str() {
                    "session.update" => {
                        let Ok(row) = serde_json::from_value::<SessionUpdateRow>(event.data) else {
                            continue;
                        };
                        if row.seq <= last {
                            continue;
                        }
                        last = row.seq;
                        print!("{}", renderer.row(&row));
                        match &row.update {
                            Update::Ask(open) => {
                                hint(id, open);
                                ask = Some(open.clone());
                            }
                            Update::Answer { .. } => ask = None,
                            _ => {}
                        }
                    }
                    "session.updated" => {
                        if let Ok(session) = serde_json::from_value::<Session>(event.data)
                            && let Some(done) = settled(&session)
                        {
                            return done;
                        }
                    }
                    _ => {}
                }
            }
            Input::Key(key) => {
                let chosen = ask
                    .as_ref()
                    .and_then(|open| {
                        keys(open)
                            .into_iter()
                            .find(|(k, _)| *k as u32 == u32::from(key))
                    })
                    .map(|(_, option)| option.option_id.clone());
                if let (Some(open), Some(option_id)) = (&ask, chosen) {
                    send_answer(connection, id, open, &option_id)?;
                }
            }
            Input::Interrupt => {
                interrupts += 1;
                if interrupts == 1 {
                    connection.request("POST", &format!("/api/sessions/{id}/cancel"), None)?;
                    eprintln!("\nCancelling the turn… Press Ctrl-C again to stop following.");
                } else {
                    eprintln!(
                        "\nStopped following; the session keeps running. Again: ainkrad follow {id}"
                    );
                    return Ok(());
                }
            }
        }
    }
    Err(Error::Core("the event stream closed".into()))
}

/// How to answer an open question when no key can be read.
fn hint(id: &str, ask: &Ask) {
    if !std::io::stdin().is_terminal() {
        let words: Vec<&str> = keys(ask)
            .iter()
            .map(|(_, o)| match o.kind.as_str() {
                "allow_once" => "allow",
                "allow_always" => "always",
                "reject_once" => "deny",
                _ => o.option_id.as_str(),
            })
            .collect();
        println!("  Answer with: ainkrad answer {id} {}", words.join("|"));
    }
}

pub fn send_answer(connection: &Connection, id: &str, ask: &Ask, option_id: &str) -> Result<()> {
    let body = json!({ "ask_id": ask.ask_id, "option_id": option_id });
    connection.request("POST", &format!("/api/sessions/{id}/answer"), Some(&body))
}

/// The end of following, once the session waits, ends or fails.
fn settled(session: &Session) -> Option<Result<()>> {
    let id = &session.id;
    match &session.state {
        SessionState::Waiting => {
            println!("Your turn. Next: ainkrad say {id} \"…\"   Changes: ainkrad diff {id}");
            Some(Ok(()))
        }
        SessionState::Interrupted => {
            println!("Interrupted. Pick it up again: ainkrad say {id} \"…\"");
            Some(Ok(()))
        }
        SessionState::Ended => Some(Ok(())),
        SessionState::Failed => Some(Err(Error::Cli(format!(
            "The session failed: {}",
            session.error.as_deref().unwrap_or("no reason given")
        )))),
        _ => None,
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use super::*;

    #[test]
    fn the_header_shows_each_repos_branches_across_repos() {
        let session = |branch: &str, branches: Value| -> Session {
            serde_json::from_value(json!({ "id": "ses_1", "project_id": "prj_1", "runner_id": "dev_1",
                "agent": "claude", "title": "t", "state": "waiting", "branch": branch, "branches": branches,
                "mode": null, "pending_ask": null, "usage": { "input": 0, "output": 0, "cached": 0, "cost_usd": null },
                "created_at": "2026-12-04T10:00:00Z", "updated_at": "2026-12-04T10:00:00Z" }))
            .unwrap()
        };
        let one = session("fix/a", json!([{ "repo": "demo", "name": "fix/a" }]));
        assert_eq!(branches(&one), ", branch fix/a");
        let two = session(
            "feat/y",
            json!([{ "repo": "api", "name": "feat/x" }, { "repo": "web", "name": "feat/y" }]),
        );
        assert_eq!(branches(&two), ", branches api: feat/x · web: feat/y");
    }
}
