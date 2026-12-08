//! `ainkrad`: one binary for a laptop and a machine. A thin front end: the work is in the
//! libraries under `packages/rust/`.

#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

mod app;
mod devices;
mod logins;
mod render;
mod work;

use std::process::ExitCode;

use ainkrad_protocol::api::DeviceKind;
use ainkrad_runner::service;
use ainkrad_runner::state::State;
use clap::{CommandFactory, Parser, Subcommand};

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
    /// Start an AI session and follow it. In a terminal, answer its questions with one key;
    /// Ctrl-C once cancels the turn, twice stops following.
    ///
    /// Example: ainkrad run "Fix the login redirect" -p demo
    #[command(display_order = 10)]
    Run {
        /// What the agent should do.
        prompt: String,
        /// The project, by name; the only one if left out.
        #[arg(short, long)]
        project: Option<String>,
        /// The agent, as the machine names it.
        #[arg(short, long, default_value = "claude")]
        agent: String,
        /// The machine; the project's, or the only one online, if left out.
        #[arg(short, long)]
        machine: Option<String>,
    },
    /// List sessions, newest first.
    #[command(display_order = 11)]
    Sessions {
        /// Only this project's.
        #[arg(short, long)]
        project: Option<String>,
    },
    /// Show a session's history, then follow it live until it waits for you.
    #[command(display_order = 12)]
    Follow {
        /// The session id.
        session: String,
    },
    /// Send the next message, and follow the turn it starts.
    ///
    /// Example: ainkrad say ses_01JF8Z… "Now add a test"
    #[command(display_order = 13)]
    Say {
        /// The session id.
        session: String,
        /// The message.
        text: String,
    },
    /// Answer the session's open question.
    ///
    /// Example: ainkrad answer ses_01JF8Z… allow
    #[command(display_order = 14)]
    Answer {
        /// The session id.
        session: String,
        /// allow, always, deny, or an option's id or name.
        choice: String,
    },
    /// Print the session's changes as a patch.
    #[command(display_order = 15)]
    Diff {
        /// The session id.
        session: String,
    },
    /// Stop the current turn; the session stays open.
    #[command(display_order = 16)]
    Cancel {
        /// The session id.
        session: String,
    },
    /// End the session.
    #[command(display_order = 17)]
    End {
        /// The session id.
        session: String,
    },
    /// Forget this Core here, and revoke this computer's token.
    #[command(display_order = 3)]
    Disconnect,
    /// List the apps and computers connected to Core.
    #[command(display_order = 40)]
    Devices,
    /// Connect or remove an app or computer.
    #[command(subcommand, display_order = 41)]
    Device(DeviceCommand),
    /// Print the shell completion script.
    ///
    /// Example: ainkrad completions zsh > ~/.zfunc/_ainkrad
    #[command(display_order = 60)]
    Completions {
        /// zsh, bash or fish.
        shell: clap_complete::Shell,
    },
    /// The event log from a point to now, one JSON object per line.
    #[command(hide = true)]
    Events {
        /// Start after this event seq; 0 for the oldest kept.
        #[arg(long, default_value_t = 0)]
        after: u64,
    },
    /// Call Core's API: ainkrad api GET /projects, ainkrad api PATCH /devices/<id> '{"name":"x"}'.
    #[command(hide = true)]
    Api {
        /// GET, POST, PUT, PATCH or DELETE.
        method: String,
        /// The path, with or without /api.
        path: String,
        /// A JSON body.
        body: Option<String>,
    },
    /// Core's name and version, machines online, sessions running, logins present.
    #[command(display_order = 2)]
    Status,
    /// List projects.
    #[command(display_order = 18)]
    Projects,
    /// Add a project.
    #[command(subcommand, display_order = 19)]
    Project(ProjectCommand),
    /// List machines, online or not, with the agents ready on each.
    #[command(display_order = 31)]
    Machines,
    /// Log in once, for every machine: claude, codex, opencode (their own login runs here), or
    /// github (a device code).
    ///
    /// Example: ainkrad login claude      ainkrad login codex --api-key < key.txt
    #[command(display_order = 20)]
    Login {
        /// claude, codex, opencode, gemini or github.
        name: String,
        /// Store an API key instead, read from stdin (never from the command line).
        #[arg(long)]
        api_key: bool,
    },
    /// Delete a login from Core; machines fall back to their own.
    #[command(display_order = 21)]
    Logout {
        /// An agent, or github.
        name: String,
    },
    /// Which logins Core holds and when they changed (never their values).
    #[command(display_order = 22)]
    Logins,
    /// Run a command of Core itself, on the Core box: pair, backup, serve, migrate, …
    ///
    /// Example: ainkrad core pair
    #[command(display_order = 50)]
    Core {
        /// The command and its arguments.
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
    /// This computer as a machine that runs AI sessions for a Core.
    #[command(display_order = 30, subcommand)]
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
enum DeviceCommand {
    /// Print a code to connect another app or computer.
    Add,
    /// Revoke an app or computer.
    Remove {
        /// Its name, as `ainkrad devices` shows it.
        name: String,
    },
}

#[derive(Subcommand)]
enum Machine {
    /// From any connected computer: print a code and the one-line install for a new machine.
    #[command(display_order = 1)]
    Add,
    /// Revoke a machine: it stops running sessions for this Core.
    #[command(display_order = 2)]
    Remove {
        /// Its name, as `ainkrad machines` shows it.
        name: String,
    },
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
    #[command(hide = true)]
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
                ainkrad_runner::Error::Revoked { .. }
                | ainkrad_runner::Error::NotConnected
                | ainkrad_runner::Error::Unauthenticated(_) => ExitCode::from(3),
                _ => ExitCode::FAILURE,
            }
        }
    }
}

/// Says how to make the service start at boot, when it won't.
fn boot_hint() {
    if let Some(command) = service::boot_hint() {
        println!("It won't start after a reboot until you log in here. To start it at boot, run:");
        println!("  {command}");
    }
}

fn run(cli: Cli) -> ainkrad_runner::Result<()> {
    let json = cli.json;
    match cli.command {
        Command::Connect { url, code, name } => app::connect(&url, &code, name, json)?,
        Command::Status => app::status(json)?,
        Command::Run {
            prompt,
            project,
            agent,
            machine,
        } => work::run(&prompt, project.as_deref(), &agent, machine.as_deref())?,
        Command::Sessions { project } => work::sessions(project.as_deref(), json)?,
        Command::Follow { session } => work::follow(&session)?,
        Command::Say { session, text } => work::say(&session, &text)?,
        Command::Answer { session, choice } => work::answer(&session, &choice)?,
        Command::Diff { session } => work::diff(&session, json)?,
        Command::Cancel { session } => work::act(&session, "cancel")?,
        Command::End { session } => work::act(&session, "end")?,
        Command::Projects => app::projects(json)?,
        Command::Project(ProjectCommand::Add {
            name,
            repo,
            machine,
        }) => app::project_add(&name, repo.as_deref(), machine.as_deref(), json)?,
        Command::Machines => app::machines(json)?,
        Command::Login { name, api_key } => logins::login(&name, api_key)?,
        Command::Logout { name } => logins::logout(&name)?,
        Command::Logins => logins::logins(json)?,
        Command::Core { args } => app::core(&args)?,
        Command::Disconnect => devices::disconnect()?,
        Command::Devices => devices::devices(json)?,
        Command::Device(DeviceCommand::Add) => devices::add(DeviceKind::App, json)?,
        Command::Device(DeviceCommand::Remove { name }) => devices::remove(DeviceKind::App, &name)?,
        Command::Machine(Machine::Add) => devices::add(DeviceKind::Runner, json)?,
        Command::Machine(Machine::Remove { name }) => devices::remove(DeviceKind::Runner, &name)?,
        Command::Completions { shell } => {
            clap_complete::generate(
                shell,
                &mut Cli::command(),
                "ainkrad",
                &mut std::io::stdout(),
            );
        }
        Command::Events { after } => devices::events(after)?,
        Command::Api { method, path, body } => devices::api(&method, &path, body.as_deref())?,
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
                    Ok(file) => {
                        println!("Started the machine service ({}).", file.display());
                        boot_hint();
                    }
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
            boot_hint();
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

#[cfg(test)]
mod tests {
    use super::*;

    /// The help of every command, so names never drift from the command reference
    /// (Docs/Specs/2026-12-04-rebuild/05-cli.md).
    #[test]
    fn help_matches_the_command_reference() {
        let mut cli = Cli::command().term_width(100);
        cli.build();
        let mut text = cli.render_help().to_string();
        for sub in cli
            .get_subcommands_mut()
            .filter(|c| c.has_subcommands() && c.get_name() != "help")
        {
            let name = sub.get_name().to_owned();
            text.push_str(&format!("\n== {name}\n{}", sub.render_help()));
        }
        render::tests::snapshot("help", &text);
    }
}
