//! The command line: every command, its arguments and its help. `main.rs` dispatches them.

use std::sync::LazyLock;

use clap::{Parser, Subcommand};

mod server;
pub use server::CoreCommand;

/// This `ainkrad`'s build, like `0.1.0 (9a14039f2c1b)`: `ak` sets the commit for every build.
pub fn build() -> &'static str {
    static BUILD: LazyLock<String> = LazyLock::new(|| {
        let commit = option_env!("AINKRAD_COMMIT");
        ainkrad_protocol::api::build_text(env!("CARGO_PKG_VERSION"), commit)
    });
    &BUILD
}

/// Ainkrad from the terminal.
#[derive(Parser)]
#[command(name = "ainkrad", version = build())]
pub struct Cli {
    /// Print JSON instead of text (lists and show commands).
    #[arg(long, global = true)]
    pub json: bool,
    #[command(subcommand)]
    pub command: Command,
}

#[derive(Subcommand)]
pub enum Command {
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
        /// The machine; left out, Core picks one with the agent ready.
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
    /// Add a project, or see its repos' facts.
    #[command(subcommand, display_order = 19)]
    Project(ProjectCommand),
    /// List the terminals not ended, with each one's machine, state and last line; -a for all.
    #[command(display_order = 25)]
    Terminals {
        /// Also show ended ones (Core keeps them an hour).
        #[arg(short, long)]
        all: bool,
    },
    /// Open, attach to or end a terminal on a machine.
    #[command(subcommand, display_order = 26)]
    Terminal(TerminalCommand),
    /// List hosts: the places you SSH into.
    #[command(display_order = 27)]
    Hosts,
    /// Connect to a host: a terminal running ssh on a machine, attached here. Ctrl-] detaches.
    ///
    /// Example: ainkrad ssh web -m build-box
    #[command(display_order = 28)]
    Ssh {
        /// The host's name or id.
        name: String,
        /// The machine ssh runs on; the only one online if left out.
        #[arg(short, long)]
        machine: Option<String>,
        /// Use this size instead of this terminal's, as COLSxROWS.
        #[arg(long, value_parser = crate::commands::terminals::parse_size)]
        size: Option<(u16, u16)>,
    },
    /// Add a host.
    #[command(subcommand, display_order = 29)]
    Host(HostCommand),
    /// List the SSH keys Core holds for hosts (never their private halves).
    #[command(display_order = 23)]
    Keys,
    /// List Lore notes, newest change first, or search them.
    ///
    /// Example: ainkrad notes --search "roll back"
    #[command(display_order = 32)]
    Notes {
        /// Only the notes of this folder, by name.
        #[arg(long)]
        folder: Option<String>,
        /// Search titles and text instead (words, "a phrase", -word).
        #[arg(long)]
        search: Option<String>,
    },
    /// Show, add or open today's Lore note.
    #[command(subcommand, display_order = 33)]
    Note(NoteCommand),
    /// Search what was said in AI Sessions, and see how much Core keeps of them.
    #[command(subcommand, display_order = 34)]
    Brain(BrainCommand),
    /// List machines, online or not, with the agents ready on each.
    #[command(display_order = 31)]
    Machines,
    /// Add an account, for every machine: claude, codex, opencode (their own login runs here),
    /// or github (a device code). Sessions use an agent's accounts in order, moving on at a limit.
    ///
    /// With --json, for an app with no terminal: the agent's login runs on a pseudo-terminal and
    /// each step is a JSON line (open, code, done, error); the code is read from stdin. GitHub
    /// isn't offered that way (the app connects it through Core): one error line says so.
    ///
    /// Example: ainkrad login claude      ainkrad login codex --api-key < key.txt
    #[command(display_order = 20)]
    Login {
        /// claude, codex, opencode, gemini or github.
        name: String,
        /// Store an API key instead, read from stdin (never from the command line).
        #[arg(long)]
        api_key: bool,
        /// What to call this account; the email the login prints, else "Account N".
        #[arg(long)]
        label: Option<String>,
        /// Log in to this account again (its id, from `ainkrad logins`) instead of adding one.
        #[arg(long)]
        account: Option<String>,
        /// opencode only: print the providers it can use, as JSON, for the app's list.
        #[arg(long, hide = true)]
        integrations: bool,
        /// opencode only: sign in to this provider in the browser (with --method), not its menu.
        #[arg(long, hide = true, requires = "method")]
        provider: Option<String>,
        /// opencode only: the provider's browser sign-in (`device`).
        #[arg(long, hide = true, requires = "provider")]
        method: Option<String>,
        /// opencode only: an answer to the sign-in's form (`key=value`), repeated.
        #[arg(long, hide = true, requires = "provider")]
        answer: Vec<String>,
    },
    /// Delete an account from Core; with none left, machines fall back to their own login.
    #[command(display_order = 21)]
    Logout {
        /// An account's id or label, an agent that has one account, or github.
        name: String,
    },
    /// Which accounts Core holds, in the order sessions try them (never their values).
    #[command(display_order = 22)]
    Logins,
    /// Core on its server: install, update, pair, back up, restore, …
    ///
    /// On the server, Core's own commands (pair, devices, restore, key:check, list for all) need
    /// sudo. `backup` (one now) and `backups` (the list) ask Core over its API when this computer
    /// is connected, so they work from anywhere. `restore <file>` replaces Core's database: it
    /// makes a safety backup first and asks you to type restore.
    ///
    /// Example: sudo ainkrad core pair
    #[command(display_order = 50)]
    Core {
        #[command(subcommand)]
        command: Option<CoreCommand>,
    },
    /// This computer as a machine that runs AI sessions for a Core.
    #[command(display_order = 30, subcommand)]
    Machine(Machine),
    /// An AI Session's notes tools: a stdio MCP server the machine gives the agent. It reads
    /// Core's address, the token and the session from its environment.
    #[command(hide = true)]
    Mcp,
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
pub enum ProjectCommand {
    /// Add a project on one or more repos, or none.
    ///
    /// Example: ainkrad project add example/lanterna-api example/lanterna-web      ainkrad project add demo --repo example/demo
    Add {
        /// Its repos, each `owner/name` on GitHub or a clone URL, and maybe its name first: a
        /// word without `/` or `:`. Named after the first repo if left out.
        #[arg(value_name = "NAME|REPO")]
        items: Vec<String>,
        /// Another repo, as the positional ones; may be given again.
        #[arg(long)]
        repo: Vec<String>,
    },
    /// What GitHub says about each repo: languages, commits this month, open pull requests.
    ///
    /// Example: ainkrad project facts lanterna
    Facts {
        /// The project's name or id; the only project if left out.
        name: Option<String>,
        /// Ask GitHub again instead of Core's copy (kept about 10 minutes).
        #[arg(long)]
        refresh: bool,
    },
}

#[derive(Subcommand)]
pub enum TerminalCommand {
    /// Open a terminal and attach to it here: in the machine's home folder, a project's repo or
    /// an AI Session's folder. Ctrl-] detaches; the terminal keeps running.
    ///
    /// Example: ainkrad terminal open -m build-box -p lanterna --repo api
    Open {
        /// The machine; the session's, or the only one online, if left out.
        #[arg(short, long)]
        machine: Option<String>,
        /// Open in a checkout of this project's repo.
        #[arg(short, long)]
        project: Option<String>,
        /// Which of its repos (or of the session's), by name; the first if left out.
        #[arg(long)]
        repo: Option<String>,
        /// Open in this AI Session's folder.
        #[arg(short, long)]
        session: Option<String>,
        /// Use this size instead of this terminal's, as COLSxROWS.
        #[arg(long, value_parser = crate::commands::terminals::parse_size)]
        size: Option<(u16, u16)>,
    },
    /// Attach to a running terminal here; it replays what it printed first. Ctrl-] detaches.
    ///
    /// Example: ainkrad terminal attach trm_01JF92…
    Attach {
        /// The terminal id, as `ainkrad terminals` shows it.
        id: String,
        /// Use this size instead of this terminal's, as COLSxROWS.
        #[arg(long, value_parser = crate::commands::terminals::parse_size)]
        size: Option<(u16, u16)>,
    },
    /// End a terminal: its processes are killed. On an ended one, remove it from the list.
    End {
        /// The terminal id.
        id: String,
    },
}

#[derive(Subcommand)]
pub enum HostCommand {
    /// Add a host by its address. It logs in with the machine's own keys and ssh-agent, with
    /// a key Core holds (--key), or with a password Core keeps encrypted (--password).
    ///
    /// Example: ainkrad host add deploy@web.example.com:2222 --name web --group Production
    Add {
        /// `user@host[:port]`; `[…]` around an IPv6 address with a port.
        address: String,
        /// What to call it; the host name if left out.
        #[arg(long)]
        name: Option<String>,
        /// The shelf it goes on.
        #[arg(long)]
        group: Option<String>,
        /// A key Core holds, by name (see `ainkrad keys`).
        #[arg(long, conflicts_with = "password")]
        key: Option<String>,
        /// Sign in with a password, which Core keeps encrypted and ssh gets once at its prompt:
        /// typed at a hidden prompt, or read from stdin. Never an argument.
        #[arg(long)]
        password: bool,
    },
}

#[derive(Subcommand)]
pub enum BrainCommand {
    /// Find prompts, agent messages and tool calls of past AI Sessions, best first: by their
    /// words, and by what they mean once Core's local model is ready.
    ///
    /// Example: ainkrad brain search "pnpm install" -p orbit-web
    Search {
        /// Words to find ("a phrase", -word and or work).
        query: String,
        /// Only this project's sessions, by name.
        #[arg(short, long)]
        project: Option<String>,
        /// The most matches to print.
        #[arg(long, default_value_t = 20, value_parser = clap::value_parser!(u8).range(1..=50))]
        limit: u8,
    },
    /// How many messages the record holds, whether search goes by meaning, and how often a
    /// prompt said again what an earlier session's did, week by week.
    Status,
}

#[derive(Subcommand)]
pub enum NoteCommand {
    /// Print a note's Markdown.
    Show {
        /// Its title (any case) or id.
        note: String,
    },
    /// Add a note; its text comes from stdin when piped.
    ///
    /// Example: echo "- [ ] buy lentils" | ainkrad note new "Shopping" --folder Recipes
    New {
        /// Its title.
        title: String,
        /// The folder it goes in, by name.
        #[arg(long)]
        folder: Option<String>,
        /// Start from a template of the Templates folder, by name (Daily, Meeting, Checklist).
        #[arg(long)]
        template: Option<String>,
    },
    /// Print today's note, made from the Daily template the first time.
    Today,
}

#[derive(Subcommand)]
pub enum DeviceCommand {
    /// Print a code to connect another app or computer.
    Add,
    /// Revoke an app or computer.
    Remove {
        /// Its name, as `ainkrad devices` shows it.
        name: String,
    },
}

#[derive(Subcommand)]
pub enum Machine {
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
    /// Remove the workspaces of ended AI Sessions whose work is pushed, or that changed nothing.
    ///
    /// One with uncommitted or unpushed work is never removed: it is listed instead. Files a repo
    /// ignores (build output, .env) go with its workspace. The machine service does this once a
    /// day, for workspaces untouched for a week.
    Clean {
        /// Only say what would be removed.
        #[arg(long)]
        dry_run: bool,
    },
    /// Leave the Core: remove the service, have Core forget this machine, and delete its folder.
    Leave,
}

#[cfg(test)]
mod tests {
    use super::*;
    use clap::CommandFactory;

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
        crate::render::tests::snapshot("help", &text);
    }
}
