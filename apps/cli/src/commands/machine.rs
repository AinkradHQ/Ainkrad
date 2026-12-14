//! This computer as a machine: `machines`, and `machine join|status|start|restart|stop|leave|run`.

use ainkrad_protocol::api::Runner;
use ainkrad_runner::state::State;
use ainkrad_runner::{Error, Result, service};

use crate::connection::Connection;
use crate::output::{show, table};

/// `ainkrad machines`.
pub fn list(json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let machines: Vec<Runner> = connection.get("/api/runners")?;
    show(json, &machines, |machines| {
        if machines.is_empty() {
            return vec!["No machines yet. Add one: ainkrad machine add".into()];
        }
        let rows = machines.iter().map(|m| {
            let ready: Vec<&str> = m
                .agents
                .iter()
                .filter(|a| a.ready)
                .map(|a| a.id.as_str())
                .collect();
            vec![
                m.name.clone(),
                if m.online { "online" } else { "offline" }.into(),
                m.platform.clone(),
                m.slots.map_or_else(|| "-".into(), |n| n.to_string()),
                if ready.is_empty() {
                    "-".into()
                } else {
                    ready.join(", ")
                },
            ]
        });
        table(
            &["NAME", "STATUS", "PLATFORM", "SLOTS", "AGENTS READY"],
            rows,
        )
    });
    Ok(())
}

/// `ainkrad machine join <url> --code XXXX-XXXX [--name] [--no-service]`.
pub fn join(url: &str, code: &str, name: Option<String>, no_service: bool) -> Result<()> {
    let state = State::locate()?;
    let joined = ainkrad_runner::join::join(&state, url, code, name)?;
    if let Some(old) = &joined.replaced {
        println!(
            "The old pairing with {old} no longer worked (Core removed this machine, or was reset): replaced it."
        );
    }
    println!(
        "Joined {} as {} ({}).",
        joined.core_name, joined.device.name, joined.device.id
    );
    println!("Settings: {}", joined.dir.display());
    if !joined.config_written {
        println!("Kept the config.toml already there.");
    }
    println!("Checking agents…");
    print_lines(ainkrad_runner::status::agent_lines(&state)?);
    if no_service {
        println!("Start it with: ainkrad machine run");
        return Ok(());
    }
    // Joined either way: a service that won't start is fixed by `start`, not a new code.
    match service::start(&state) {
        Ok(file) => {
            println!("Started the machine service ({}).", file.display());
            boot_hint();
        }
        Err(error) => {
            eprintln!("error: {error}");
            eprintln!("Joined, but not running. Try again with: ainkrad machine start");
        }
    }
    Ok(())
}

/// `ainkrad machine status`.
pub fn status() -> Result<()> {
    print_lines(ainkrad_runner::status::report(&State::locate()?)?);
    Ok(())
}

/// `ainkrad machine start` (`restart: false`) and `ainkrad machine restart`.
pub fn start(restart: bool) -> Result<()> {
    let state = State::locate()?;
    state.credentials()?.ok_or(Error::NotJoined)?;
    // A start must never cut off running sessions: only `restart` does that.
    if !restart && service::state()? == "running" {
        println!("Already running. To stop and start it: ainkrad machine restart");
        return Ok(());
    }
    let file = service::start(&state)?;
    let done = if restart { "Restarted" } else { "Started" };
    println!("{done} the machine service ({}).", file.display());
    println!("Its log: {}", state.dir().join("logs").display());
    boot_hint();
    Ok(())
}

/// `ainkrad machine stop`.
pub fn stop() -> Result<()> {
    service::stop()?;
    println!("Stopped the machine service. It stays stopped until: ainkrad machine start");
    Ok(())
}

/// `ainkrad machine leave`.
pub fn leave() -> Result<()> {
    let state = State::locate()?;
    service::remove()?;
    let core = ainkrad_runner::join::leave(&state)?;
    println!(
        "Left {core}. Removed the service and {}.",
        state.dir().display()
    );
    Ok(())
}

/// `ainkrad machine run`: what the service runs.
pub fn run() -> Result<()> {
    // Colour only on a terminal: under the service it goes to a log file.
    tracing_subscriber::fmt()
        .with_ansi(std::io::IsTerminal::is_terminal(&std::io::stderr()))
        .with_writer(std::io::stderr)
        .init();
    ainkrad_runner::machine::run(&State::locate()?)
}

/// `ainkrad git-credential`: what a session's git asks for, from the token file.
pub fn git_credential(token_file: std::path::PathBuf, action: &str) -> Result<()> {
    let stdin = std::io::stdin();
    ainkrad_runner::github::credential(&token_file, action, stdin.lock(), std::io::stdout())
        .map_err(|source| Error::Io {
            path: token_file,
            source,
        })
}

fn print_lines(lines: Vec<String>) {
    for line in lines {
        println!("{line}");
    }
}

/// Says how to make the service start at boot, when it won't.
fn boot_hint() {
    if let Some(command) = service::boot_hint() {
        println!("It won't start after a reboot until you log in here. To start it at boot, run:");
        println!("  {command}");
    }
}
