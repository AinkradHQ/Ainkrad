//! Daily work with sessions: `run`, `sessions`, `follow`, `say`, `answer`, `cancel`, `end`, `diff`.

use ainkrad_protocol::api::{Runner, Session};
use ainkrad_runner::{Error, Result};
use serde_json::{Value, json};

use crate::commands::follow::{self, Follow, listen, send_answer};
use crate::connection::Connection;
use crate::lookup::{machine_id, project_id};
use crate::output::{print_json, show, state_name, table};

/// `ainkrad run "<prompt>" [-p project] [-a agent] [-m machine]`.
pub fn run(prompt: &str, project: Option<&str>, agent: &str, machine: Option<&str>) -> Result<()> {
    let connection = Connection::load()?;
    let project = project_id(&connection, project)?;
    let runner_id = machine.map(|m| machine_id(&connection, m)).transpose()?;
    let inputs = listen(&connection)?;
    let body =
        json!({ "project_id": project, "agent": agent, "prompt": prompt, "runner_id": runner_id });
    let session: Session = match connection.send("POST", "/api/sessions", Some(&body)) {
        Err(Error::Core(said)) if machine.is_none() => return Err(pick_machine(&connection, said)),
        other => other?,
    };
    follow::session(&connection, session.id.as_ref(), inputs, Follow::Turn)
}

/// Core couldn't choose a machine by itself: with several online, say how to pick one.
fn pick_machine(connection: &Connection, said: String) -> Error {
    let machines: Vec<Runner> = connection.get("/api/runners").unwrap_or_default();
    let online: Vec<&str> = machines
        .iter()
        .filter(|m| m.online)
        .map(|m| m.name.as_str())
        .collect();
    if online.len() < 2 {
        return Error::Core(said);
    }
    Error::Cli(format!(
        "More than one machine is online. Pick one with -m: {}",
        online.join(", ")
    ))
}

/// `ainkrad follow <session>`.
pub fn follow(id: &str) -> Result<()> {
    let connection = for_session(id)?;
    let inputs = listen(&connection)?;
    follow::session(&connection, id, inputs, Follow::All)
}

/// `ainkrad say <session> "<text>"`: the next message, then the turn it starts.
pub fn say(id: &str, text: &str) -> Result<()> {
    let connection = for_session(id)?;
    let inputs = listen(&connection)?;
    let body = json!({ "text": text });
    connection.request("POST", &format!("/api/sessions/{id}/prompt"), Some(&body))?;
    follow::session(&connection, id, inputs, Follow::NewTurn)
}

/// `ainkrad sessions [-p project]`.
pub fn list(project: Option<&str>, json: bool) -> Result<()> {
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
        let rows = sessions.iter().map(|s| {
            vec![
                s.id.to_string(),
                state_name(&s.state),
                s.agent.clone(),
                // A working session also says what it is doing, as the Mac's Machines rows do.
                match &s.step {
                    Some(step) => format!("{} · {step}", s.title),
                    None => s.title.clone(),
                },
            ]
        });
        table(&["ID", "STATE", "AGENT", "TITLE"], rows)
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
    connection.request("POST", &format!("/api/sessions/{id}/{action}"), None)?;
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
        print_json(&diff);
    } else if files.is_empty() {
        println!("No changes yet.");
    } else {
        // Across repos, each path starts with its repo's folder, as in the session: one patch that applies there.
        let repos: std::collections::HashSet<_> =
            files.iter().filter_map(|f| f["repo"].as_str()).collect();
        for file in &files {
            let patch = file["patch"].as_str().unwrap_or_default();
            match file["repo"].as_str() {
                Some(repo) if repos.len() > 1 => print!("{}", in_repo(patch, repo)),
                _ => print!("{patch}"),
            }
        }
    }
    Ok(())
}

/// `patch` with its `a/` and `b/` paths moved under `repo/`.
fn in_repo(patch: &str, repo: &str) -> String {
    let moved = |line: &str| -> String {
        if let Some(rest) = line.strip_prefix("diff --git a/") {
            let rest = rest.replacen(" b/", &format!(" b/{repo}/"), 1);
            format!("diff --git a/{repo}/{rest}")
        } else if let Some(rest) = line.strip_prefix("--- a/") {
            format!("--- a/{repo}/{rest}")
        } else if let Some(rest) = line.strip_prefix("+++ b/") {
            format!("+++ b/{repo}/{rest}")
        } else {
            line.to_owned()
        }
    };
    patch.split_inclusive('\n').map(moved).collect()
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

#[cfg(test)]
mod tests {
    #[test]
    fn a_patch_moves_under_its_repo() {
        let patch = "diff --git a/README.md b/README.md\nindex 1..2 100644\n--- a/README.md\n+++ b/README.md\n@@ -1 +1,2 @@\n a\n+b\n";
        assert_eq!(
            super::in_repo(patch, "web"),
            "diff --git a/web/README.md b/web/README.md\nindex 1..2 100644\n--- a/web/README.md\n+++ b/web/README.md\n@@ -1 +1,2 @@\n a\n+b\n"
        );
        // A new file's `--- /dev/null` stays as it is.
        assert_eq!(
            super::in_repo("--- /dev/null\n+++ b/x\n", "web"),
            "--- /dev/null\n+++ b/web/x\n"
        );
    }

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
