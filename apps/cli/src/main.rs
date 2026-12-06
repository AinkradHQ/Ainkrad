//! `ainkrad`: one binary for a laptop and a machine. A thin front end: the work is in the
//! libraries under `packages/rust/`.

use std::process::ExitCode;

use ainkrad_runner::state::State;
use clap::{Parser, Subcommand};

/// Ainkrad from the terminal.
#[derive(Parser)]
#[command(name = "ainkrad", version)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// This computer as a machine that runs AI sessions for a Core.
    #[command(subcommand)]
    Machine(Machine),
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
    },
    /// Keep the link to Core up and run its sessions. The machine service runs this.
    Run,
    /// Which Core this machine is joined to, and which of its agents work.
    Status,
}

fn main() -> ExitCode {
    match run(Cli::parse()) {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("error: {error}");
            match error {
                // The service manager should not restart a machine Core removed.
                ainkrad_runner::Error::Revoked { .. } => ExitCode::from(3),
                _ => ExitCode::FAILURE,
            }
        }
    }
}

fn run(cli: Cli) -> ainkrad_runner::Result<()> {
    match cli.command {
        Command::Machine(Machine::Join { url, code, name }) => {
            let joined = ainkrad_runner::join::join(&State::locate()?, &url, &code, name)?;
            println!(
                "Joined {} as {} ({}).",
                joined.core_name, joined.device.name, joined.device.id
            );
            println!("Settings: {}", joined.dir.display());
            if !joined.config_written {
                println!("Kept the config.toml already there.");
            }
            println!("Checking agents…");
            for line in ainkrad_runner::status::agent_lines(&State::locate()?)? {
                println!("{line}");
            }
        }
        Command::Machine(Machine::Status) => {
            for line in ainkrad_runner::status::report(&State::locate()?)? {
                println!("{line}");
            }
        }
        Command::Machine(Machine::Run) => {
            tracing_subscriber::fmt()
                .with_writer(std::io::stderr)
                .init();
            ainkrad_runner::machine::run(&State::locate()?)?;
        }
    }
    Ok(())
}
