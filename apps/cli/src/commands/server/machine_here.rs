//! The server Core runs on, as a machine the app adds with one click. `core install` sets it up:
//! a user of its own (`ainkrad-machine`, which can't read Core's key or database), its machine
//! service, and a root path unit. Core leaves a one-time ticket in its folder when the app asks
//! (`POST /runners/here`); the path unit then runs `ainkrad core machine-here`, which joins the
//! server as that user and starts its machine.

use std::path::Path;

use ainkrad_protocol::api::MachineTicket;
use ainkrad_runner::Result;
use ainkrad_runner::state::State;

use super::files::{CLI, ENV, setting, with_setting};
use super::system::{Steps, fail, owner, read, ready, remove, run, works, write};

const MACHINE_USER: &str = "ainkrad-machine";
const MACHINE_HOME: &str = "/var/lib/ainkrad-machine";
const MACHINE_DIR: &str = "/var/lib/ainkrad-machine/machine";
/// In Core's own folder (`files::HOME`): only Core and root reach it.
const TICKET: &str = "/var/lib/ainkrad/machine-here.json";
const MACHINE_UNIT: &str = "ainkrad-machine.service";
const JOIN_PATH: &str = "ainkrad-machine-join.path";
/// A unit file and the function that writes its text.
type Unit = (&'static str, fn() -> String);
const UNITS: [Unit; 3] = [
    ("/etc/systemd/system/ainkrad-machine.service", machine_unit),
    (
        "/etc/systemd/system/ainkrad-machine-join.service",
        join_unit,
    ),
    ("/etc/systemd/system/ainkrad-machine-join.path", path_unit),
];

/// The server set up to join when the app asks; whether Core's `.env` changed (Core restarts).
pub fn set_up(steps: &Steps) -> Result<bool> {
    let env = read(ENV)?.unwrap_or_default();
    let env_ready = setting(&env, "MACHINE_HERE_FILE").as_deref() == Some(TICKET);
    let units_ready = UNITS
        .iter()
        .all(|(path, text)| read(path).ok().flatten().as_deref() == Some(&text()));
    let user_ready = works("id", &[MACHINE_USER]) && Path::new(MACHINE_HOME).is_dir();
    if env_ready
        && units_ready
        && user_ready
        && works("systemctl", &["is-enabled", "--quiet", JOIN_PATH])
    {
        steps.fine(&format!(
            "the app can add this server as a machine ({MACHINE_USER})"
        ));
        return Ok(false);
    }
    steps.step(
        &format!("let the app add this server as a machine, as the user {MACHINE_USER}"),
        || {
            if !works("id", &[MACHINE_USER]) {
                let args = [
                    "--system",
                    "--user-group",
                    "--home-dir",
                    MACHINE_HOME,
                    "--create-home",
                    "--shell",
                    "/bin/bash",
                    MACHINE_USER,
                ];
                run("useradd", &args)?;
            }
            run(
                "install",
                &[
                    "-d",
                    "-m",
                    "700",
                    "-o",
                    MACHINE_USER,
                    "-g",
                    MACHINE_USER,
                    MACHINE_HOME,
                ],
            )?;
            for (path, text) in UNITS {
                write(path, &text(), 0o644, None)?;
            }
            run("systemctl", &["daemon-reload"])?;
            run("systemctl", &["enable", "--now", JOIN_PATH])?;
            if !env_ready {
                write(
                    ENV,
                    &with_setting(&env, "MACHINE_HERE_FILE", TICKET),
                    0o600,
                    Some(owner()?),
                )?;
            }
            Ok(())
        },
    )?;
    Ok(!env_ready)
}

/// `ainkrad core machine-here`, run by the path unit: joins this server with Core's ticket.
pub fn join() -> Result<()> {
    ready("machine-here")?;
    let Some(text) = read(TICKET)? else {
        return Ok(());
    };
    // Gone first, so a ticket that fails never fires the path unit again.
    let _ = remove(TICKET);
    let ticket = valid(&text)?;
    let dir = format!("AINKRAD_MACHINE_DIR={MACHINE_DIR}");
    let home = format!("HOME={MACHINE_HOME}");
    let args = [
        "-u",
        MACHINE_USER,
        "--",
        "env",
        &dir,
        &home,
        CLI,
        "machine",
        "join",
        &ticket.core,
        "--code",
        &ticket.code,
        "--no-service",
    ];
    // Joined before: the join keeps a pairing its Core still accepts and refuses to orphan it, so
    // the machine only needs to run again (its service was stopped, or the server rebooted into
    // a failure). A dead pairing is replaced by the join itself.
    let joined_before = State::at(MACHINE_DIR).credentials()?.is_some();
    if let Err(error) = run("runuser", &args)
        && !joined_before
    {
        return Err(error);
    }
    run("systemctl", &["enable", MACHINE_UNIT])?;
    run("systemctl", &["restart", MACHINE_UNIT]).map(drop)
}

/// After `ainkrad core update`: an older install gets the server option, and a machine that runs
/// here moves to the new `ainkrad`. Whether Core's `.env` changed (Core restarts).
pub fn update(steps: &Steps) -> Result<bool> {
    let changed = set_up(steps)?;
    if works("systemctl", &["is-active", "--quiet", MACHINE_UNIT]) {
        steps.step("restart this server's machine on the new ainkrad", || {
            run("systemctl", &["restart", MACHINE_UNIT]).map(drop)
        })?;
    }
    Ok(changed)
}

/// Takes the machine's service and units away; with `purge`, its user and folder too.
pub fn remove_all(steps: &Steps, purge: bool) -> Result<()> {
    if UNITS.iter().any(|(path, _)| Path::new(path).exists()) {
        steps.step("stop this server's machine and remove its services", || {
            let _ = run("systemctl", &["disable", "--now", JOIN_PATH, MACHINE_UNIT]);
            for (path, _) in UNITS {
                let _ = remove(path);
            }
            run("systemctl", &["daemon-reload"]).map(drop)
        })?;
    }
    if purge && works("id", &[MACHINE_USER]) {
        steps.step(
            &format!("delete the user {MACHINE_USER} and {MACHINE_HOME}"),
            || run("userdel", &["--remove", MACHINE_USER]).map(drop),
        )?;
    }
    Ok(())
}

/// The ticket, refused unless it is an address and a code: it comes from Core's folder.
fn valid(text: &str) -> Result<MachineTicket> {
    let ticket: MachineTicket = serde_json::from_str(text)
        .or_else(|error| fail(format!("The machine ticket isn't readable: {error}")))?;
    let address = ticket.core.starts_with("https://") || ticket.core.starts_with("http://");
    let plain = |s: &str| {
        s.chars()
            .all(|c| c.is_ascii_alphanumeric() || ".:/-_".contains(c))
    };
    let code = ticket.code.len() == 9
        && ticket.code.char_indices().all(|(i, c)| {
            if i == 4 {
                c == '-'
            } else {
                c.is_ascii_alphanumeric()
            }
        });
    if !address || !plain(&ticket.core) || !code {
        return fail("The machine ticket has no address and code. Ask again from the app.");
    }
    Ok(ticket)
}

fn machine_unit() -> String {
    format!(
        "# Written by `ainkrad core install`, which overwrites it.
[Unit]
Description=Ainkrad machine: runs AI Sessions on the server Core runs on
After=network-online.target ainkrad-core.service
Wants=network-online.target

[Service]
User={MACHINE_USER}
Group={MACHINE_USER}
WorkingDirectory={MACHINE_HOME}
Environment=HOME={MACHINE_HOME} AINKRAD_MACHINE_DIR={MACHINE_DIR} RUST_LOG=info
Environment=PATH={MACHINE_HOME}/.local/bin:/usr/local/bin:/usr/bin:/bin
ExecStart={CLI} machine run
KillMode=mixed
Restart=on-failure
RestartSec=5
RestartPreventExitStatus=3

[Install]
WantedBy=multi-user.target
"
    )
}

fn join_unit() -> String {
    format!(
        "# Written by `ainkrad core install`, which overwrites it.
[Unit]
Description=Ainkrad: join the server Core runs on as a machine, as Core asked

[Service]
Type=oneshot
ExecStart={CLI} core machine-here
"
    )
}

fn path_unit() -> String {
    format!(
        "# Written by `ainkrad core install`, which overwrites it.
[Unit]
Description=Ainkrad: wait for Core to ask for this server as a machine

[Path]
PathExists={TICKET}

[Install]
WantedBy=multi-user.target
"
    )
}

#[cfg(test)]
mod tests {
    use super::valid;

    #[test]
    fn a_ticket_is_an_address_and_a_code() {
        let ok = valid(r#"{"core":"https://core.example.com","code":"MR9B-EVSJ"}"#).unwrap();
        assert_eq!(ok.code, "MR9B-EVSJ");
        for bad in [
            r#"{"core":"https://x.com; rm -rf /","code":"MR9B-EVSJ"}"#,
            r#"{"core":"file:///etc","code":"MR9B-EVSJ"}"#,
            r#"{"core":"https://x.com","code":"--name=x"}"#,
            "not json",
        ] {
            assert!(valid(bad).is_err(), "{bad}");
        }
    }
}
