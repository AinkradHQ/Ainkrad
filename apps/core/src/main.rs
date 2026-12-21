use std::process::{Command, ExitCode};

// mimalloc handles a server's many small, short-lived allocations across threads faster than the system allocator...
#[global_allocator]
static GLOBAL: mimalloc::MiMalloc = mimalloc::MiMalloc;

/// `ak` sets it to `git describe` for every build.
const COMMIT: Option<&str> = option_env!("AINKRAD_COMMIT");

fn main() -> ExitCode {
    // Before anything else: it reads no settings and touches no database.
    if let [flag] = std::env::args().skip(1).collect::<Vec<_>>().as_slice()
        && (flag == "--version" || flag == "-V")
    {
        let build = ainkrad_protocol::api::build_text(env!("CARGO_PKG_VERSION"), COMMIT);
        println!("ainkrad-core {build}");
        return ExitCode::SUCCESS;
    }
    if let Some(commit) = COMMIT {
        let _ = app::http::handlers::health::COMMIT.set(commit);
    }
    // Core migrates itself before it serves, so an upgrade is: replace the binary, restart.
    let mut builder = app::configure();
    if serving() {
        if let Err(code) = migrate() {
            return code;
        }
        builder = app::serving(builder, std::time::Duration::from_secs(60)).booted(async |_| {
            app::discovery::announce();
            Ok(())
        });
    }
    let code = builder.run();
    app::discovery::withdraw();
    code
}

/// No command (flags such as `-v` aside), or `serve`, without asking for help.
fn serving() -> bool {
    let args: Vec<String> = std::env::args().skip(1).collect();
    args.iter()
        .find(|arg| !arg.starts_with('-'))
        .is_none_or(|command| command == "serve")
        && !args.iter().any(|arg| arg == "-h" || arg == "--help")
}

/// Runs this binary's own `migrate --force` (no prompt; it creates the database if missing).
fn migrate() -> Result<(), ExitCode> {
    let status = std::env::current_exe()
        .and_then(|exe| Command::new(exe).args(["migrate", "--force"]).status());
    match status {
        Ok(status) if status.success() => Ok(()),
        Ok(status) => {
            eprintln!("Core didn't start: its migrations failed ({status}).");
            Err(ExitCode::FAILURE)
        }
        Err(error) => {
            eprintln!("Core didn't start: couldn't run its migrations: {error}");
            Err(ExitCode::FAILURE)
        }
    }
}
