//! Daily work with sessions (E4-3): `run`, `sessions`, `follow`, `say`, `answer`, `cancel`, `end`,
//! `diff`. Following prints the session's history, then its live rows, until the turn settles.

use std::io::{BufRead, IsTerminal, Read};
use std::sync::mpsc::{Receiver, channel};

use ainkrad_protocol::api::{
    Ask, Event, Project, Runner, Session, SessionState, SessionUpdateRow, Update,
};
use ainkrad_runner::join::Core;
use ainkrad_runner::{Error, Result};
use serde_json::{Value, json};

use crate::app::{Connection, machine_id, machine_name, show, table};
use crate::render::{Renderer, keys};

/// What the follow loop waits on.
enum Input {
    Line(std::io::Result<String>),
    Key(u8),
    Interrupt,
}

/// `ainkrad run "<prompt>" [-p project] [-a agent] [-m machine]`.
pub fn run(prompt: &str, project: Option<&str>, agent: &str, machine: Option<&str>) -> Result<()> {
    let connection = Connection::load()?;
    let project = project_id(&connection, project)?;
    let runner_id = machine.map(|m| machine_id(&connection, m)).transpose()?;
    let inputs = listen(&connection)?;
    let body =
        json!({ "project_id": project, "agent": agent, "prompt": prompt, "runner_id": runner_id });
    let session: Session = connection.send("POST", "/api/sessions", Some(&body))?;
    follow_with(&connection, session.id.as_ref(), inputs, Follow::Turn)
}

/// `ainkrad follow <session>`.
pub fn follow(id: &str) -> Result<()> {
    let connection = for_session(id)?;
    let inputs = listen(&connection)?;
    follow_with(&connection, id, inputs, Follow::All)
}

/// `ainkrad say <session> "<text>"`: the next message, then the turn it starts.
pub fn say(id: &str, text: &str) -> Result<()> {
    let connection = for_session(id)?;
    let inputs = listen(&connection)?;
    let _: Option<Value> = connection.send(
        "POST",
        &format!("/api/sessions/{id}/prompt"),
        Some(&json!({ "text": text })),
    )?;
    follow_with(&connection, id, inputs, Follow::NewTurn)
}

/// `ainkrad sessions [-p project]`.
pub fn sessions(project: Option<&str>, json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let path = match project {
        Some(p) => format!(
            "/api/sessions?project={}",
            project_id(&connection, Some(p))?
        ),
        None => "/api/sessions".to_owned(),
    };
    let sessions: Vec<Session> = connection.get(&path)?;
    show(json, &sessions, |sessions| {
        if sessions.is_empty() {
            return vec!["No sessions yet. Start one: ainkrad run \"<prompt>\"".into()];
        }
        let mut rows = vec![["ID", "STATE", "AGENT", "TITLE"].map(String::from).to_vec()];
        rows.extend(sessions.iter().map(|s| {
            vec![
                s.id.to_string(),
                state_name(&s.state),
                s.agent.clone(),
                s.title.clone(),
            ]
        }));
        table(&rows)
    });
    Ok(())
}

/// `ainkrad answer <session> allow|always|deny|<option>`.
pub fn answer(id: &str, choice: &str) -> Result<()> {
    let connection = for_session(id)?;
    let session: Session = connection.get(&format!("/api/sessions/{id}"))?;
    let ask = session
        .pending_ask
        .ok_or_else(|| Error::Cli("This session has no open question.".into()))?;
    let kind = match choice {
        "allow" => Some("allow_once"),
        "always" => Some("allow_always"),
        "deny" => Some("reject_once"),
        _ => None,
    };
    let option = ask
        .options
        .iter()
        .find(|o| {
            Some(o.kind.as_str()) == kind
                || o.option_id == choice
                || o.name.eq_ignore_ascii_case(choice)
        })
        .ok_or_else(|| {
            let names: Vec<&str> = ask.options.iter().map(|o| o.option_id.as_str()).collect();
            Error::Cli(format!(
                "Answer allow, always, deny or one of: {}",
                names.join(", ")
            ))
        })?;
    send_answer(&connection, id, &ask, &option.option_id)?;
    println!("Answered: {}", option.name);
    Ok(())
}

/// `ainkrad cancel <session>` and `ainkrad end <session>`.
pub fn act(id: &str, action: &str) -> Result<()> {
    let connection = for_session(id)?;
    let _: Option<Value> =
        connection.send("POST", &format!("/api/sessions/{id}/{action}"), None)?;
    match action {
        "cancel" => println!("Cancelling the turn. The session stays open: ainkrad say {id} \"…\""),
        _ => println!("Ended the session. Its branch and changes stay on the machine."),
    }
    Ok(())
}

/// `ainkrad diff <session>`: the changes as one patch.
pub fn diff(id: &str, json: bool) -> Result<()> {
    let connection = for_session(id)?;
    let diff: Value = connection.get(&format!("/api/sessions/{id}/diff"))?;
    let files = diff["files"].as_array().cloned().unwrap_or_default();
    if json {
        println!(
            "{}",
            serde_json::to_string_pretty(&diff).unwrap_or_default()
        );
    } else if files.is_empty() {
        println!("No changes yet.");
    } else {
        for file in files {
            print!("{}", file["patch"].as_str().unwrap_or_default());
        }
    }
    Ok(())
}

/// The connection, once `id` is checked to be a session id: it goes into the request path.
fn for_session(id: &str) -> Result<Connection> {
    if !id.starts_with("ses_") || !id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_') {
        return Err(Error::Cli(format!(
            "`{id}` isn't a session id (ses_…). See: ainkrad sessions"
        )));
    }
    Connection::load()
}

/// A project by name or id; with none given, the only project.
fn project_id(connection: &Connection, wanted: Option<&str>) -> Result<String> {
    let projects: Vec<Project> = connection.get("/api/projects")?;
    let found = match wanted {
        Some(wanted) => projects
            .iter()
            .find(|p| p.name.eq_ignore_ascii_case(wanted) || p.id.to_string() == wanted),
        None if projects.len() == 1 => projects.first(),
        None if projects.is_empty() => {
            return Err(Error::Cli(
                "No projects yet. Add one: ainkrad project add <name> --repo owner/name".into(),
            ));
        }
        None => {
            let names: Vec<&str> = projects.iter().map(|p| p.name.as_str()).collect();
            return Err(Error::Cli(format!(
                "Pick a project with -p: {}",
                names.join(", ")
            )));
        }
    };
    found.map(|p| p.id.to_string()).ok_or_else(|| {
        Error::Cli(format!(
            "No project named `{}`. See: ainkrad projects",
            wanted.unwrap_or_default()
        ))
    })
}

/// Opens the event stream, before the action whose rows it must not miss, and reads it, the
/// keyboard (on a terminal) and Ctrl-C on their own threads.
fn listen(connection: &Connection) -> Result<Receiver<Input>> {
    let stream = Core::new(&connection.core_url).stream(&connection.token)?;
    let (send, inputs) = channel();
    let lines = send.clone();
    std::thread::spawn(move || {
        for line in stream.lines() {
            if lines.send(Input::Line(line)).is_err() {
                return;
            }
        }
    });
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

/// Keys arrive one at a time, unechoed, while following; the terminal is restored on drop.
struct RawKeys(bool);

impl RawKeys {
    fn new() -> Self {
        Self(std::io::stdin().is_terminal() && stty(&["-icanon", "-echo", "min", "1"]))
    }
}

impl Drop for RawKeys {
    fn drop(&mut self) {
        if self.0 {
            stty(&["icanon", "echo"]);
        }
    }
}

fn stty(args: &[&str]) -> bool {
    std::process::Command::new("stty")
        .args(args)
        .stdin(std::process::Stdio::inherit())
        .status()
        .is_ok_and(|s| s.success())
}

/// What to show while following.
#[derive(PartialEq)]
enum Follow {
    /// The history, then live rows; stop at once if the session is already settled.
    All,
    /// A turn an action just started: the history, then live rows until the turn settles.
    Turn,
    /// The same, without the history (`say`: it was shown before).
    NewTurn,
}

/// Prints the session's history, then its live rows, until it waits for the next message, ends
/// or fails.
fn follow_with(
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
    println!(
        "● {title}  ({} on {}, branch {})",
        session.agent,
        machine_name(&machines, Some(session.runner_id.to_string())),
        session.branch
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
                let Some(event) = line
                    .strip_prefix("data:")
                    .and_then(|data| serde_json::from_str::<Event>(data.trim()).ok())
                    .filter(|event| event.subject == id)
                else {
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
                    let _: Option<Value> =
                        connection.send("POST", &format!("/api/sessions/{id}/cancel"), None)?;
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

fn send_answer(connection: &Connection, id: &str, ask: &Ask, option_id: &str) -> Result<()> {
    let body = json!({ "ask_id": ask.ask_id, "option_id": option_id });
    let _: Option<Value> =
        connection.send("POST", &format!("/api/sessions/{id}/answer"), Some(&body))?;
    Ok(())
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

fn state_name(state: &SessionState) -> String {
    serde_json::to_value(state)
        .ok()
        .and_then(|v| v.as_str().map(str::to_owned))
        .unwrap_or_else(|| "unknown".into())
}

#[cfg(test)]
mod tests {
    #[test]
    fn only_session_ids_reach_the_request_path() {
        for id in [
            "ses_01M987",
            "abc",
            "ses_1/../../logins",
            "ses_1?state=x",
            "",
        ] {
            let checked = super::for_session(id);
            let refused = matches!(checked, Err(ainkrad_runner::Error::Cli(_)));
            assert_eq!(refused, id != "ses_01M987", "{id}");
        }
    }
}
