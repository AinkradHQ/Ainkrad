//! Core's database backups: `pg_dump --format=custom` into a private folder, once a day (from
//! [`crate::background`]) and on demand (`POST /api/core/backups`, `backup`), keeping the newest
//! `BACKUP_KEEP`. Restoring one is [`restore`], run on the Core box with Core stopped.
//!
//! Losing a backup through this module is the one thing it must never do: a dump is written to a
//! hidden temporary name and renamed only once pg_dump succeeded and the file is on disk, and old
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

pub use restore::{Restore, ensure_stopped, restore};

/// The daily (and on-demand) backups, the only ones retention deletes.
const DAILY: &str = "core-";
/// Restore's safety copies, kept until the owner deletes them.
const BEFORE_RESTORE: &str = "before-restore-";
const LAST_RUN: &str = "last-run.json";
const PARTIAL: &str = ".partial";
/// A leftover temporary dump older than this is from a run that died; younger, it may be running.
const STALE_PARTIAL: Duration = Duration::from_secs(6 * 3600);

/// One backup at a time in this process: the daily tick and a "Back Up Now" never overlap.
static RUNNING: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

/// Where backups go, how many are kept, and what makes them.
#[derive(Debug, Clone)]
pub struct Backups {
    pub dir: PathBuf,
    /// Daily backups kept, at least 1.
    pub keep: usize,
    /// The UTC hour of the daily backup; 24 or more: none.
    pub hour: u32,
    pub pg_dump: String,
    /// Core's database, password included; `None` when it isn't set by a URL.
    pub url: Option<String>,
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

/// One backup now, then the oldest daily ones past `keep` deleted. How it went is kept as the
/// last run (`GET /api/core/backups`), and a failure is logged; every earlier backup stays.
pub async fn run(backups: &Backups) -> Result<CoreBackup, String> {
    let _one = RUNNING.lock().await;
    let at = laravel::now().timestamp();
    let result = dump(backups, DAILY).await;
    match &result {
        Ok(made) => {
            tracing::info!(name = %made.name, size = made.size, "backed up the database");
            if let Err(error) = prune(&backups.dir, backups.keep) {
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
            if RUNNING.try_lock().is_err() {
                return;
            }
            let _ = run(&backups).await;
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
    let tried_lately = last_try.is_some_and(|at| now_s - at.as_second() < 3600);
    !made_today && !tried_lately
}

/// The list for the API: the backups, newest first, and the last run.
pub fn index(backups: &Backups) -> CoreBackups {
    CoreBackups {
        folder: backups.dir.display().to_string(),
        keep: u32::try_from(backups.keep).unwrap_or(u32::MAX),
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
            name.ends_with(".dump") && (name.starts_with(DAILY) || name.starts_with(BEFORE_RESTORE))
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
        Ok(()) => finish(&temp, &path),
        Err(error) => Err(error),
    };
    if written.is_err() {
        let _ = fs::remove_file(&temp);
    }
    written?;
    describe(&path).map_err(|error| format!("the backup was written but can't be read: {error}."))
}

/// The backups folder, private (0700), without temporary dumps of runs that died.
fn folder(dir: &Path) -> std::io::Result<()> {
    fs::create_dir_all(dir)?;
    fs::set_permissions(dir, fs::Permissions::from_mode(0o700))?;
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
    let (url, password) = without_password(url);
    let mut command = tokio::process::Command::new(pg_dump);
    command
        .args(["--format=custom", "--no-owner", "--file"])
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

/// Deletes the oldest daily backups past `keep`; called only after a new one is in place.
fn prune(dir: &Path, keep: usize) -> std::io::Result<()> {
    let mut daily: Vec<String> = fs::read_dir(dir)?
        .flatten()
        .map(|entry| entry.file_name().to_string_lossy().into_owned())
        .filter(|name| name.starts_with(DAILY) && name.ends_with(".dump"))
        .collect();
    daily.sort_unstable_by(|a, b| b.cmp(a));
    for old in daily.iter().skip(keep.max(1)) {
        fs::remove_file(dir.join(old))?;
    }
    Ok(())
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

/// The URL without its password, and the password, decoded: `postgres://user:pass@host/db`.
pub(crate) fn without_password(url: &str) -> (String, Option<String>) {
    let Some((scheme, rest)) = url.split_once("://") else {
        return (url.to_owned(), None);
    };
    let authority_end = rest.find(['/', '?']).unwrap_or(rest.len());
    let (authority, tail) = rest.split_at(authority_end);
    let Some((userinfo, host)) = authority.rsplit_once('@') else {
        return (url.to_owned(), None);
    };
    let Some((user, password)) = userinfo.split_once(':') else {
        return (url.to_owned(), None);
    };
    let password = percent_encoding::percent_decode_str(password)
        .decode_utf8_lossy()
        .into_owned();
    (format!("{scheme}://{user}@{host}{tail}"), Some(password))
}

#[cfg(test)]
mod tests;
