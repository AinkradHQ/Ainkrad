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
use laravel::prelude::*;
use laravel::validation::invalid;

use crate::event_log;
use crate::http::errors::problem;
use crate::hub::Hub;
use crate::models::{EndReason, LiveTerminal, Project, Session, TermState, Terminal};

pub mod attach;
pub mod relay;

pub use relay::Relay;

/// How long things wait, in seconds; the sweep's tests shorten them.
#[derive(Clone, Copy)]
pub struct Limits {
    /// An ended terminal is removed this long after it ended.
    pub ended_kept: i64,
    /// Unwatched and idle this long, a terminal is warned…
    pub idle_after: i64,
    /// …and closed this long after the warning.
    pub warn_for: i64,
}

impl Default for Limits {
    fn default() -> Self {
        Self {
            ended_kept: 3600,
            idle_after: 24 * 3600,
            warn_for: 3600,
        }
    }
}

/// A terminal to open, as checked by its handler.
pub struct NewTerminal {
    pub runner_id: String,
    pub folder: TerminalFolder,
    pub cols: u16,
    pub rows: u16,
    pub title: Option<String>,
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

fn live(relay: &Relay, id: &str) -> LiveTerminal {
    LiveTerminal {
        last_line: relay.last_line(id),
        title: relay.title(id),
        path: relay.path(id),
    }
}

/// Opens a terminal on a linked machine.
pub async fn create(new: NewTerminal) -> laravel::Result<Terminal> {
    let (hub, relay) = services().await?;
    if !hub.online(&new.runner_id) {
        return Err(problem(503, "That machine isn't connected."));
    }
    let (folder, label) = resolve(&new).await?;
    let id = String::from(TerminalId::generate());
    // One transaction: the cap is counted under the machine's row lock, and a machine that
    // drops before it hears `term.open` leaves nothing behind (503).
    let mut terminal = db::transaction(async |_| {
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
        // A title given here is a label (a restart keeps the old one); only a rename locks
        // the shell's title out.
        let terminal = create!(Terminal {
            id: id.clone(),
            runner_id: new.runner_id.clone(),
            folder: Json(new.folder.clone()),
            title: new.title.clone().unwrap_or_else(|| label.clone()),
            renamed: false,
            state: TermState::Running,
        })
        .await?;
        event_log::append("terminal.created", &terminal.id, terminal.to_event()).await?;
        relay.track(&id, &new.runner_id, (new.cols, new.rows), false);
        let frame = Down::TermOpen(term::Open {
            term_id: id.clone().into(),
            folder: folder.clone(),
            cols: new.cols,
            rows: new.rows,
        });
        if !hub.send(&new.runner_id, frame).await {
            relay.ended(&id, AttachEvent::Unknown);
            return Err(problem(503, "That machine isn't connected."));
        }
        Ok(terminal)
    })
    .await?;
    // Its folder may have come back before this row was committed.
    if let Some(path) = relay.path(&id) {
        update!(terminal { path: Some(path) }).await?;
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
    db::transaction(async |_| {
        update!(terminal {
            title,
            renamed: true
        })
        .await?;
        services().await?.1.renamed(&terminal.id);
        event_log::append("terminal.updated", &terminal.id, terminal.to_event()).await?;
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

/// A machine opened a terminal in `path`: kept for `GET /terminals` (a path, not output).
pub async fn opened(runner: &str, opened: term::Opened) -> laravel::Result<()> {
    let id = opened.term_id.as_str();
    services().await?.1.set_path(id, opened.path.clone());
    let found = Terminal::query()
        .filter(Terminal::id.eq(id) & Terminal::runner_id.eq(runner))
        .first()
        .await?;
    let Some(mut terminal) = found else {
        return Ok(());
    };
    db::transaction(async |_| {
        update!(terminal {
            path: Some(opened.path.clone())
        })
        .await?;
        event_log::append("terminal.updated", &terminal.id, terminal.to_event()).await?;
        Ok(())
    })
    .await
}

/// Someone attached: an idle warning is over, at once and for every client.
pub async fn touch(terminal: &mut Terminal) -> laravel::Result<()> {
    services().await?.1.set_warned(&terminal.id, false);
    if terminal.closes_at.is_none() {
        return Ok(());
    }
    db::transaction(async |_| {
        update!(terminal { closes_at: None }).await?;
        event_log::append("terminal.updated", &terminal.id, terminal.to_event()).await?;
        Ok(())
    })
    .await
}

/// Removes an ended terminal.
pub async fn remove(terminal: Terminal) -> laravel::Result<()> {
    services().await?.1.forget(&terminal.id);
    db::transaction(async |_| {
        let id = serde_json::json!({ "id": terminal.id });
        let at = terminal.id.clone();
        terminal.delete().await?;
        event_log::append("terminal.deleted", &at, id).await?;
        Ok(())
    })
    .await
}

/// Marks a terminal ended, says so (`terminal.exited`) and closes its viewers.
async fn finish(
    terminal: &mut Terminal,
    reason: EndReason,
    exit_code: Option<i32>,
    signal: Option<String>,
    error: Option<String>,
) -> laravel::Result<()> {
    db::transaction(async |_| {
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
        event_log::append("terminal.exited", &terminal.id, terminal.to_event()).await?;
        Ok(())
    })
    .await?;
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
                relay.track(&row.id, runner, (mark.cols, mark.rows), row.renamed);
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

async fn set_state(terminal: &mut Terminal, state: TermState) -> laravel::Result<()> {
    db::transaction(async |_| {
        update!(terminal { state }).await?;
        event_log::append("terminal.updated", &terminal.id, terminal.to_event()).await?;
        Ok(())
    })
    .await
}

/// Every minute: removes old ended terminals, and warns, then closes, idle unwatched ones.
pub async fn sweep() -> laravel::Result<()> {
    sweep_with(Limits::default()).await
}

pub async fn sweep_with(limits: Limits) -> laravel::Result<()> {
    let now = laravel::now().timestamp();
    let old = Terminal::query()
        .filter(
            Terminal::state.eq(TermState::Ended)
                & Terminal::ended_at.le(now - limits.ended_kept.seconds()),
        )
        .get()
        .await?;
    for terminal in old {
        remove(terminal).await?;
    }
    let (hub, relay) = services().await?;
    for activity in relay.activity() {
        let busy = activity.watched || activity.idle_for.as_secs() < limits.idle_after as u64;
        // Only two cases change anything: idle and not yet warned, or warned and busy again.
        if busy != activity.warned {
            continue;
        }
        let Some(mut terminal) = Terminal::find(&activity.id).await? else {
            continue;
        };
        if terminal.state == TermState::Ended {
            continue;
        }
        let closes_at = (!busy).then(|| now + limits.warn_for.seconds());
        db::transaction(async |_| {
            update!(terminal { closes_at }).await?;
            event_log::append("terminal.updated", &terminal.id, terminal.to_event()).await?;
            Ok(())
        })
        .await?;
        relay.set_warned(&activity.id, !busy);
    }
    let due = Terminal::query()
        .filter(Terminal::state.ne(TermState::Ended) & Terminal::closes_at.le(now))
        .get()
        .await?;
    for mut terminal in due {
        let watched = relay
            .activity()
            .iter()
            .any(|a| a.id == terminal.id && a.watched);
        if !watched && hub.online(&terminal.runner_id) {
            end(&mut terminal, EndReason::Idle).await?;
        }
    }
    Ok(())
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
            let known = relay.status(line.term_id.as_str(), line.text, line.title);
            (line.term_id, known)
        }
        _ => return Ok(()),
    };
    if !known {
        // Not `send`: this runs inside the link's own loop, which drains that channel.
        hub.try_send(runner, Down::TermClose { term_id });
    }
    Ok(())
}

async fn services() -> laravel::Result<(
    impl std::ops::Deref<Target = Hub>,
    impl std::ops::Deref<Target = Relay>,
)> {
    Ok((
        laravel::resolve::<Hub>().await?,
        laravel::resolve::<Relay>().await?,
    ))
}
