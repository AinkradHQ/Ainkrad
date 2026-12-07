//! `ainkrad`: one binary for a laptop and a machine. A thin front end: the work is in the
//! libraries under `packages/rust/`.

#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

mod app;
// `run` and `follow` (E4-3) use it; until then only its tests do.
#[allow(dead_code)]
mod render;

use std::process::ExitCode;

use ainkrad_runner::service;
use ainkrad_runner::state::State;
use clap::{Parser, Subcommand};

/// Ainkrad from the terminal.
#[derive(Parser)]
#[command(name = "ainkrad", version)]
struct Cli {
    /// Print JSON instead of text (lists and show commands).
    #[arg(long, global = true)]
    json: bool,
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Connect this computer to a Core, with a code from `ainkrad core pair` or the app.
    ///
    /// Example: ainkrad connect https://core.example --code ABCD-1234
    #[command(display_order = 1)]
    Connect {
        /// Core's address, like https://core.example.
        url: String,
        /// The one-time code, XXXX-XXXX.
        #[arg(long)]
        code: String,
        /// What to call this computer; the host name if left out.
        #[arg(long)]
        name: Option<String>,
    },
    /// Core's name and version, machines online, sessions running, logins present.
    #[command(display_order = 2)]
    Status,
    /// List projects.
    #[command(display_order = 3)]
    Projects,
    /// Add a project.
    #[command(subcommand, display_order = 4)]
    Project(ProjectCommand),
    /// List machines, online or not, with the agents ready on each.
    #[command(display_order = 5)]
    Machines,
    /// Log in once, for every machine: claude, codex, opencode (their own login runs here), or
    /// github (a device code).
    ///
    /// Example: ainkrad login claude      ainkrad login codex --api-key < key.txt
    #[command(display_order = 6)]
    Login {
        /// claude, codex, opencode, gemini or github.
        name: String,
        /// Store an API key instead, read from stdin (never from the command line).
        #[arg(long)]
        api_key: bool,
    },
    /// Delete a login from Core; machines fall back to their own.
    #[command(display_order = 7)]
    Logout {
        /// An agent, or github.
        name: String,
    },
    /// Which logins Core holds and when they changed (never their values).
    #[command(display_order = 8)]
    Logins,
    /// Run a command of Core itself, on the Core box: pair, backup, serve, migrate, …
    ///
    /// Example: ainkrad core pair
    #[command(display_order = 20)]
    Core {
        /// The command and its arguments.
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
    /// This computer as a machine that runs AI sessions for a Core.
    #[command(subcommand)]
    Machine(Machine),
    /// git's credential helper for sessions: answers github.com with Core's GitHub token.
    #[command(hide = true)]
    GitCredential {
        /// The token file the session's git config names.
        token_file: std::path::PathBuf,
        /// What git asks: get, store or erase.
        action: String,
    },
}

#[derive(Subcommand)]
enum ProjectCommand {
    /// Add a project on a repo.
    ///
    /// Example: ainkrad project add demo --repo example/demo -m MacBookPro
    Add {
        /// Its name.
        name: String,
        /// `owner/name` on GitHub, or a clone URL.
        #[arg(long)]
        repo: Option<String>,
        /// The machine its sessions run on; any machine if left out.
        #[arg(short, long)]
        machine: Option<String>,
    },
}

#[derive(Subcommand)]
enum Machine {
    /// Pair this machine with a Core, using a code from the app or `pair --runner` on the Core.
    Join {
        /// Core's address, like https://core.example.
        url: String,
        /// The one-time code, XXXX-XXXX.
        #[arg(long)]
        code: String,
        /// What to call this machine; the host name if left out.
        #[arg(long)]
        name: Option<String>,
        /// Don't install and start the machine service; run `ainkrad machine run` yourself.
        #[arg(long)]
        no_service: bool,
    },
    /// Keep the link to Core up and run its sessions. The machine service runs this.
    Run,
    /// Which Core this machine is joined to, whether its service runs, and which agents work.
    Status,
    /// Install the machine service if needed, and start it; nothing happens if it already runs.
    /// It starts again after a reboot.
    Start,
    /// Stop and start the machine service, e.g. to pick up a new `ainkrad`. Running sessions are
    /// cut off and show as interrupted; the next prompt picks each one up again.
    Restart,
    /// Stop the machine service; it stays stopped after a reboot, until `start`.
    Stop,
    /// Leave the Core: remove the service, have Core forget this machine, and delete its folder.
    Leave,
}

fn main() -> ExitCode {
    match run(Cli::parse()) {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("error: {error}");
            match error {
                // The service manager should not restart a machine Core removed. launchd can't
                // skip one exit code, so under it that exit is a clean one.
                ainkrad_runner::Error::Revoked { .. }
                    if std::env::var("AINKRAD_SERVICE").as_deref() == Ok("launchd") =>
                {
                    ExitCode::SUCCESS
                }
                ainkrad_runner::Error::Revoked { .. } | ainkrad_runner::Error::NotConnected => {
                    ExitCode::from(3)
                }
                _ => ExitCode::FAILURE,
            }
        }
    }
}

fn run(cli: Cli) -> ainkrad_runner::Result<()> {
    let json = cli.json;
    match cli.command {
        Command::Connect { url, code, name } => app::connect(&url, &code, name, json)?,
        Command::Status => app::status(json)?,
        Command::Projects => app::projects(json)?,
        Command::Project(ProjectCommand::Add {
            name,
            repo,
            machine,
        }) => app::project_add(&name, repo.as_deref(), machine.as_deref(), json)?,
        Command::Machines => app::machines(json)?,
        Command::Login { name, api_key } => app::login(&name, api_key)?,
        Command::Logout { name } => app::logout(&name)?,
        Command::Logins => app::logins(json)?,
        Command::Core { args } => app::core(&args)?,
        Command::Machine(Machine::Join {
            url,
            code,
            name,
            no_service,
        }) => {
            let state = State::locate()?;
            let joined = ainkrad_runner::join::join(&state, &url, &code, name)?;
            println!(
                "Joined {} as {} ({}).",
                joined.core_name, joined.device.name, joined.device.id
            );
            println!("Settings: {}", joined.dir.display());
            if !joined.config_written {
                println!("Kept the config.toml already there.");
            }
            println!("Checking agents…");
            for line in ainkrad_runner::status::agent_lines(&state)? {
                println!("{line}");
            }
            if no_service {
                println!("Start it with: ainkrad machine run");
            } else {
                // Joined either way: a service that won't start is fixed by `start`, not a new code.
                match service::start(&state) {
                    Ok(file) => println!("Started the machine service ({}).", file.display()),
                    Err(error) => {
                        eprintln!("error: {error}");
                        eprintln!("Joined, but not running. Try again with: ainkrad machine start");
                    }
                }
            }
        }
        Command::GitCredential { token_file, action } => {
            let stdin = std::io::stdin();
            ainkrad_runner::github::credential(
                &token_file,
                &action,
                stdin.lock(),
                std::io::stdout(),
            )
            .map_err(|source| ainkrad_runner::Error::Io {
                path: token_file,
                source,
            })?;
        }
        Command::Machine(Machine::Status) => {
            for line in ainkrad_runner::status::report(&State::locate()?)? {
                println!("{line}");
            }
        }
        Command::Machine(command @ (Machine::Start | Machine::Restart)) => {
            let state = State::locate()?;
            state
                .credentials()?
                .ok_or(ainkrad_runner::Error::NotJoined)?;
            // A start must never cut off running sessions: only `restart` does that.
            if matches!(command, Machine::Start) && service::state()? == "running" {
                println!("Already running. To stop and start it: ainkrad machine restart");
                return Ok(());
            }
            let file = service::start(&state)?;
            let done = match command {
                Machine::Restart => "Restarted",
                _ => "Started",
            };
            println!("{done} the machine service ({}).", file.display());
            println!("Its log: {}", state.dir().join("logs").display());
        }
        Command::Machine(Machine::Stop) => {
            service::stop()?;
            println!("Stopped the machine service. It stays stopped until: ainkrad machine start");
        }
        Command::Machine(Machine::Leave) => {
            let state = State::locate()?;
            service::remove()?;
            let core = ainkrad_runner::join::leave(&state)?;
            println!(
                "Left {core}. Removed the service and {}.",
                state.dir().display()
            );
        }
        Command::Machine(Machine::Run) => {
            // Colour only on a terminal: under the service it goes to a log file.
            tracing_subscriber::fmt()
                .with_ansi(std::io::IsTerminal::is_terminal(&std::io::stderr()))
                .with_writer(std::io::stderr)
                .init();
            ainkrad_runner::machine::run(&State::locate()?)?;
        }
    }
    Ok(())
}
