//! Terminals (M3 E1): each runs on a machine, in its runner process; Core keeps metadata rows
//! (`terminals`), relays bytes ([`relay`]) and never stores output, in a row, an event or a log.
//!
//! A machine's first hello lists the terminals it runs: the rest of its rows end as
//! `machine_restarted`, and ones Core doesn't know are closed. While its link is down its
//! terminals are `machine_offline`. Ended rows go an hour after they ended; a terminal unwatched
//! and idle for a day is warned (`closes_at`), then closed an hour later.

use ainkrad_protocol::api::{self, AttachEvent, TerminalFolder};
use ainkrad_protocol::ids::TerminalId;
use ainkrad_protocol::link::term::{self, Folder, MAX_PER_MACHINE};
use ainkrad_protocol::link::{Down, Up};
use laravel::db::{self, Json};
use laravel::model::{create, update};
use laravel::validation::invalid;

use crate::event_log;
use crate::hosts::connections;
use crate::http::errors::problem;
use crate::hub::Hub;
use crate::models::{EndReason, Project, Session, TermState, Terminal, Unstored};

pub mod attach;
mod cleanup;
pub mod relay;
mod titles;

pub use cleanup::{Limits, end_if_idle, sweep, sweep_with, touch};

pub use relay::Relay;
pub(crate) use titles::follow_session;

/// A terminal to open, as checked by its handler.
pub struct NewTerminal {
    pub runner_id: String,
    pub folder: TerminalFolder,
    pub cols: u16,
    pub rows: u16,
    pub title: Option<String>,
    /// Run this instead of the login shell (a host's `ssh`).
    pub exec: Option<term::Exec>,
    /// The host it is an ssh session to.
    pub host_id: Option<String>,
}

/// Every terminal, newest first, with its live last line.
pub async fn list() -> laravel::Result<Vec<api::Terminal>> {
    let terminals = Terminal::query().latest(Terminal::created_at).get().await?;
    let (hub, relay) = services().await?;
    Ok(terminals
        .iter()
        .map(|t| t.to_api(hub.online(&t.runner_id), live(&relay, &t.id)))
        .collect())
}

/// One terminal as the API shows it.
pub async fn show(terminal: &Terminal) -> laravel::Result<api::Terminal> {
    let (hub, relay) = services().await?;
    Ok(terminal.to_api(hub.online(&terminal.runner_id), live(&relay, &terminal.id)))
}

fn live(relay: &Relay, id: &str) -> Unstored {
    Unstored {
        last_line: relay.last_line(id),
        title: relay.title(id),
        paused: relay.paused(id),
    }
}

/// Opens a terminal on a linked machine.
pub async fn create(new: NewTerminal) -> laravel::Result<Terminal> {
    let (hub, relay) = services().await?;
    if !hub.online(&new.runner_id) {
        return Err(problem(503, "That machine isn't connected."));
    }
    let (folder, label) = resolve(&new).await?;
    // A project's checkout reaches GitHub with Core's token for the repo's owner, never the
    // machine's own login; a session's folder uses the session's tokens. Read before the row is
    // made, so a failure here leaves nothing behind.
    let github = match &folder {
        Folder::Project { url, .. } => {
            let owner = crate::github::github_repo(url).map(|(owner, _)| owner);
            crate::github::for_start(owner.as_deref()).await?
        }
        _ => None,
    };
    // The cap is counted under the machine's row lock. The row commits before the machine
    // hears `term.open`, so anything it says back (opened, a fast "couldn't start") finds it.
    let terminal = db::transaction(async |_| {
        db::table("devices")
            .filter(db::col("id").eq(&new.runner_id))
            .lock_for_update()
            .value::<String>("id")
            .await?;
        let open = Terminal::query()
            .filter(Terminal::runner_id.eq(&new.runner_id) & Terminal::state.ne(TermState::Ended))
            .count()
            .await?;
        if open >= MAX_PER_MACHINE as u64 {
            return Err(problem(409, term::too_many()));
        }
        // A title given here is a label (a restart keeps the old one); a rename locks the
        // shell's title out, as does an AI Session's folder: its terminal keeps the session's
        // title, not the shell's raw path.
        let renamed = matches!(new.folder, TerminalFolder::Session { .. });
        let terminal = create!(Terminal {
            id: String::from(TerminalId::generate()),
            runner_id: new.runner_id.clone(),
            folder: Json(new.folder.clone()),
            title: new.title.clone().unwrap_or_else(|| label.clone()),
            renamed,
            state: TermState::Running,
            host_id: new.host_id.clone(),
        })
        .await?;
        event_log::append("terminal.created", &terminal.id, terminal.to_event()).await?;
        if let Some(host) = &new.host_id {
            connections::opened(host, &terminal).await?;
        }
        Ok(terminal)
    })
    .await?;
    relay.track(
        &terminal.id,
        &new.runner_id,
        (new.cols, new.rows),
        terminal.renamed,
        false,
    );
    let frame = Down::TermOpen(term::Open {
        term_id: terminal.id.clone().into(),
        folder,
        cols: new.cols,
        rows: new.rows,
        exec: new.exec,
        github,
    });
    if !hub.send(&new.runner_id, frame).await {
        // The machine went offline in between: take the row back (`terminal.deleted` follows
        // the `terminal.created` clients saw), so nothing half-made is left.
        relay.ended(&terminal.id, AttachEvent::Unknown);
        remove(terminal).await?;
        return Err(problem(503, "That machine isn't connected."));
    }
    Ok(terminal)
}

/// What the machine is told to open, and the title it gets unless one was given.
async fn resolve(new: &NewTerminal) -> laravel::Result<(Folder, String)> {
    match &new.folder {
        TerminalFolder::Home => Ok((Folder::Home, "Home".into())),
        TerminalFolder::Project { id, repo } => {
            let project = Project::query()
                .with(Project::repos_in_order())
                .filter(Project::id.eq(id.as_str()) & Project::deleted_at.is_null())
                .first()
                .await?;
            let Some(project) = project else {
                invalid!("folder.id" => "Pick a project that still exists.");
            };
            let found = match repo {
                Some(name) => project.repos.iter().find(|r| &r.name == name),
                None => project.repos.first(),
            };
            let Some(found) = found else {
                if repo.is_some() {
                    invalid!("folder.repo" => "Pick one of the project's repos.");
                }
                invalid!("folder" => "This project has no repo yet: open the terminal in Home.");
            };
            let title = if project.repos.len() > 1 {
                format!("{} · {}", project.name, found.name)
            } else {
                project.name.clone()
            };
            let folder = Folder::Project {
                id: id.clone(),
                repo: found.name.clone(),
                url: found.repo_url.clone(),
                base: found
                    .default_branch
                    .clone()
                    .unwrap_or_else(|| "HEAD".into()),
            };
            Ok((folder, title))
        }
        TerminalFolder::Session { id, repo } => {
            let session = Session::query()
                .filter(Session::id.eq(id.as_str()) & Session::deleted_at.is_null())
                .first()
                .await?;
            let Some(session) = session else {
                invalid!("folder.id" => "Pick an AI Session that still exists.");
            };
            if session.runner_id != new.runner_id {
                invalid!("folder.id" => "That AI Session runs on another machine.");
            }
            if let Some(name) = repo
                && !(session.across_repos() && session.repos.0.iter().any(|r| &r.name == name))
            {
                invalid!("folder.repo" => "Pick one of the AI Session's repos.");
            }
            let folder = Folder::Session {
                id: id.clone(),
                repo: repo.clone(),
            };
            Ok((folder, session.title.clone()))
        }
        TerminalFolder::Unknown => invalid!("folder.kind" => "Pick home, project or session."),
    }
}

pub async fn rename(terminal: &mut Terminal, title: String) -> laravel::Result<()> {
    save_and_announce(terminal, async |terminal| {
        update!(terminal {
            title,
            renamed: true
        })
        .await?;
        Ok(true)
    })
    .await?;
    services().await?.1.renamed(&terminal.id);
    Ok(())
}

/// Writes a change to `terminal` and says `terminal.updated`, in one transaction: the one way
/// a terminal's row changes outside its start and end. `change` says whether it changed
/// anything (a locked re-check may find there is nothing to do).
pub(crate) async fn save_and_announce(
    terminal: &mut Terminal,
    change: impl AsyncFnOnce(&mut Terminal) -> laravel::Result<bool>,
) -> laravel::Result<()> {
    db::transaction(async |_| {
        if change(terminal).await? {
            event_log::append("terminal.updated", &terminal.id, terminal.to_event()).await?;
        }
        Ok(())
    })
    .await
}

/// Sends an allowed signal to the terminal's running command.
pub async fn signal(terminal: &Terminal, signal: term::Signal) -> laravel::Result<()> {
    if terminal.state == TermState::Ended {
        return Err(problem(409, "This terminal has ended."));
    }
    let frame = Down::TermSignal {
        term_id: terminal.id.clone().into(),
        signal,
    };
    let (hub, _) = services().await?;
    if !hub.send(&terminal.runner_id, frame).await {
        return Err(problem(503, "That machine isn't connected."));
    }
    Ok(())
}

/// Ends a terminal now; its machine kills it (on its next hello, when offline).
pub async fn end(terminal: &mut Terminal, reason: EndReason) -> laravel::Result<()> {
    finish(terminal, reason, None, None, None).await?;
    let (hub, _) = services().await?;
    let frame = Down::TermClose {
        term_id: terminal.id.clone().into(),
    };
    hub.send(&terminal.runner_id, frame).await;
    Ok(())
}

/// A machine opened a terminal in `path`: stored, it's a path, not output.
pub async fn opened(runner: &str, opened: term::Opened) -> laravel::Result<()> {
    let id = opened.term_id.as_str();
    let found = Terminal::query()
        .filter(Terminal::id.eq(id) & Terminal::runner_id.eq(runner))
        .first()
        .await?;
    let Some(mut terminal) = found else {
        return Ok(());
    };
    save_and_announce(&mut terminal, async |terminal| {
        update!(terminal {
            path: Some(opened.path)
        })
        .await?;
        Ok(true)
    })
    .await
}

/// Removes an ended terminal.
pub async fn remove(terminal: Terminal) -> laravel::Result<()> {
    services().await?.1.forget(&terminal.id);
    db::transaction(async |_| {
        let id = serde_json::json!({ "id": terminal.id });
        let at = terminal.id.clone();
        connections::forget(&at).await?;
        terminal.delete().await?;
        event_log::append("terminal.deleted", &at, id).await?;
        Ok(())
    })
    .await
}

/// Marks a terminal ended, says so (`terminal.exited`) and closes its viewers. One that ended
/// meanwhile (its exit and the answer that it was idle arrive together) stays as it ended,
/// and `terminal` becomes that row.
async fn finish(
    terminal: &mut Terminal,
    reason: EndReason,
    exit_code: Option<i32>,
    signal: Option<String>,
    error: Option<String>,
) -> laravel::Result<()> {
    let ended = db::transaction(async |_| {
        let now = Terminal::query()
            .filter(Terminal::id.eq(&terminal.id))
            .lock_for_update()
            .first()
            .await?;
        if let Some(row) = now.filter(|row| row.state == TermState::Ended) {
            *terminal = row;
            return Ok(false);
        }
        update!(terminal {
            state: TermState::Ended,
            reason: Some(reason),
            exit_code,
            signal: signal.clone(),
            error: error.clone(),
            closes_at: None,
            ended_at: Some(laravel::now().timestamp())
        })
        .await?;
        connections::closed(terminal).await?;
        event_log::append("terminal.exited", &terminal.id, terminal.to_event()).await?;
        Ok(true)
    })
    .await?;
    if !ended {
        return Ok(());
    }
    let (_, relay) = services().await?;
    let exit = AttachEvent::Exit {
        reason: reason.into(),
        code: exit_code,
        signal,
        error,
    };
    relay.ended(&terminal.id, exit);
    Ok(())
}

/// A machine says a terminal ended or never started.
pub async fn exited(runner: &str, exit: term::Exit) -> laravel::Result<()> {
    let found = Terminal::query()
        .filter(Terminal::id.eq(exit.term_id.as_str()) & Terminal::runner_id.eq(runner))
        .first()
        .await?;
    match found {
        Some(mut terminal) if terminal.state != TermState::Ended => {
            let reason = EndReason::from_api(&exit.reason);
            finish(&mut terminal, reason, exit.code, exit.signal, exit.error).await
        }
        // The shell exited while the link was down, and the hello before this exit (sent
        // first on the new link) ended it as restarted: the real exit replaces that.
        Some(mut terminal) if terminal.reason == Some(EndReason::MachineRestarted) => {
            let reason = Some(EndReason::from_api(&exit.reason));
            let (exit_code, signal, error) = (exit.code, exit.signal, exit.error);
            save_and_announce(&mut terminal, async |terminal| {
                update!(terminal {
                    reason,
                    exit_code,
                    signal,
                    error
                })
                .await?;
                connections::closed(terminal).await?;
                Ok(true)
            })
            .await
        }
        _ => {
            services()
                .await?
                .1
                .ended(exit.term_id.as_str(), AttachEvent::Unknown);
            Ok(())
        }
    }
}

/// A machine's first hello: its terminals are back, ended, or unknown (returned, to close).
pub async fn on_hello(runner: &str, marks: &[term::Mark]) -> laravel::Result<Vec<Down>> {
    let rows = Terminal::query()
        .filter(Terminal::runner_id.eq(runner) & Terminal::state.ne(TermState::Ended))
        .get()
        .await?;
    let (_, relay) = services().await?;
    for mut row in rows.iter().cloned() {
        match marks.iter().find(|m| m.id.as_str() == row.id) {
            Some(mark) => {
                let warned = row.closes_at.is_some();
                relay.track(&row.id, runner, (mark.cols, mark.rows), row.renamed, warned);
                if row.state != TermState::Running {
                    set_state(&mut row, TermState::Running).await?;
                }
            }
            None => finish(&mut row, EndReason::MachineRestarted, None, None, None).await?,
        }
    }
    Ok(marks
        .iter()
        .filter(|m| !rows.iter().any(|r| r.id == m.id.as_str()))
        .map(|m| Down::TermClose {
            term_id: m.id.clone(),
        })
        .collect())
}

/// A machine was removed from Core: its terminals end now (it can't link to say otherwise).
pub async fn machine_removed(runner: &str) -> laravel::Result<()> {
    let rows = Terminal::query()
        .filter(Terminal::runner_id.eq(runner) & Terminal::state.ne(TermState::Ended))
        .get()
        .await?;
    for mut row in rows {
        finish(&mut row, EndReason::MachineRemoved, None, None, None).await?;
    }
    Ok(())
}

/// A machine's link dropped.
pub async fn offline(runner: &str) -> laravel::Result<()> {
    services().await?.1.offline(runner);
    let rows = Terminal::query()
        .filter(Terminal::runner_id.eq(runner) & Terminal::state.eq(TermState::Running))
        .get()
        .await?;
    for mut row in rows {
        set_state(&mut row, TermState::MachineOffline).await?;
    }
    Ok(())
}

/// Moves a terminal between running and machine offline, unless something else changed its
/// state since it was read (it ended meanwhile, say): checked under the row's lock.
async fn set_state(terminal: &mut Terminal, state: TermState) -> laravel::Result<()> {
    let read = terminal.state;
    save_and_announce(terminal, async |terminal| {
        let now = Terminal::query()
            .filter(Terminal::id.eq(&terminal.id))
            .lock_for_update()
            .first()
            .await?;
        if now.is_none_or(|row| row.state != read) {
            return Ok(false);
        }
        update!(terminal { state }).await?;
        Ok(true)
    })
    .await
}

/// Terminal bytes and lines from a machine, to their viewers; a terminal Core doesn't relay is
/// closed on the machine.
pub async fn relay_frame(hub: &Hub, runner: &str, frame: Up) -> laravel::Result<()> {
    let relay = laravel::resolve::<Relay>().await?;
    let (term_id, known) = match frame {
        Up::TermOutput(o) => {
            let known = relay.output(o.term_id.as_str(), o.offset, o.data.into());
            (o.term_id, known)
        }
        Up::TermReplay(r) => {
            relay.replay(r.term_id.as_str(), r.viewer, r.offset, r.data.into());
            return Ok(());
        }
        // A shell's title lives in memory like its last line: it can hold a typed command.
        Up::TermLine(line) => {
            let id = line.term_id.clone();
            (id.clone(), relay.status(id.as_str(), line))
        }
        _ => return Ok(()),
    };
    if !known {
        // Not `send`: this runs inside the link's own loop, which drains that channel.
        hub.try_send(runner, Down::TermClose { term_id });
    }
    Ok(())
}

pub(crate) async fn services() -> laravel::Result<(
    impl std::ops::Deref<Target = Hub>,
    impl std::ops::Deref<Target = Relay>,
)> {
    Ok((
        laravel::resolve::<Hub>().await?,
        laravel::resolve::<Relay>().await?,
    ))
}
