//! Running the server's own tools for `ainkrad core install`: systemd, apt, Postgres, and Core as
//! its user. Each failure says which step failed, with the tool's last line.

use std::cell::Cell;
use std::fs;
use std::io::IsTerminal;
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt, fchown};
use std::path::Path;
use std::process::{Command, Output, Stdio};
use std::time::Instant;

use ainkrad_runner::{Error, Result};

use super::bar;
use super::files::{BIN, HOME, UNIT, USER};

pub fn fail<T>(message: impl Into<String>) -> Result<T> {
    Err(Error::Cli(message.into()))
}

/// The steps of a command: each is said, and done unless this is a dry run. On a terminal they
/// share one live progress line (`bar`); elsewhere, as in logs and tests, each gets a line.
pub struct Steps {
    pub dry: bool,
    bar: Option<Bar>,
    /// Told each step as it starts (Core's update status).
    report: Option<Report>,
}

type Report = Box<dyn Fn(&str)>;

struct Bar {
    total: usize,
    done: Cell<usize>,
    start: Instant,
}

impl Steps {
    pub fn new(dry: bool) -> Self {
        Self {
            dry,
            bar: None,
            report: None,
        }
    }

    /// These steps, each also told to `report` as it starts.
    pub fn reporting(self, report: impl Fn(&str) + 'static) -> Self {
        Self {
            report: Some(Box::new(report)),
            ..self
        }
    }

    /// With the live line when stdout is a terminal. `total` is the most steps this can take.
    pub fn live(dry: bool, total: usize) -> Self {
        let live = !dry && std::io::stdout().is_terminal();
        let bar = live.then(|| Bar {
            total,
            done: Cell::new(0),
            start: Instant::now(),
        });
        Self {
            dry,
            bar,
            report: None,
        }
    }

    pub fn step(&self, what: &str, work: impl FnOnce() -> Result<()>) -> Result<()> {
        if self.dry {
            println!("  would  {what}");
            return Ok(());
        }
        if let Some(report) = &self.report {
            report(what);
        }
        let Some(bar) = &self.bar else {
            println!("  •  {what}");
            return work();
        };
        let (done, label) = (bar.done.get(), bar::label(what));
        let out = bar::during(done, bar.total, &label, work);
        bar.done.set(done + 1);
        if out.is_err() {
            bar::end(false, done, bar.total, &label);
        }
        out
    }

    /// Something already as it should be: said on its own line only without the live one.
    pub fn fine(&self, what: &str) {
        if self.bar.is_none() {
            println!("  ✓  {what}");
        }
    }

    /// The last line: the bar full, with how it ended.
    pub fn done(&self, what: &str) {
        match &self.bar {
            Some(bar) => {
                let took = bar.start.elapsed().as_secs();
                let took = if took < 60 {
                    format!("{took}s")
                } else {
                    format!("{}m{:02}s", took / 60, took % 60)
                };
                bar::end(true, bar.total, bar.total, &format!("{what} · {took}"));
            }
            None => println!("{what}"),
        }
    }
}

/// A Linux server with systemd, and root: what every one of these commands needs.
pub fn ready(command: &str) -> Result<()> {
    if !cfg!(target_os = "linux") || !Path::new("/run/systemd/system").exists() {
        return fail(format!(
            "`ainkrad core {command}` is for a Linux server that runs systemd. On this computer, Core runs with: ak dev"
        ));
    }
    if !root() {
        return fail(format!("This needs root: sudo ainkrad core {command} …"));
    }
    Ok(())
}

pub fn root() -> bool {
    rustix::process::geteuid().is_root()
}

/// Runs a tool and returns its stdout.
pub fn run(program: &str, args: &[&str]) -> Result<String> {
    finish(program, Command::new(program).args(args)).map(|out| printed(&out.stdout))
}

/// Whether a tool ran and succeeded.
pub fn works(program: &str, args: &[&str]) -> bool {
    run(program, args).is_ok()
}

fn finish(name: &str, command: &mut Command) -> Result<Output> {
    let out = command
        .stdin(Stdio::null())
        .output()
        .or_else(|error| fail(format!("`{name}` didn't run: {error}")))?;
    if out.status.success() {
        return Ok(out);
    }
    fail(format!("`{name}` failed: {}", said(&out)))
}

fn printed(bytes: &[u8]) -> String {
    String::from_utf8_lossy(bytes).trim().to_owned()
}

/// The last thing a failed tool said.
fn said(out: &Output) -> String {
    let (stderr, stdout) = (
        String::from_utf8_lossy(&out.stderr),
        String::from_utf8_lossy(&out.stdout),
    );
    (stderr.lines().rev().chain(stdout.lines().rev()))
        .map(str::trim)
        .find(|line| !line.is_empty())
        .unwrap_or("it said nothing")
        .to_owned()
}

/// Installs Debian packages, waiting for another apt (a fresh server updates itself).
pub fn apt(packages: &[&str]) -> Result<()> {
    if !Path::new("/usr/bin/apt-get").exists() {
        return fail(format!(
            "This server has no apt. Install {} yourself (PostgreSQL 17 or newer), then run this again.",
            packages.join(" and ")
        ));
    }
    let apt = |args: &[&str]| {
        let mut command = Command::new("apt-get");
        command
            .args(["-y", "-q", "-o", "DPkg::Lock::Timeout=300"])
            .args(args)
            .env("DEBIAN_FRONTEND", "noninteractive")
            .env("NEEDRESTART_MODE", "a");
        finish("apt-get", &mut command)
    };
    // A broken extra repository fails this, and the packages may install all the same.
    let updated = apt(&["update"]);
    let mut install = vec!["install", "--no-install-recommends"];
    install.extend(packages);
    match (apt(&install), updated) {
        (Ok(_), _) => {
            // Packages may make systemd restart itself, which refuses connections for a moment.
            for _ in 0..60 {
                if works("systemctl", &["show", "--property=Version"]) {
                    break;
                }
                std::thread::sleep(std::time::Duration::from_millis(500));
            }
            Ok(())
        }
        (Err(error), Ok(_)) | (Err(_), Err(error)) => fail(format!(
            "Couldn't install {}: {error}. Fix apt, then run this again.",
            packages.join(" and ")
        )),
    }
}

/// Runs SQL as Postgres's own superuser and returns the first value.
pub fn sql(database: &str, sql: &str) -> Result<String> {
    let args = [
        "-u",
        "postgres",
        "--",
        "psql",
        "-X",
        "-q",
        "-v",
        "ON_ERROR_STOP=1",
        "-tAc",
        sql,
        database,
    ];
    finish("psql", Command::new("runuser").args(args).current_dir("/"))
        .map(|out| printed(&out.stdout))
}

/// Core's own command, as the service runs it: its user, its folder, and no settings from this
/// shell, which would win over its `.env`.
pub fn core<S: AsRef<std::ffi::OsStr>>(args: impl IntoIterator<Item = S>) -> Command {
    let mut command = Command::new("/usr/sbin/runuser");
    command
        .args(["-u", USER, "--", BIN])
        .args(args)
        .current_dir(HOME)
        .env_clear()
        .env("HOME", HOME)
        .env("PATH", "/usr/local/bin:/usr/bin:/bin");
    if let Some(term) = std::env::var_os("TERM") {
        command.env("TERM", term);
    }
    command
}

/// [`core`], returning what it printed: tables on stdout, then its notes on stderr.
pub fn core_says(args: &[&str]) -> Result<String> {
    let out = finish(&format!("ainkrad-core {}", args.join(" ")), &mut core(args))?;
    Ok(
        format!("{}\n{}", printed(&out.stdout), printed(&out.stderr))
            .trim()
            .to_owned(),
    )
}

/// Why `key:check` didn't pass.
pub enum KeyCheck {
    /// Exit 3: some stored secret doesn't open with Core's key; what it said.
    Locked(String),
    /// Anything else (no database, no Core binary, …).
    Other(Error),
}

impl From<KeyCheck> for Error {
    fn from(why: KeyCheck) -> Self {
        match why {
            KeyCheck::Locked(said) => Self::Cli(said),
            KeyCheck::Other(error) => error,
        }
    }
}

/// Core's `key:check`: what it printed when everything opens.
pub fn key_check() -> std::result::Result<String, KeyCheck> {
    let out = core(["key:check"])
        .stdin(Stdio::null())
        .output()
        .map_err(|error| {
            KeyCheck::Other(Error::Cli(format!(
                "`ainkrad-core key:check` didn't run: {error}"
            )))
        })?;
    let text = format!("{}\n{}", printed(&out.stdout), printed(&out.stderr));
    match out.status.code() {
        Some(0) => Ok(text.trim().to_owned()),
        Some(3) => Err(KeyCheck::Locked(text.trim().to_owned())),
        _ => Err(KeyCheck::Other(Error::Cli(format!(
            "`ainkrad-core key:check` failed: {}",
            said(&out)
        )))),
    }
}

pub fn active(unit: &str) -> bool {
    works("systemctl", &["is-active", "--quiet", unit])
}

/// The last lines of Core's log, for a failure to start.
pub fn log_tail() -> String {
    run(
        "journalctl",
        &["-u", UNIT, "-n", "8", "--no-pager", "-o", "cat"],
    )
    .unwrap_or_default()
}

pub fn read(path: &str) -> Result<Option<String>> {
    match fs::read_to_string(path) {
        Ok(text) => Ok(Some(text)),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(source) => Err(io(path, source)),
    }
}

/// Writes a file whole or not at all: a temporary one beside it, synced, then renamed. `owner`
/// gets it, else root keeps it.
pub fn write(path: &str, text: &str, mode: u32, owner: Option<(u32, u32)>) -> Result<()> {
    replace(path, text.as_bytes(), mode, owner).map_err(|source| io(path, source))
}

/// [`write`] for anything readable: made anew beside `path`, then renamed over it in one step,
/// so whoever runs or reads the old one keeps it.
pub fn replace(
    path: &str,
    from: impl std::io::Read,
    mode: u32,
    owner: Option<(u32, u32)>,
) -> std::io::Result<()> {
    let temp = format!("{path}.new");
    create(&temp, from, mode, owner)?;
    fs::rename(&temp, path)
}

/// Makes the file `path` anew from `from`. Core's user owns some of these folders, so root never
/// writes through a link left there: the name is freed, made exclusively, and only the open file
/// is given away.
pub fn create(
    path: &str,
    mut from: impl std::io::Read,
    mode: u32,
    owner: Option<(u32, u32)>,
) -> std::io::Result<()> {
    remove(path)?;
    let mut file = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(mode)
        .open(path)?;
    file.set_permissions(fs::Permissions::from_mode(mode))?;
    if let Some((user, group)) = owner {
        fchown(&file, Some(user), Some(group))?;
    }
    std::io::copy(&mut from, &mut file)?;
    file.sync_all()
}

/// Deletes a file; one that isn't there is fine.
pub fn remove(path: &str) -> std::io::Result<()> {
    match fs::remove_file(path) {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        other => other,
    }
}

/// Core's user and group ids.
pub fn owner() -> Result<(u32, u32)> {
    let id = |flag| {
        run("id", &[flag, USER])?
            .parse()
            .or_else(|_| fail(format!("`id {flag} {USER}` gave no number")))
    };
    Ok((id("-u")?, id("-g")?))
}

pub fn io(path: impl AsRef<Path>, source: std::io::Error) -> Error {
    Error::Io {
        path: path.as_ref().to_owned(),
        source,
    }
}
