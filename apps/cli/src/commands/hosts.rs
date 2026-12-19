//! Hosts: `hosts`, `ssh <name>`, `host add` and `keys`. `ssh` opens a host's terminal and
//! attaches here, as `terminal open` does.

use ainkrad_protocol::api::{Host, SshKey, Terminal};
use ainkrad_runner::{Error, Result};
use serde_json::json;

use crate::commands::terminals::{DEFAULT_SIZE, attach_to, only_machine, screen};
use crate::connection::Connection;
use crate::lookup::{machine_id, named};
use crate::output::{show, table};

/// `ainkrad hosts`.
pub fn list(json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let hosts: Vec<Host> = connection.get("/api/hosts")?;
    show(json, &hosts, |hosts| {
        if hosts.is_empty() {
            return vec!["No hosts. Add one: ainkrad host add user@host".into()];
        }
        let rows = hosts.iter().map(|h| {
            vec![
                h.name.clone(),
                address(h),
                h.group.clone().unwrap_or_default(),
                (h.last_connected_at)
                    .map(|at| local_time(at, &jiff::tz::TimeZone::system()))
                    .unwrap_or_else(|| "never".into()),
            ]
        });
        table(&["NAME", "ADDRESS", "GROUP", "LAST CONNECTED"], rows)
    });
    Ok(())
}

/// A time as a clock in `zone` shows it (this computer's, for a person).
fn local_time(at: jiff::Timestamp, zone: &jiff::tz::TimeZone) -> String {
    at.to_zoned_datetime(zone.clone())
        .strftime("%Y-%m-%d %H:%M")
        .to_string()
}

/// `user@host:port`, as a person types it.
fn address(host: &Host) -> String {
    let hostname = if host.hostname.contains(':') {
        format!("[{}]", host.hostname)
    } else {
        host.hostname.clone()
    };
    let user = host
        .user
        .as_deref()
        .map(|u| format!("{u}@"))
        .unwrap_or_default();
    format!("{user}{hostname}:{}", host.port)
}

/// `ainkrad ssh <name> [-m] [--size]`: connects and attaches here.
pub fn ssh(name: &str, machine: Option<&str>, size: Option<(u16, u16)>) -> Result<()> {
    let connection = Connection::load()?;
    let hosts: Vec<Host> = connection.get("/api/hosts")?;
    let host = named(&hosts, name, |h| (&h.name, h.id.to_string()))
        .ok_or_else(|| Error::Cli(format!("No host named `{name}`. See: ainkrad hosts")))?;
    let runner_id = match machine {
        Some(machine) => machine_id(&connection, machine)?,
        None => only_machine(&connection)?,
    };
    let (cols, rows) = size.or_else(screen).unwrap_or(DEFAULT_SIZE);
    let body = json!({ "runner_id": runner_id, "cols": cols, "rows": rows });
    let path = format!("/api/hosts/{}/connect", host.id);
    let terminal: Terminal = connection.send("POST", &path, Some(&body))?;
    eprintln!(
        "Connecting to {} ({}). Ctrl-] detaches.",
        host.name,
        address(host)
    );
    attach_to(&connection, terminal.id.as_str(), size, None)
}

/// `ainkrad host add user@host[:port] [--name] [--group] [--key]`.
pub fn add(
    target: &str,
    name: Option<String>,
    group: Option<String>,
    key: Option<&str>,
    password: bool,
    json: bool,
) -> Result<()> {
    let (user, hostname, port) = parse(target).ok_or_else(|| {
        Error::Cli(format!(
            "`{target}` isn't user@host[:port], like deploy@web.example.com:22."
        ))
    })?;
    let connection = Connection::load()?;
    let password = password.then(read_password).transpose()?;
    let auth = match key {
        None if password.is_some() => json!({ "kind": "password" }),
        None => json!({ "kind": "agent" }),
        Some(wanted) => {
            let keys: Vec<SshKey> = connection.get("/api/ssh-keys")?;
            let found = named(&keys, wanted, |k| (&k.name, k.id.to_string()))
                .ok_or_else(|| Error::Cli(format!("No key named `{wanted}`. See: ainkrad keys")))?;
            json!({ "kind": "key", "key_id": found.id })
        }
    };
    let mut body = json!({ "hostname": hostname, "user": user, "port": port, "name": name, "group": group, "auth": auth });
    let sent_password = password.is_some();
    if let Some(password) = password {
        body["password"] = password.into();
    }
    let host: Host = connection.send("POST", "/api/hosts", Some(&body))?;
    password_kept(sent_password, &host)?;
    show(json, &host, |h| {
        vec![format!(
            "Added {} ({}). Connect: ainkrad ssh {}",
            h.name,
            address(h),
            h.name
        )]
    });
    Ok(())
}

/// A Core from before stored passwords drops the field and answers as if all went well: say
/// so, and fail, rather than let "Added" stand for a password that isn't there.
fn password_kept(sent: bool, host: &Host) -> Result<()> {
    if sent && !host.has_password {
        return Err(Error::Cli(format!(
            "Added {}, but this Core didn't keep its password: update Core, then set the password again.",
            host.name
        )));
    }
    Ok(())
}

/// The host's password: at a prompt that doesn't show it, or one line of stdin.
fn read_password() -> Result<String> {
    use std::io::{BufRead, IsTerminal, Write};
    let stdin = std::io::stdin();
    let hidden = stdin.is_terminal().then(|| Hidden::new(&stdin)).flatten();
    if hidden.is_some() {
        eprint!("Password: ");
        let _ = std::io::stderr().flush();
    }
    let mut line = String::new();
    let read = stdin.lock().read_line(&mut line);
    if hidden.is_some() {
        eprintln!();
    }
    drop(hidden);
    read.map_err(|e| Error::Cli(format!("Couldn't read the password: {e}")))?;
    let password = line.strip_suffix('\n').unwrap_or(&line);
    let password = password.strip_suffix('\r').unwrap_or(password);
    if password.is_empty() {
        return Err(Error::Cli(
            "Give the password: type it, or pipe it in.".into(),
        ));
    }
    Ok(password.to_owned())
}

/// The terminal doesn't show what is typed, until dropped, or until Ctrl-C ends the command
/// (a signal skips `Drop`, so a listener puts the terminal back first, then exits as Ctrl-C does).
struct Hidden(rustix::termios::Termios);

impl Hidden {
    fn new(stdin: &std::io::Stdin) -> Option<Self> {
        use rustix::termios::{LocalModes, tcgetattr, tcsetattr};
        let saved = tcgetattr(stdin).ok()?;
        let restore = saved.clone();
        let (listening, ready) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            use tokio::signal::unix::{SignalKind, signal};
            let runtime = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build();
            let Ok(runtime) = runtime else { return };
            runtime.block_on(async {
                let Ok(mut interrupt) = signal(SignalKind::interrupt()) else {
                    return;
                };
                let _ = listening.send(());
                if interrupt.recv().await.is_some() {
                    shown(&restore);
                    eprintln!();
                    std::process::exit(130);
                }
            });
        });
        // Echo goes off only once Ctrl-C is caught.
        ready.recv().ok()?;
        let mut quiet = saved.clone();
        quiet.local_modes.remove(LocalModes::ECHO);
        tcsetattr(stdin, rustix::termios::OptionalActions::Now, &quiet).ok()?;
        Some(Self(saved))
    }
}

/// Typing shows again.
fn shown(mode: &rustix::termios::Termios) {
    let _ = rustix::termios::tcsetattr(
        std::io::stdin(),
        rustix::termios::OptionalActions::Now,
        mode,
    );
}

impl Drop for Hidden {
    fn drop(&mut self) {
        shown(&self.0);
    }
}

/// `[user@]host[:port]`, with `[…]` around an IPv6 address that has a port.
fn parse(target: &str) -> Option<(Option<&str>, &str, u16)> {
    let (user, rest) = match target.rsplit_once('@') {
        Some((user, rest)) => (Some(user).filter(|u| !u.is_empty()), rest),
        None => (None, target),
    };
    let (host, port) = if let Some(inner) = rest.strip_prefix('[') {
        let (host, after) = inner.split_once(']')?;
        match after.strip_prefix(':') {
            Some(port) => (host, port.parse().ok()?),
            None if after.is_empty() => (host, 22),
            None => return None,
        }
    } else if rest.matches(':').count() == 1 {
        let (host, port) = rest.split_once(':')?;
        (host, port.parse().ok()?)
    } else {
        (rest, 22)
    };
    (!host.is_empty() && port > 0).then_some((user, host, port))
}

/// `ainkrad keys`.
pub fn keys(json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let keys: Vec<SshKey> = connection.get("/api/ssh-keys")?;
    let hosts: Vec<Host> = if json {
        vec![]
    } else {
        connection.get("/api/hosts")?
    };
    show(json, &keys, |keys| {
        if keys.is_empty() {
            return vec!["No keys. The app makes one in Hosts → Keys.".into()];
        }
        let rows = keys.iter().map(|k| {
            let used: Vec<&str> = (hosts.iter())
                .filter(|h| k.used_by.contains(&h.id))
                .map(|h| h.name.as_str())
                .collect();
            vec![
                k.name.clone(),
                k.kind.clone(),
                k.fingerprint.clone(),
                used.join(", "),
            ]
        });
        table(&["NAME", "TYPE", "FINGERPRINT", "USED BY"], rows)
    });
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use ainkrad_protocol::api::HostAuth;

    #[test]
    fn addresses_read_as_a_person_types_them() {
        assert_eq!(
            parse("deploy@web.example.com"),
            Some((Some("deploy"), "web.example.com", 22))
        );
        assert_eq!(parse("web:2222"), Some((None, "web", 2222)));
        assert_eq!(
            parse("root@[2001:db8::1]:2200"),
            Some((Some("root"), "2001:db8::1", 2200))
        );
        assert_eq!(parse("2001:db8::1"), Some((None, "2001:db8::1", 22)));
        assert_eq!(parse("web:0"), None);
        assert_eq!(parse("web:ssh"), None);
        assert_eq!(parse("@"), None);
        let host: Host = serde_json::from_value(json!({
            "id": "hst_1", "name": "v6", "user": "root", "hostname": "2001:db8::1", "port": 22,
            "auth": { "kind": "agent" }, "status": "unknown",
            "created_at": "2026-12-17T10:00:00Z", "updated_at": "2026-12-17T10:00:00Z"
        }))
        .unwrap();
        assert_eq!(address(&host), "root@[2001:db8::1]:22");
        assert_eq!(host.auth, HostAuth::Agent);
        let at: jiff::Timestamp = "2026-12-17T14:17:00Z".parse().unwrap();
        let amman = jiff::tz::TimeZone::fixed(jiff::tz::offset(2));
        assert_eq!(
            local_time(at, &amman),
            "2026-12-17 16:17",
            "the zone's clock, not UTC"
        );
    }

    #[test]
    fn a_password_is_never_an_argument() {
        use clap::Parser;
        let parse = |args: &[&str]| crate::cli::Cli::try_parse_from(args).is_ok();
        assert!(parse(&["ainkrad", "host", "add", "web", "--password"]));
        assert!(
            !parse(&["ainkrad", "host", "add", "web", "--password", "s3cret"]),
            "no value"
        );
        assert!(!parse(&[
            "ainkrad",
            "host",
            "add",
            "web",
            "--password",
            "--key",
            "k"
        ]));
    }

    #[test]
    fn a_password_core_dropped_is_said_and_fails() {
        // An older Core answers without `has_password`.
        let older: Host = serde_json::from_value(json!({
            "id": "hst_1", "name": "web", "hostname": "web", "port": 22,
            "auth": { "kind": "password" }, "status": "unknown",
            "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-19T10:00:00Z"
        }))
        .unwrap();
        let Err(Error::Cli(said)) = password_kept(true, &older) else {
            panic!("a dropped password must fail")
        };
        assert_eq!(
            said,
            "Added web, but this Core didn't keep its password: update Core, then set the password again."
        );
        assert!(
            password_kept(false, &older).is_ok(),
            "none sent, nothing to say"
        );
        let kept = Host {
            has_password: true,
            ..older
        };
        assert!(password_kept(true, &kept).is_ok());
    }
}
