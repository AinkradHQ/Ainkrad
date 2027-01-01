//! Core's database backups: `pg_dump --format=custom` into a private folder, once a day (from
//! [`crate::background`], `core-…`) and on demand (`POST /api/core/backups`, `backup`,
//! `manual-…`). Dailies are kept as the newest of each UTC day for `BACKUP_KEEP` days; on-demand
//! ones are pruned on their own ([`MANUAL_KEEP`]), so clicking Back Up Now never pushes a daily out.
//! Restoring one is [`restore`], run on the Core box with Core stopped.
//!
//! Losing a backup through this module is the one thing it must never do: a dump is written to a
//! hidden temporary name, synced, read back with `pg_restore --list`, and renamed only then; old
//! backups are deleted only after a new one is in place. Restore's safety copies
//! (`before-restore-…`) are never deleted here.

mod restore;

use std::fs::{self, File};
use std::io::Write;
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::{Duration, SystemTime};

use ainkrad_protocol::api::{BackupRun, CoreBackup, CoreBackups};
use laravel::config::database::Source;
use laravel::time::Timestamp;

use crate::config::core::Core;

pub use restore::{Restore, restore};

/// The daily backups.
const DAILY: &str = "core-";
/// Back Up Now's backups, pruned apart from the daily ones.
const MANUAL: &str = "manual-";
/// How many on-demand backups are kept.
pub const MANUAL_KEEP: usize = 3;
/// Restore's safety copies, kept until the owner deletes them.
const BEFORE_RESTORE: &str = "before-restore-";
const LAST_RUN: &str = "last-run.json";
const PARTIAL: &str = ".partial";
/// A leftover temporary dump older than this is from a run that died; younger, it may be running.
const STALE_PARTIAL: Duration = Duration::from_secs(6 * 3600);

/// One backup at a time in this process: the daily tick and a "Back Up Now" never overlap.
static RUNNING: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

/// Which backup a run makes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    /// The daily one, from the tick.
    Daily,
    /// Back Up Now, or `backup`.
    Manual,
}

/// Where backups go, how many are kept, and what makes them.
#[derive(Clone)]
pub struct Backups {
    pub dir: PathBuf,
    /// For how many days a daily backup is kept, at least 1.
    pub keep: usize,
    /// The UTC hour of the daily backup; 24 or more: none.
    pub hour: u32,
    pub pg_dump: String,
    /// Reads each new backup back (`--list`) before it counts.
    pub pg_restore: String,
    /// Core's database, password included; `None` when it isn't set by a URL. Never in `Debug`.
    pub url: Option<String>,
}

impl std::fmt::Debug for Backups {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let url = self.url.as_deref().map(|url| match split_url(url) {
            Ok((url, Some(_))) => format!("{url} (password hidden)"),
            Ok((url, None)) => url,
            Err(_) => "(hidden)".to_owned(),
        });
        f.debug_struct("Backups")
            .field("dir", &self.dir)
            .field("keep", &self.keep)
            .field("hour", &self.hour)
            .field("pg_dump", &self.pg_dump)
            .field("pg_restore", &self.pg_restore)
            .field("url", &url)
            .finish()
    }
}

impl Backups {
    /// From Core's settings (`BACKUP_*`, `PG_DUMP`, `DATABASE_URL`).
    pub fn from_config() -> Self {
        let config = laravel::config();
        let core = config.section::<Core>();
        let dir = if core.backup_path.is_empty() {
            config.app.storage_path("backups")
        } else {
            PathBuf::from(&core.backup_path)
        };
        Self {
            dir: std::path::absolute(&dir).unwrap_or(dir),
            keep: core.backup_keep.max(1) as usize,
            hour: core.backup_hour,
            pg_dump: core.pg_dump.clone(),
            pg_restore: core.pg_restore.clone(),
            url: database_url(),
        }
    }
}

/// `DATABASE_URL` of the default connection, if it is set by a URL.
pub fn database_url() -> Option<String> {
    let config = laravel::config();
    let database = &config.database;
    match database
        .connections
        .get(&database.default)
        .map(|connection| &connection.source)
    {
        Some(Source::Url(url)) => Some(url.clone()),
        _ => None,
    }
}

/// One backup now, then the older ones of its kind past what is kept deleted. How it went is
/// kept as the last run (`GET /api/core/backups`), and a failure is logged; every earlier backup
/// stays.
pub async fn run(backups: &Backups, kind: Kind) -> Result<CoreBackup, String> {
    let one = RUNNING.lock().await;
    run_holding(backups, kind, one).await
}

/// [`run`], with this process's one-backup lock already held.
async fn run_holding(
    backups: &Backups,
    kind: Kind,
    _one: tokio::sync::MutexGuard<'static, ()>,
) -> Result<CoreBackup, String> {
    let at = laravel::now().timestamp();
    let prefix = match kind {
        Kind::Daily => DAILY,
        Kind::Manual => MANUAL,
    };
    let result = dump(backups, prefix).await;
    match &result {
        Ok(made) => {
            tracing::info!(name = %made.name, size = made.size, "backed up the database");
            let pruned = match kind {
                Kind::Daily => prune_daily(&backups.dir, backups.keep),
                Kind::Manual => prune_manual(&backups.dir, MANUAL_KEEP),
            };
            if let Err(error) = pruned {
                tracing::warn!(%error, "the backup was written, but older ones couldn't be deleted");
            }
        }
        Err(error) => tracing::error!(%error, "the backup failed; every earlier backup is kept"),
    }
    let last = BackupRun {
        at,
        ok: result.is_ok(),
        error: result.as_ref().err().cloned(),
        backup: result.as_ref().ok().cloned(),
    };
    if let Err(error) = save_last(&backups.dir, &last) {
        tracing::warn!(%error, "couldn't keep how the backup went");
    }
    result
}

/// The daily backup, when it is due: from Core's minute tick. It runs on its own task, so the
/// tick goes on; a run already going (a "Back Up Now") makes this one wait, then skip.
pub fn tick() {
    let backups = Backups::from_config();
    let newest = list(&backups.dir)
        .into_iter()
        .find(|backup| backup.name.starts_with(DAILY))
        .map(|backup| backup.created_at);
    let last = load_last(&backups.dir).map(|run| run.at);
    if due(laravel::now().timestamp(), backups.hour, newest, last) {
        laravel::task::spawn(async move {
            // Held from here through the run: nothing can start a second backup in between.
            let Ok(one) = RUNNING.try_lock() else {
                return;
            };
            let _ = run_holding(&backups, Kind::Daily, one).await;
        });
    }
}

/// Due once a day: at or after `hour` (UTC), with no daily backup from today, and no try in the
/// last hour (a failing pg_dump is tried hourly, not every minute).
fn due(now: Timestamp, hour: u32, newest: Option<Timestamp>, last_try: Option<Timestamp>) -> bool {
    const DAY: i64 = 86_400;
    let now_s = now.as_second();
    if hour > 23 || now_s.rem_euclid(DAY) < i64::from(hour) * 3600 {
        return false;
    }
    let made_today =
        newest.is_some_and(|at| at.as_second().div_euclid(DAY) == now_s.div_euclid(DAY));
    // A clock set back makes a try look like it is from the future: that isn't "lately".
    let tried_lately = last_try.is_some_and(|at| (0..3600).contains(&(now_s - at.as_second())));
    !made_today && !tried_lately
}

/// The list for the API: the backups, newest first, and the last run.
pub fn index(backups: &Backups) -> CoreBackups {
    CoreBackups {
        folder: backups.dir.display().to_string(),
        keep: u32::try_from(backups.keep).unwrap_or(u32::MAX),
        manual_keep: MANUAL_KEEP as u32,
        hour: backups.hour,
        backups: list(&backups.dir),
        last: load_last(&backups.dir),
    }
}

/// The backups in `dir` (daily ones and safety copies), newest first. A missing folder has none.
pub fn list(dir: &Path) -> Vec<CoreBackup> {
    let Ok(entries) = fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut found: Vec<CoreBackup> = entries
        .flatten()
        .filter(|entry| {
            let name = entry.file_name();
            let name = name.to_string_lossy();
            name.ends_with(".dump")
                && [DAILY, MANUAL, BEFORE_RESTORE]
                    .iter()
                    .any(|prefix| name.starts_with(prefix))
        })
        .filter_map(|entry| describe(&entry.path()).ok())
        .collect();
    found.sort_by(|a, b| (b.created_at, &b.name).cmp(&(a.created_at, &a.name)));
    found
}

/// Writes one backup named `<prefix><UTC time>.dump` and describes it. Nothing named like a
/// backup exists until pg_dump succeeded and the file is synced to disk.
async fn dump(backups: &Backups, prefix: &str) -> Result<CoreBackup, String> {
    let url = backups
        .url
        .as_deref()
        .ok_or("Core's database isn't set by a URL (DATABASE_URL), so pg_dump can't reach it.")?;
    let dir = &backups.dir;
    folder(dir).map_err(|error| {
        format!(
            "the backups folder {} couldn't be made: {error}.",
            dir.display()
        )
    })?;
    // Milliseconds keep names unique and in order, so the newest sorts first by name.
    let name = format!(
        "{prefix}{}.dump",
        laravel::now().strftime("%Y-%m-%d-%H%M%S-%3fZ")
    );
    let path = dir.join(&name);
    let temp = dir.join(format!(".{name}{PARTIAL}"));
    let written = match write(&backups.pg_dump, url, &temp).await {
        Ok(()) => match toc(&backups.pg_restore, &temp).await {
            Ok(_) => finish(&temp, &path),
            Err(error) => Err(format!("the new dump doesn't read back{error}")),
        },
        Err(error) => Err(error),
    };
    if written.is_err() {
        let _ = fs::remove_file(&temp);
    }
    written?;
    describe(&path).map_err(|error| format!("the backup was written but can't be read: {error}."))
}

/// The backups folder, without temporary dumps of runs that died. Made private (0700) when this
/// makes it; a folder the owner made (`BACKUP_PATH`) keeps the permissions they gave it.
fn folder(dir: &Path) -> std::io::Result<()> {
    if !dir.is_dir() {
        fs::create_dir_all(dir)?;
        fs::set_permissions(dir, fs::Permissions::from_mode(0o700))?;
    }
    let now = SystemTime::now();
    for entry in fs::read_dir(dir)?.flatten() {
        let name = entry.file_name();
        let name = name.to_string_lossy();
        let old = entry
            .metadata()
            .and_then(|meta| meta.modified())
            .is_ok_and(|at| now.duration_since(at).unwrap_or_default() > STALE_PARTIAL);
        if name.starts_with('.') && name.ends_with(PARTIAL) && old {
            let _ = fs::remove_file(entry.path());
        }
    }
    Ok(())
}

/// Runs pg_dump into `temp`, made 0600 first: a dump holds token hashes and encrypted logins.
async fn write(pg_dump: &str, url: &str, temp: &Path) -> Result<(), String> {
    fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(temp)
        .map_err(|error| format!("couldn't write in the backups folder: {error}."))?;
    let (url, password) = split_url(url)?;
    let mut command = tokio::process::Command::new(pg_dump);
    command
        // Without the Brain's vectors (`crate::brain::meaning`): their type is of an extension
        // Core's role can't add, and they are made again from the record.
        .args([
            "--format=custom",
            "--no-owner",
            "--exclude-table=brain_meaning",
            "--file",
        ])
        .arg(temp)
        .arg(format!("--dbname={url}"))
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::piped());
    // Not in the arguments, where any user on the box could read it with ps.
    if let Some(password) = password {
        command.env("PGPASSWORD", password);
    }
    let output = command.output().await.map_err(|error| {
        if error.kind() == std::io::ErrorKind::NotFound {
            format!(
                "{pg_dump} isn't installed on the Core box. Install the PostgreSQL client tools, or set PG_DUMP."
            )
        } else {
            format!("{pg_dump} didn't run: {error}.")
        }
    })?;
    if !output.status.success() {
        return Err(format!(
            "pg_dump failed ({}){}",
            output.status,
            said(&output.stderr)
        ));
    }
    Ok(())
}

/// pg_restore's table of contents of `file` (`--list`), or why it can't read it, as `: <why>`.
pub(crate) async fn toc(pg_restore: &str, file: &Path) -> Result<String, String> {
    let output = tokio::process::Command::new(pg_restore)
        .arg("--list")
        .arg(file)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .output()
        .await
        .map_err(|error| {
            if error.kind() == std::io::ErrorKind::NotFound {
                format!(
                    ": {pg_restore} isn't installed on the Core box. Install the PostgreSQL client tools, or set PG_RESTORE."
                )
            } else {
                format!(": {pg_restore} didn't run: {error}.")
            }
        })?;
    if !output.status.success() {
        return Err(said(&output.stderr));
    }
    Ok(String::from_utf8_lossy(&output.stdout).into_owned())
}

/// The last line a tool wrote to stderr, as `: <line>`, or `.` when it said nothing.
pub(crate) fn said(stderr: &[u8]) -> String {
    let text = String::from_utf8_lossy(stderr);
    match text
        .lines()
        .rev()
        .map(str::trim)
        .find(|line| !line.is_empty())
    {
        Some(line) => {
            let line: String = line.chars().take(300).collect();
            let end = if line.ends_with('.') { "" } else { "." };
            format!(": {line}{end}")
        }
        None => ".".to_owned(),
    }
}

/// Syncs a finished dump to disk, then gives it its backup name and syncs the folder.
fn finish(temp: &Path, path: &Path) -> Result<(), String> {
    let synced = || -> std::io::Result<u64> {
        let file = File::open(temp)?;
        let size = file.metadata()?.len();
        if size > 0 {
            file.sync_all()?;
        }
        Ok(size)
    };
    match synced() {
        Ok(0) => return Err("pg_dump wrote nothing.".to_owned()),
        Ok(_) => {}
        Err(error) => return Err(format!("the dump couldn't be saved: {error}.")),
    }
    fs::rename(temp, path).map_err(|error| format!("the dump couldn't be named: {error}."))?;
    if let Some(dir) = path.parent() {
        // The rename itself on disk; not every filesystem lets a folder be synced.
        let _ = File::open(dir).and_then(|dir| dir.sync_all());
    }
    Ok(())
}

fn describe(path: &Path) -> std::io::Result<CoreBackup> {
    let meta = fs::metadata(path)?;
    let created_at = meta
        .modified()
        .ok()
        .and_then(|at| Timestamp::try_from(at).ok())
        .unwrap_or(Timestamp::UNIX_EPOCH);
    Ok(CoreBackup {
        name: path
            .file_name()
            .map(|name| name.to_string_lossy().into_owned())
            .unwrap_or_default(),
        size: meta.len(),
        created_at,
    })
}

/// Keeps the newest daily backup of each UTC day, for the newest `days` days; deletes the rest of
/// the dailies. Called only after a new one is in place.
fn prune_daily(dir: &Path, days: usize) -> std::io::Result<()> {
    let mut kept_days: Vec<String> = Vec::new();
    for name in named(dir, DAILY)? {
        // `core-YYYY-MM-DD-…`: the UTC day is in the name.
        let day = name.get(DAILY.len()..DAILY.len() + 10).unwrap_or_default();
        if !kept_days.iter().any(|kept| kept == day) && kept_days.len() < days.max(1) {
            kept_days.push(day.to_owned());
        } else {
            remove(&dir.join(&name))?;
        }
    }
    Ok(())
}

/// Keeps the newest `keep` on-demand backups.
fn prune_manual(dir: &Path, keep: usize) -> std::io::Result<()> {
    for name in named(dir, MANUAL)?.iter().skip(keep.max(1)) {
        remove(&dir.join(name))?;
    }
    Ok(())
}

/// The backups named `<prefix>….dump`, newest first (names sort by time).
fn named(dir: &Path, prefix: &str) -> std::io::Result<Vec<String>> {
    let mut names: Vec<String> = fs::read_dir(dir)?
        .flatten()
        .map(|entry| entry.file_name().to_string_lossy().into_owned())
        .filter(|name| name.starts_with(prefix) && name.ends_with(".dump"))
        .collect();
    names.sort_unstable_by(|a, b| b.cmp(a));
    Ok(names)
}

/// Deletes a file; one already gone (the owner, or another run) is fine.
fn remove(path: &Path) -> std::io::Result<()> {
    match fs::remove_file(path) {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        other => other,
    }
}

fn load_last(dir: &Path) -> Option<BackupRun> {
    let text = fs::read(dir.join(LAST_RUN)).ok()?;
    serde_json::from_slice(&text).ok()
}

/// Keeps the last run beside the backups (not in the database, which a restore replaces).
fn save_last(dir: &Path, last: &BackupRun) -> std::io::Result<()> {
    fs::create_dir_all(dir)?;
    let temp = dir.join(format!(".{LAST_RUN}{PARTIAL}"));
    let mut file = fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&temp)?;
    file.write_all(&serde_json::to_vec(last).map_err(std::io::Error::other)?)?;
    file.sync_all()?;
    fs::rename(&temp, dir.join(LAST_RUN))
}

/// The URL without its password, and the password, decoded: from `user:pass@` or a `password=`
/// parameter (`postgres://user:pass@host/db`). An `sslpassword=` parameter is refused: libpq takes
/// it only on the command line, where anyone on the box could read it.
pub(crate) fn split_url(url: &str) -> Result<(String, Option<String>), String> {
    let decode = |text: &str| {
        percent_encoding::percent_decode_str(text)
            .decode_utf8_lossy()
            .into_owned()
    };
    let (url, query) = match url.split_once('?') {
        Some((url, query)) => (url, Some(query)),
        None => (url, None),
    };
    let mut password = None;
    let mut kept = Vec::new();
    for pair in query.into_iter().flat_map(|query| query.split('&')) {
        match pair.split_once('=').map_or(pair, |(key, _)| key) {
            "sslpassword" => {
                return Err(
                    "DATABASE_URL has an sslpassword, which pg_dump could only get in its arguments. Use a key without a passphrase, or a password.".to_owned(),
                );
            }
            "password" => password = pair.split_once('=').map(|(_, value)| decode(value)),
            _ => kept.push(pair),
        }
    }
    let mut base = url.to_owned();
    if let Some((scheme, rest)) = url.split_once("://") {
        let authority_end = rest.find('/').unwrap_or(rest.len());
        let (authority, tail) = rest.split_at(authority_end);
        if let Some((userinfo, host)) = authority.rsplit_once('@')
            && let Some((user, secret)) = userinfo.split_once(':')
        {
            password = Some(decode(secret));
            base = format!("{scheme}://{user}@{host}{tail}");
        }
    }
    if !kept.is_empty() {
        base = format!("{base}?{}", kept.join("&"));
    }
    Ok((base, password))
}

#[cfg(test)]
mod tests;
