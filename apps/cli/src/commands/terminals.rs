//! Terminals: `terminals`, and `terminal open|attach|end`. Attaching takes over this terminal
//! (raw mode) until the shell exits or Ctrl-] detaches; with stdin piped, its bytes are typed
//! and the command stays attached until the shell exits.

use std::io::{IsTerminal, Write};

use ainkrad_protocol::api::{
    AttachEvent, EndReason, MAX_CELLS, Runner, Session, Terminal, TerminalState, read_output_frame,
};
use ainkrad_runner::{Error, Result};
use futures_util::{SinkExt, StreamExt};
use rustix::termios::{OptionalActions, Termios, tcgetattr, tcgetwinsize, tcsetattr};
use serde_json::json;
use tokio::io::AsyncReadExt;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::protocol::frame::coding::CloseCode;
use tokio_tungstenite::tungstenite::{self, Message};
use tokio_tungstenite::{Connector, connect_async_tls_with_config};

use crate::connection::Connection;
use crate::lookup::{machine_id, machine_name, project_id};
use crate::output::{show, table};

/// The size a terminal opens at when this isn't one and no `--size` is given.
pub(crate) const DEFAULT_SIZE: (u16, u16) = (80, 24);
/// Ctrl-]: detach, leaving the terminal running.
const DETACH: u8 = 0x1d;

/// Where `terminal open` starts.
pub struct Where<'a> {
    pub machine: Option<&'a str>,
    pub project: Option<&'a str>,
    pub repo: Option<&'a str>,
    pub session: Option<&'a str>,
}

/// `ainkrad terminals`.
pub fn list(all: bool, json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let terminals = shown(connection.get("/api/terminals")?, all);
    let machines: Vec<Runner> = connection.get("/api/runners")?;
    show(json, &terminals, |terminals| {
        if terminals.is_empty() {
            return vec!["No terminals. Open one: ainkrad terminal open".into()];
        }
        let rows = terminals.iter().map(|t| {
            vec![
                t.id.to_string(),
                t.title.clone(),
                machine_name(&machines, Some(t.runner_id.to_string())),
                state(t),
                t.last_line.clone().unwrap_or_default(),
            ]
        });
        table(&["ID", "TITLE", "MACHINE", "STATE", "LAST LINE"], rows)
    });
    Ok(())
}

/// Ended terminals leave the list at once, as in the app; `--all` keeps them.
fn shown(terminals: Vec<Terminal>, all: bool) -> Vec<Terminal> {
    (terminals.into_iter())
        .filter(|t| all || t.state != TerminalState::Ended)
        .collect()
}

fn state(terminal: &Terminal) -> String {
    match (&terminal.state, terminal.exit_code, &terminal.signal) {
        (TerminalState::Running, ..) => "running".into(),
        (TerminalState::MachineOffline, ..) => "machine offline".into(),
        (_, Some(code), _) => format!("ended ({code})"),
        (_, _, Some(signal)) => format!("ended ({signal})"),
        _ => "ended".into(),
    }
}

/// `ainkrad terminal open [-m] [-p [--repo]] [-s] [--size]`: opens one and attaches here.
pub fn open(at: Where<'_>, size: Option<(u16, u16)>) -> Result<()> {
    let connection = Connection::load()?;
    let folder = match (at.project, at.session) {
        (Some(_), Some(_)) => {
            return Err(Error::Cli("Pick a project or a session, not both.".into()));
        }
        (Some(project), None) => {
            json!({ "kind": "project", "id": project_id(&connection, Some(project))?, "repo": at.repo })
        }
        (None, Some(session)) => json!({ "kind": "session", "id": session, "repo": at.repo }),
        (None, None) => json!({ "kind": "home" }),
    };
    let runner_id = match (at.machine, at.session) {
        (Some(machine), _) => machine_id(&connection, machine)?,
        (None, Some(session)) => {
            match connection.get::<Session>(&format!("/api/sessions/{session}")) {
                Ok(found) => found.runner_id.to_string(),
                Err(Error::NotFound(_)) => {
                    return Err(Error::Cli(format!(
                        "No AI Session {session}. See: ainkrad sessions"
                    )));
                }
                Err(error) => return Err(error),
            }
        }
        (None, None) => only_machine(&connection)?,
    };
    let (cols, rows) = size.or_else(screen).unwrap_or(DEFAULT_SIZE);
    let body = json!({ "runner_id": runner_id, "folder": folder, "cols": cols, "rows": rows });
    let terminal: Terminal = connection.send("POST", "/api/terminals", Some(&body))?;
    let machines: Vec<Runner> = connection.get("/api/runners").unwrap_or_default();
    let machine = machine_name(&machines, Some(terminal.runner_id.to_string()));
    eprintln!("Opened {} ({machine}). Ctrl-] detaches.", terminal.id);
    attach_to(&connection, terminal.id.as_str(), size, None)
}

pub(crate) fn only_machine(connection: &Connection) -> Result<String> {
    let machines: Vec<Runner> = connection.get("/api/runners")?;
    let online: Vec<&Runner> = machines.iter().filter(|m| m.online).collect();
    match online.as_slice() {
        [only] => Ok(only.id.to_string()),
        [] => Err(Error::Cli(
            "No machine is online. See: ainkrad machines".into(),
        )),
        many => {
            let names: Vec<&str> = many.iter().map(|m| m.name.as_str()).collect();
            Err(Error::Cli(format!(
                "Pick a machine with -m: {}",
                names.join(", ")
            )))
        }
    }
}

/// `ainkrad terminal attach <id> [--size]`.
pub fn attach(id: &str, size: Option<(u16, u16)>) -> Result<()> {
    let connection = Connection::load()?;
    // Said once Core let it attach, not before.
    let hello = format!("Attached to {id}. Ctrl-] detaches.");
    attach_to(&connection, id, size, Some(hello))
}

/// `ainkrad terminal end <id>`.
pub fn end(id: &str) -> Result<()> {
    let connection = Connection::load()?;
    let missing = || Error::Cli(format!("No terminal {id}. See: ainkrad terminals"));
    let path = format!("/api/terminals/{id}");
    let terminal: Terminal = match connection.get(&path) {
        Err(Error::NotFound(_)) => return Err(missing()),
        other => other?,
    };
    // On an ended terminal, End removes it from the list.
    let ended = terminal.state == TerminalState::Ended;
    connection.request("DELETE", &path, None)?;
    println!("{}", end_said(ended, id));
    Ok(())
}

/// What `end` did: ended a running terminal, or removed an ended one.
fn end_said(was_ended: bool, id: &str) -> String {
    if was_ended {
        format!("Removed {id}.")
    } else {
        format!("Ended {id}.")
    }
}

/// A terminal that ended as its exit frame would have said it, for one that ended before
/// this command could attach.
fn exit_of(terminal: &Terminal) -> AttachEvent {
    AttachEvent::Exit {
        reason: terminal.reason.clone().unwrap_or(EndReason::Ended),
        code: terminal.exit_code,
        signal: terminal.signal.clone(),
        error: terminal.error.clone(),
    }
}

/// This terminal's size, when stdout is one.
pub(crate) fn screen() -> Option<(u16, u16)> {
    let size = tcgetwinsize(std::io::stdout()).ok()?;
    (size.ws_col > 0 && size.ws_row > 0).then_some((size.ws_col, size.ws_row))
}

pub(crate) fn attach_to(
    connection: &Connection,
    id: &str,
    size: Option<(u16, u16)>,
    hello: Option<String>,
) -> Result<()> {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|e| Error::Cli(e.to_string()))?;
    let tty = std::io::stdin().is_terminal();
    let _raw = tty.then(Raw::new).flatten();
    let ended = runtime.block_on(relay(connection, id, size, tty, hello));
    // Not a plain drop: a read of stdin still pending would hold it until the next key.
    runtime.shutdown_background();
    drop(_raw);
    match ended? {
        Ended::Detached => eprintln!("\r\nDetached. Attach again: ainkrad terminal attach {id}"),
        Ended::Exit(exit) => eprintln!("\r\n{}", ended_how(&exit)),
    }
    Ok(())
}

/// How a terminal ended, in one sentence. This command never ends one itself (Ctrl-]
/// detaches), so an `ended` reason came from somewhere else.
fn ended_how(exit: &AttachEvent) -> String {
    let AttachEvent::Exit {
        reason,
        code,
        signal,
        error,
    } = exit
    else {
        return "The terminal ended.".into();
    };
    match (reason, code, signal) {
        (EndReason::Failed, ..) => format!(
            "The terminal couldn't start: {}",
            error.as_deref().unwrap_or("its machine didn't say why.")
        ),
        (EndReason::Ended, ..) => "The terminal was ended from another device.".into(),
        (EndReason::Idle, ..) => "The terminal closed after a day unwatched and idle.".into(),
        (EndReason::MachineRestarted, ..) => "The terminal ended: its machine restarted.".into(),
        (EndReason::MachineRemoved, ..) => "The terminal ended: its machine was removed.".into(),
        (_, Some(code), _) => format!("The terminal ended (exit code {code})."),
        (_, _, Some(signal)) => format!("The terminal ended (signal {signal})."),
        _ => "The terminal ended.".into(),
    }
}

enum Ended {
    Detached,
    Exit(AttachEvent),
}

type Socket =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

/// Keeps the socket up (reattaching from the offset held if Core drops a slow viewer) and
/// relays both ways.
async fn relay(
    connection: &Connection,
    id: &str,
    size: Option<(u16, u16)>,
    tty: bool,
    mut hello: Option<String>,
) -> Result<Ended> {
    use tokio::signal::unix::{SignalKind, signal};
    let mut resized = signal(SignalKind::window_change()).map_err(|e| Error::Cli(e.to_string()))?;
    let mut stdin = tokio::io::stdin();
    let (mut typing, mut chunk) = (true, vec![0u8; 16 * 1024]);
    let mut after: Option<u64> = None;
    let mut out = std::io::stdout();
    loop {
        let mut socket = connect(connection, id, after).await?;
        if let Some(hello) = hello.take() {
            eprintln!("{hello}");
        }
        if let Some((cols, rows)) = size.or_else(|| tty.then(screen).flatten()) {
            send_resize(&mut socket, cols, rows).await?;
        }
        loop {
            tokio::select! {
                frame = socket.next() => match frame {
                    Some(Ok(Message::Binary(frame))) => {
                        let Some((offset, data)) = read_output_frame(&frame) else { continue };
                        let _ = out.write_all(data).and_then(|()| out.flush());
                        after = Some(offset + data.len() as u64);
                    }
                    Some(Ok(Message::Text(text))) => match serde_json::from_str::<AttachEvent>(&text) {
                        Ok(AttachEvent::Reset { offset }) => {
                            if tty {
                                let _ = out.write_all(b"\x1b[H\x1b[2J");
                            }
                            after = Some(offset);
                        }
                        Ok(exit @ AttachEvent::Exit { .. }) => return Ok(Ended::Exit(exit)),
                        _ => {}
                    },
                    Some(Ok(Message::Close(Some(close)))) if u16::from(close.code) == ainkrad_protocol::api::CLOSE_BEHIND => break,
                    Some(Ok(Message::Close(close))) => {
                        if close.as_ref().is_some_and(|c| c.code == CloseCode::Normal) {
                            return Ok(Ended::Exit(AttachEvent::Unknown));
                        }
                        let why = close.map(|c| c.reason.to_string()).unwrap_or_default();
                        return Err(Error::Cli(format!("Core closed the terminal: {why}")));
                    }
                    None | Some(Err(_)) => return Err(Error::Cli("The connection to Core broke.".into())),
                    Some(Ok(_)) => {}
                },
                read = stdin.read(&mut chunk), if typing => match read {
                    Ok(0) | Err(_) => typing = false,
                    Ok(n) => {
                        let typed = &chunk[..n];
                        if tty && typed.contains(&DETACH) {
                            let _ = socket.close(None).await;
                            return Ok(Ended::Detached);
                        }
                        socket.send(Message::binary(typed.to_vec())).await.map_err(broke)?;
                    }
                },
                _ = resized.recv(), if tty => {
                    if let Some((cols, rows)) = screen() {
                        send_resize(&mut socket, cols, rows).await?;
                    }
                }
            }
        }
    }
}

async fn send_resize(socket: &mut Socket, cols: u16, rows: u16) -> Result<()> {
    let resize = json!({ "t": "resize", "cols": cols, "rows": rows }).to_string();
    socket.send(Message::text(resize)).await.map_err(broke)
}

fn broke(error: tungstenite::Error) -> Error {
    Error::Cli(format!("The connection to Core broke: {error}"))
}

async fn connect(connection: &Connection, id: &str, after: Option<u64>) -> Result<Socket> {
    let base = connection.core_url.replacen("http", "ws", 1);
    let query = after.map(|a| format!("?after={a}")).unwrap_or_default();
    let url = format!("{base}/api/terminals/{id}/attach{query}");
    let cli = |e: &dyn std::fmt::Display| Error::Cli(e.to_string());
    let mut request = url.into_client_request().map_err(|e| cli(&e))?;
    let bearer = format!("Bearer {}", connection.token)
        .parse()
        .map_err(|e| cli(&e))?;
    request.headers_mut().insert("authorization", bearer);
    let tls = ainkrad_runner::link::tls().map_err(|e| cli(&e))?;
    match connect_async_tls_with_config(request, None, false, Some(Connector::Rustls(tls))).await {
        Ok((socket, _)) => Ok(socket),
        Err(tungstenite::Error::Http(response)) => Err(Error::Cli(match response.status().as_u16() {
            404 => format!("No terminal {id}. See: ainkrad terminals"),
            // It ended (maybe it never started) before it could attach: say how.
            409 => match connection.get::<Terminal>(&format!("/api/terminals/{id}")) {
                Ok(terminal) => ended_how(&exit_of(&terminal)),
                Err(_) => "This terminal has ended.".into(),
            },
            503 => "Its machine isn't connected.".into(),
            401 => "This computer was removed from Core. Connect again: ainkrad connect <url> --code XXXX-XXXX".into(),
            status => format!("Core refused the terminal ({status})."),
        })),
        Err(error) => Err(Error::Unreachable {
            url: connection.core_url.clone(),
            reason: error.to_string(),
        }),
    }
}

/// Raw mode while attached: every key goes to the remote shell. Restored on drop.
struct Raw(Termios);

impl Raw {
    fn new() -> Option<Self> {
        let stdin = std::io::stdin();
        let saved = tcgetattr(&stdin).ok()?;
        let mut raw = saved.clone();
        raw.make_raw();
        tcsetattr(&stdin, OptionalActions::Now, &raw).ok()?;
        Some(Self(saved))
    }
}

impl Drop for Raw {
    fn drop(&mut self) {
        let _ = tcsetattr(std::io::stdin(), OptionalActions::Now, &self.0);
    }
}

/// `--size 100x30`.
pub fn parse_size(text: &str) -> std::result::Result<(u16, u16), String> {
    let parsed = text
        .split_once(['x', 'X'])
        .and_then(|(c, r)| Some((c.parse::<u16>().ok()?, r.parse::<u16>().ok()?)))
        .filter(|&(c, r)| (1..=MAX_CELLS).contains(&c) && (1..=MAX_CELLS).contains(&r));
    parsed.ok_or_else(|| "use COLSxROWS, like 100x30".into())
}

#[cfg(test)]
mod tests {
    #[test]
    fn ended_terminals_show_only_with_all() {
        let terminal = |id: &str, state: &str| -> super::Terminal {
            serde_json::from_value(serde_json::json!({
                "id": id, "runner_id": "dev_1", "folder": { "kind": "home" }, "title": "Home",
                "state": state, "created_at": "2026-12-16T10:00:00Z", "updated_at": "2026-12-16T10:00:00Z"
            }))
            .unwrap()
        };
        let all = || {
            vec![
                terminal("trm_1", "running"),
                terminal("trm_2", "ended"),
                terminal("trm_3", "machine_offline"),
            ]
        };
        let ids = |list: Vec<super::Terminal>| {
            list.into_iter()
                .map(|t| t.id.to_string())
                .collect::<Vec<_>>()
        };
        assert_eq!(ids(super::shown(all(), false)), ["trm_1", "trm_3"]);
        assert_eq!(ids(super::shown(all(), true)), ["trm_1", "trm_2", "trm_3"]);
        assert!(
            super::shown(vec![terminal("trm_2", "ended")], false).is_empty(),
            "none running: the empty line"
        );
    }

    #[test]
    fn end_says_what_it_did_and_a_failed_start_says_why() {
        assert_eq!(super::end_said(false, "trm_1"), "Ended trm_1.");
        assert_eq!(super::end_said(true, "trm_1"), "Removed trm_1.");
        let failed: super::Terminal = serde_json::from_value(serde_json::json!({
            "id": "trm_1", "runner_id": "dev_1", "folder": { "kind": "session", "id": "ses_1" },
            "title": "Fix it", "state": "ended", "reason": "failed",
            "error": "This AI Session has no folder on this machine.",
            "created_at": "2026-12-16T10:00:00Z", "updated_at": "2026-12-16T10:00:00Z"
        }))
        .unwrap();
        assert_eq!(
            super::ended_how(&super::exit_of(&failed)),
            "The terminal couldn't start: This AI Session has no folder on this machine."
        );
    }

    #[test]
    fn endings_read_as_sentences() {
        use ainkrad_protocol::api::{AttachEvent, EndReason};
        let exit = |reason, code, error: Option<&str>| AttachEvent::Exit {
            reason,
            code,
            signal: None,
            error: error.map(Into::into),
        };
        assert_eq!(
            super::ended_how(&exit(EndReason::Exited, Some(3), None)),
            "The terminal ended (exit code 3)."
        );
        assert_eq!(
            super::ended_how(&exit(EndReason::Ended, None, None)),
            "The terminal was ended from another device."
        );
        assert_eq!(
            super::ended_how(&exit(
                EndReason::Failed,
                None,
                Some("This AI Session has no folder on this machine.")
            )),
            "The terminal couldn't start: This AI Session has no folder on this machine."
        );
    }

    #[test]
    fn a_project_and_a_session_reach_the_command_own_check() {
        use clap::Parser;
        let parsed =
            crate::cli::Cli::try_parse_from(["ainkrad", "terminal", "open", "-p", "x", "-s", "y"]);
        assert!(
            parsed.is_ok(),
            "clap no longer refuses it; `open` says it in its own words"
        );
    }

    #[test]
    fn sizes_read_as_cols_by_rows() {
        assert_eq!(super::parse_size("100x30"), Ok((100, 30)));
        assert!(super::parse_size("0x30").is_err());
        assert!(super::parse_size("wide").is_err());
    }
}
