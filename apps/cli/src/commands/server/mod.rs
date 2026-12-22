//! `ainkrad core install`, `update`, `uninstall`, `status` and `key:import`: Core as a service on
//! a Linux server, behind Caddy, on the server's own Postgres. Every step looks first and changes
//! only what isn't right yet, so running install again repairs. `APP_KEY` and the data are never
//! made anew once they exist.

mod files;
mod key;
mod release;
mod restore;
mod services;
mod status;
mod system;
mod uninstall;
mod update;

use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use ainkrad_protocol::api::{Health, build_text};
use ainkrad_runner::join::Core;
use ainkrad_runner::{Error, Result};

use self::files::{
    BACKUPS, CLI, ENV, HOME, OPT, PORT, UNIT, UNIT_FILE, USER, app_domain, setting, with_setting,
};
use self::release::{Offer, build, hash, put, take};
use self::services::{caddy, migrations, missing_packages, postgres};
use self::system::{
    KeyCheck, Steps, active, apt, core, core_says, fail, io, key_check, log_tail, owner, read,
    ready, remove, root, run, works, write,
};

pub(crate) use self::files::BIN;
pub use self::key::import as import_key;
pub use self::status::{other_build, status};
pub use self::uninstall::uninstall;
pub use self::update::update;

/// What `ainkrad core install` was asked for.
pub struct Install {
    pub domain: Option<String>,
    pub from: Option<PathBuf>,
    pub key_file: Option<PathBuf>,
    pub internal_tls: bool,
    pub dry_run: bool,
}

/// `sudo ainkrad core install`.
pub fn install(asked: &Install) -> Result<()> {
    ready("install")?;
    let steps = Steps { dry: asked.dry_run };
    let env = read(ENV)?;
    let domain = the_domain(asked.domain.as_deref(), env.as_deref())?;
    let offer = offered(asked.from.as_deref(), asked.dry_run)?;
    let new_core = installable(offer.as_ref())?;
    // Read before anything changes: a wrong file stops here.
    let key = match (&asked.key_file, &env) {
        (Some(_), Some(_)) => {
            return fail(format!(
                "Core is set up here already, with its own key ({ENV}). To take another Core's key as well: sudo ainkrad core key:import <file>"
            ));
        }
        (Some(file), None) => Some(key::read_from(file)?),
        (None, _) => None,
    };
    if !active(UNIT) && std::net::TcpStream::connect(("127.0.0.1", PORT)).is_ok() {
        return fail(format!(
            "Something else on this server uses port {PORT}, Core's. Find it with: sudo ss -ltnp 'sport = :{PORT}'"
        ));
    }

    println!("Core at https://{domain}:");
    let missing = missing_packages();
    if !missing.is_empty() {
        steps.step(
            &format!(
                "install {} with apt (this can take minutes)",
                missing.join(" and ")
            ),
            || apt(&missing),
        )?;
    }
    postgres(&steps)?;
    folders(&steps)?;
    let mut changed = false;
    if let Some(offer) = new_core {
        changed = true;
        steps.step(
            &format!("put ainkrad-core {} in {BIN}", offer.build),
            || put(&offer.core, BIN),
        )?;
    }
    if let Some(offer) = &offer {
        command(&steps, offer)?;
    }
    changed |= settings(&steps, env.as_deref(), &domain, key)?;
    migrate(&steps, new_core.is_some())?;
    changed |= unit(&steps)?;
    if changed || !active(UNIT) || !works("systemctl", &["is-enabled", "--quiet", UNIT]) {
        steps.step("start Core, now and at every boot", || {
            run("systemctl", &["enable", UNIT])?;
            run("systemctl", &["restart", UNIT]).map(drop)
        })?;
    }
    caddy(&steps, &domain, asked.internal_tls)?;
    if asked.dry_run {
        println!("Nothing was changed. Run it without --dry-run to do this.");
        return Ok(());
    }
    let health = answers(&build(Path::new(BIN))?)?;
    reachable(&domain)?;
    println!("Core {} is up at https://{domain}.", shown(&health));
    println!("\nPair the app or a computer with this code:");
    core(["pair"]).status().map_err(|source| io(BIN, source))?;
    println!("\nLater:  another code     sudo ainkrad core pair");
    println!("        how it is doing  ainkrad core status");
    println!("        its log          sudo journalctl -u ainkrad-core");
    println!("        its key          {ENV} (keep a copy: a backup can't open logins without it)");
    Ok(())
}

/// The domain asked for, else the one Core has, else asked on the terminal.
fn the_domain(asked: Option<&str>, env: Option<&str>) -> Result<String> {
    let known = env.and_then(app_domain);
    let typed = match asked.or(known.as_deref()) {
        Some(name) => name.to_owned(),
        None => ask_domain()?,
    };
    files::domain(&typed).map_err(Error::Cli)
}

/// Asks for Core's domain, when someone is at the terminal to answer.
fn ask_domain() -> Result<String> {
    use std::io::{BufRead, IsTerminal, Write};
    let missing =
        "Which address is Core for? Add it: sudo ainkrad core install --domain core.example.com";
    if !std::io::stdin().is_terminal() {
        return fail(missing);
    }
    print!("Core's domain, pointing to this server (e.g. core.example.com): ");
    std::io::stdout().flush().ok();
    let mut line = String::new();
    std::io::stdin().lock().read_line(&mut line).ok();
    match line.trim() {
        "" => fail(missing),
        name => Ok(name.to_owned()),
    }
}

/// Where a package is unpacked and tried: a dry run leaves Core's own folder alone, and hardened
/// servers don't let anything run from `/tmp`.
fn unpack_in(dry: bool) -> &'static Path {
    Path::new(if dry { "/var/tmp" } else { OPT })
}

/// The binaries of `--from`, or the ones beside this `ainkrad` (an unpacked package).
fn offered(from: Option<&Path>, dry: bool) -> Result<Option<Offer>> {
    let beside = std::env::current_exe()
        .ok()
        .and_then(|exe| exe.parent().map(Path::to_owned));
    let beside =
        beside.filter(|dir| dir.join("ainkrad-core").is_file() && dir.join("SHA256SUMS").is_file());
    let Some(from) = from.map(Path::to_owned).or(beside) else {
        return Ok(None);
    };
    take(&from, unpack_in(dry)).map(Some)
}

/// The offered Core, when the server has none. One it has is never swapped here: that is an
/// update, with its backup.
fn installable(offer: Option<&Offer>) -> Result<Option<&Offer>> {
    let there = Path::new(BIN);
    match offer {
        Some(offer) if !there.exists() => Ok(Some(offer)),
        Some(offer) if hash(&offer.core)? != hash(there)? => fail(format!(
            "This server has Core {} already, and that is {}. To move to it, with a backup first: sudo ainkrad core update --from …",
            build(there).unwrap_or_else(|_| "(one that doesn't run)".into()),
            offer.build
        )),
        None if !there.exists() => fail(
            "Which ainkrad-core? There is no published release yet: build a package with `ak core package`, copy it here, and add --from <file>. Or let `ak core deploy <ssh-host>` do all of it.",
        ),
        _ => Ok(None),
    }
}

/// Core's user, and its folder with `storage/`.
fn folders(steps: &Steps) -> Result<()> {
    let home = run("getent", &["passwd", USER]).ok();
    let home = home.as_deref().and_then(|entry| entry.split(':').nth(5));
    match home {
        Some(HOME) => steps.fine(&format!("the user {USER}")),
        Some(other) => {
            return fail(format!(
                "This server has a user `{USER}` that isn't Core's (its home is {other}). Core needs that name for itself: rename or remove that user first."
            ));
        }
        None => steps.step(
            &format!("make the user {USER}, which Core runs as and nobody logs in as"),
            || {
                let args = [
                    "--system",
                    "--user-group",
                    "--home-dir",
                    HOME,
                    "--no-create-home",
                    "--shell",
                    "/usr/sbin/nologin",
                    USER,
                ];
                run("useradd", &args).map(drop)
            },
        )?,
    }
    let missing =
        !Path::new(BACKUPS).is_dir() || !Path::new(BIN).parent().is_some_and(Path::is_dir);
    if !missing {
        return Ok(());
    }
    steps.step(
        &format!("make {HOME}, private to {USER}, and {OPT}/bin"),
        || {
            // The offered binaries may have made it private.
            run("install", &["-d", "-m", "755", OPT, &format!("{OPT}/bin")])?;
            let storage = format!("{HOME}/storage");
            let args = [
                "-d", "-m", "700", "-o", USER, "-g", USER, HOME, &storage, BACKUPS,
            ];
            run("install", &args).map(drop)
        },
    )
}

/// The `ainkrad` that came along, on the PATH.
fn command(steps: &Steps, offer: &Offer) -> Result<()> {
    let Some(cli) = &offer.cli else { return Ok(()) };
    if Path::new(CLI).exists() && hash(cli)? == hash(Path::new(CLI))? {
        return Ok(());
    }
    steps.step(&format!("put ainkrad in {CLI}"), || put(cli, CLI))
}

/// Core's `.env`: written once with a key, then kept, but for the address when it changed. A key
/// that doesn't open what the database already holds is refused before Core uses it.
fn settings(steps: &Steps, env: Option<&str>, domain: &str, key: Option<String>) -> Result<bool> {
    let url = format!("https://{domain}");
    if let Some(env) = env {
        if setting(env, "APP_KEY").is_none() {
            return fail(format!(
                "{ENV} has no APP_KEY. Put Core's key back in it, then run this again."
            ));
        }
        if setting(env, "APP_URL").as_deref() == Some(&url) {
            steps.fine(&format!("{ENV}, its key untouched"));
            return Ok(false);
        }
        steps.step(
            &format!("set the address in {ENV} (its key untouched)"),
            || {
                write(
                    ENV,
                    &with_setting(env, "APP_URL", &url),
                    0o600,
                    Some(owner()?),
                )
            },
        )?;
        return Ok(true);
    }
    let (what, brought) = match &key {
        Some(_) => ("the key you gave", true),
        None => ("a new key", false),
    };
    steps.step(&format!("write {ENV} with {what}, readable by {USER} only"), || {
        let key = key.map_or_else(key::generate, Ok)?;
        write(ENV, &files::env(domain, &key), 0o600, Some(owner()?))?;
        key_check().map(drop).or_else(|why| {
            remove(ENV).map_err(|source| io(ENV, source))?;
            let KeyCheck::Locked(error) = why else {
                return Err(why.into());
            };
            fail(if brought {
                format!("With the key you gave: {error} Give the key of the Core this database came from.")
            } else {
                format!(
                    "The database here was made by a Core with its own key, and a new one can't open it: {error} Run this again with that Core's key: --key-file <file>, or --key-file - to paste it."
                )
            })
        })
    })?;
    Ok(true)
}

/// Brings the database up to this Core. Data from before gets a backup first.
fn migrate(steps: &Steps, new_core: bool) -> Result<()> {
    if new_core && migrations().is_some_and(|run| run > 0) {
        steps.step("back up the data that is here", || {
            println!("     {}", backup()?);
            Ok(())
        })?;
    }
    steps.step("bring the database up to date", || {
        core_says(&["migrate", "--force"]).map(drop)
    })
}

/// The systemd unit; whether it changed.
fn unit(steps: &Steps) -> Result<bool> {
    if read(UNIT_FILE)?.as_deref() == Some(&files::unit()) {
        steps.fine(&format!("the service {UNIT}"));
        return Ok(false);
    }
    steps.step(&format!("write the service ({UNIT_FILE})"), || {
        write(UNIT_FILE, &files::unit(), 0o644, None)?;
        run("systemctl", &["daemon-reload"]).map(drop)
    })?;
    Ok(true)
}

/// Makes a backup and returns where it is.
fn backup() -> Result<String> {
    let said = core_says(&["backup"]).or_else(|error| {
        fail(format!(
            "The backup failed, so nothing was changed: {error}"
        ))
    })?;
    let file = said
        .split_whitespace()
        .find(|word| word.ends_with(".dump") && word.starts_with('/'));
    match file {
        Some(file) => Ok(file.to_owned()),
        None => fail(
            "The backup didn't say where it is, so nothing was changed. See: sudo ainkrad core backups",
        ),
    }
}

/// Waits until this very build answers on the server itself.
fn answers(build: &str) -> Result<Health> {
    let until = Instant::now() + Duration::from_secs(60);
    loop {
        if let Ok(health) = status::local()
            && shown(&health) == build
        {
            return Ok(health);
        }
        if Instant::now() > until {
            return fail(format!(
                "Core {build} didn't come up in a minute. Its log says:\n{}\nMore: sudo journalctl -u ainkrad-core",
                log_tail()
            ));
        }
        std::thread::sleep(Duration::from_millis(500));
    }
}

/// Waits until Core answers at its public address: the first certificate takes a while.
fn reachable(domain: &str) -> Result<()> {
    println!("  •  check https://{domain} (the first certificate can take a minute)");
    let core = Core::new(&format!("https://{domain}"));
    let until = Instant::now() + Duration::from_secs(120);
    loop {
        let error = match core.call::<Health>("GET", "/api/health", None, None::<&()>) {
            Ok(_) => return Ok(()),
            Err(error) => error,
        };
        if Instant::now() > until {
            return fail(format!(
                "Core runs on this server, but not yet at its address. {error}\nCheck that {domain} points to this server, that port 443 is open (the provider's firewall and this server's own), and what Caddy says: sudo journalctl -u caddy. Then run this again; for a pair code: sudo ainkrad core pair"
            ));
        }
        std::thread::sleep(Duration::from_secs(3));
    }
}

fn shown(health: &Health) -> String {
    build_text(&health.version, health.commit.as_deref())
}

/// Whether Core is installed on this computer as a service.
pub fn installed() -> bool {
    Path::new(UNIT_FILE).exists()
}

/// Any other `ainkrad core <command>` on Core's server: run as Core's user, on its settings.
/// `restore` stops Core meanwhile, and takes a file only this user can read.
pub fn passthrough(args: &[String]) -> Result<()> {
    if !root() {
        return fail(format!(
            "Core's own commands need root on its server: sudo ainkrad core {}",
            args.join(" ")
        ));
    }
    if args.first().is_some_and(|command| command == "restore") {
        return restore::restore(&args[1..]);
    }
    use std::os::unix::process::CommandExt;
    Err(io(BIN, core(args).exec()))
}
