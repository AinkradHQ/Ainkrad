//! `ainkrad`: one binary for a laptop and a machine. A thin front end: the work is in the
//! libraries under `packages/rust/`. `cli.rs` holds the commands, `commands/` what they do.

#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

mod cli;
mod commands;
mod connection;
mod events;
mod lookup;
mod output;
mod render;
mod terminal;

use std::process::ExitCode;

use ainkrad_protocol::api::DeviceKind;
use ainkrad_runner::Error;
use clap::{CommandFactory, Parser};

use crate::cli::{
    BrainCommand, Cli, Command, CoreCommand, DeviceCommand, HostCommand, Machine, NoteCommand,
    ProjectCommand, TerminalCommand,
};
use crate::commands::{
    account, brain, debug, devices, hosts, logins, lore, machine, projects, server, sessions,
    terminals,
};

fn main() -> ExitCode {
    let Err(error) = run(Cli::parse()) else {
        return ExitCode::SUCCESS;
    };
    // Not a failure: the machine stops so its service starts the new version (the exit code does that).
    if matches!(error, Error::Updated) {
        eprintln!("{error}");
    } else {
        eprintln!("error: {error}");
    }
    match error {
        // The service manager should not restart a machine Core removed. launchd can't skip one
        // exit code, so under it that exit is a clean one.
        Error::Revoked { .. } if std::env::var("AINKRAD_SERVICE").as_deref() == Ok("launchd") => {
            ExitCode::SUCCESS
        }
        Error::Revoked { .. } | Error::NotConnected | Error::Unauthenticated(_) => {
            ExitCode::from(3)
        }
        _ => ExitCode::FAILURE,
    }
}

fn run(cli: Cli) -> ainkrad_runner::Result<()> {
    let json = cli.json;
    match cli.command {
        Command::Connect { url, code, name } => account::connect(&url, &code, name, json),
        Command::Status => account::status(json),
        Command::Disconnect => account::disconnect(),
        // Alone, `ainkrad core` lists Core's own commands.
        Command::Core { command } => match command.unwrap_or(CoreCommand::Own(Vec::new())) {
            CoreCommand::Install {
                domain,
                from,
                key_file,
                internal_tls,
                dry_run,
            } => server::install(&server::Install {
                domain,
                from,
                key_file,
                internal_tls,
                dry_run,
            }),
            // clap lets through exactly one of --from and --latest.
            CoreCommand::Update { from, dry_run, .. } => match from {
                Some(from) => server::update(&from, dry_run),
                None => server::update_latest(dry_run),
            },
            CoreCommand::Uninstall { purge } => server::uninstall(purge),
            CoreCommand::Status => server::status(json),
            CoreCommand::KeyImport { file } => server::import_key(&file),
            CoreCommand::MachineHere => server::machine_here(),
            CoreCommand::Own(args) => account::core(&args, json),
        },
        Command::Run {
            prompt,
            project,
            agent,
            machine,
        } => sessions::run(&prompt, project.as_deref(), &agent, machine.as_deref()),
        Command::Sessions { project } => sessions::list(project.as_deref(), json),
        Command::Follow { session } => sessions::follow(&session),
        Command::Say { session, text } => sessions::say(&session, &text),
        Command::Answer { session, choice } => sessions::answer(&session, &choice),
        Command::Diff { session } => sessions::diff(&session, json),
        Command::Cancel { session } => sessions::act(&session, "cancel"),
        Command::End { session } => sessions::act(&session, "end"),
        Command::Projects => projects::list(json),
        Command::Project(ProjectCommand::Add { items, repo }) => projects::add(items, repo, json),
        Command::Project(ProjectCommand::Facts { name, refresh }) => {
            projects::facts(name.as_deref(), refresh, json)
        }
        Command::Login {
            name,
            integrations: true,
            ..
        } => logins::integrations(&name),
        Command::Login {
            name,
            api_key,
            label,
            account,
            integrations: false,
            provider,
            method,
            answer,
        } => logins::opencode_via(&name, provider, method, answer).and_then(|via| {
            logins::login(
                &name,
                api_key,
                label.as_deref(),
                account.as_deref(),
                &via,
                json,
            )
        }),
        Command::Logout { name } => logins::logout(&name),
        Command::Logins => logins::list(json),
        Command::Devices => devices::list(json),
        Command::Device(DeviceCommand::Add) => devices::add(DeviceKind::App, json),
        Command::Device(DeviceCommand::Remove { name }) => devices::remove(DeviceKind::App, &name),
        Command::Terminals { all } => terminals::list(all, json),
        Command::Terminal(TerminalCommand::Open {
            machine,
            project,
            repo,
            session,
            size,
        }) => terminals::open(
            terminals::Where {
                machine: machine.as_deref(),
                project: project.as_deref(),
                repo: repo.as_deref(),
                session: session.as_deref(),
            },
            size,
        ),
        Command::Terminal(TerminalCommand::Attach { id, size }) => terminals::attach(&id, size),
        Command::Terminal(TerminalCommand::End { id }) => terminals::end(&id),
        Command::Hosts => hosts::list(json),
        Command::Ssh {
            name,
            machine,
            size,
        } => hosts::ssh(&name, machine.as_deref(), size),
        Command::Host(HostCommand::Add {
            address,
            name,
            group,
            key,
            password,
        }) => hosts::add(&address, name, group, key.as_deref(), password, json),
        Command::Keys => hosts::keys(json),
        Command::Notes { folder, search } => lore::list(folder.as_deref(), search.as_deref(), json),
        Command::Note(NoteCommand::Show { note }) => lore::show(&note, json),
        Command::Note(NoteCommand::New {
            title,
            folder,
            template,
        }) => lore::new(&title, folder.as_deref(), template.as_deref(), json),
        Command::Note(NoteCommand::Today) => lore::today(json),
        Command::Brain(BrainCommand::Search {
            query,
            project,
            limit,
        }) => brain::search(&query, project.as_deref(), limit, json),
        Command::Brain(BrainCommand::Remember {
            sentence,
            project,
            kind,
            why,
        }) => brain::remember(&sentence, project.as_deref(), &kind, why.as_deref(), json),
        Command::Brain(BrainCommand::Memories) => brain::memories(json),
        Command::Brain(BrainCommand::Status) => brain::status(json),
        Command::Machines => machine::list(json),
        Command::Machine(command) => match command {
            Machine::Add => devices::add(DeviceKind::Runner, json),
            Machine::Remove { name } => devices::remove(DeviceKind::Runner, &name),
            Machine::Join {
                url,
                code,
                name,
                no_service,
            } => machine::join(&url, &code, name, no_service),
            Machine::Status => machine::status(),
            Machine::Start => machine::start(false),
            Machine::Restart => machine::start(true),
            Machine::Stop => machine::stop(),
            Machine::Clean { dry_run } => machine::clean(dry_run, json),
            Machine::Leave => machine::leave(),
            Machine::Run => machine::run(),
        },
        Command::Mcp => ainkrad_runner::mcp::run(),
        Command::GitCredential { token_file, action } => {
            machine::git_credential(token_file, &action)
        }
        Command::Completions { shell } => {
            clap_complete::generate(
                shell,
                &mut Cli::command(),
                "ainkrad",
                &mut std::io::stdout(),
            );
            Ok(())
        }
        Command::Events { after } => debug::events(after),
        Command::Api { method, path, body } => debug::api(&method, &path, body.as_deref()),
    }
}
