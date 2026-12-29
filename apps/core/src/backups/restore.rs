//! Restoring a backup over Core's database, on the Core box, with Core stopped.
//!
//! In order, each step only if the one before succeeded: pg_restore must be able to read the file;
//! nothing may be using the database (Core answering on its port, or any other connection); a fresh
//! safety backup of the database as it is now; then the backup is loaded in ONE transaction:
//! `DROP SCHEMA public CASCADE`, the backup's SQL for that schema from `pg_restore --file=-`, and
//! `COMMIT` written only once pg_restore exited cleanly. Any failure rolls the whole transaction back, so the
//! database is either the backup or exactly what it was.
//!
//! Dropping the schema rather than `pg_restore --clean`: `--clean` drops only what is in the
//! backup, so tables a newer Core added would survive an older backup and its migrations would
//! fail on them as Core starts. Dropping `public` needs Core's database role to own the database
//! (PostgreSQL 15 and later give `public` to the database's owner), as `ainkrad core install`
//! sets it up.
//!
//! Only what is in `public` is loaded, which is all Core has. An extension in the backup isn't:
//! Core's role may not create one (pgvector, which `ainkrad core install` adds as Postgres's
//! superuser and `ainkrad core restore` puts back, since dropping `public` drops it too).
//!
//! A backup with large objects is refused: pg_restore writes them in their own transactions, so
//! the one-transaction promise wouldn't hold. Core stores none.

use std::net::{SocketAddr, TcpStream};
use std::path::Path;
use std::process::Stdio;
use std::time::Duration;

use ainkrad_protocol::api::CoreBackup;
use laravel::config::database::ConnectionConfig;
use laravel::db::{self, DatabaseManager};
use tokio::io::{AsyncReadExt, AsyncWriteExt};

use super::{BEFORE_RESTORE, Backups, dump, said, split_url, toc};

/// What a restore needs beside the backups' own settings (pg_restore is `backups.pg_restore`).
#[derive(Debug, Clone)]
pub struct Restore {
    pub backups: Backups,
    pub psql: String,
    /// Where Core serves; something answering there means Core is running.
    pub core: Option<SocketAddr>,
}

/// Replaces Core's database with the backup at `file`, safety backup first. Returns the safety
/// backup. Every error says what happened to the database, and where the safety backup is.
pub async fn restore(plan: &Restore, file: &Path) -> Result<CoreBackup, String> {
    let url = (plan.backups.url.as_deref()).ok_or(
        "Core's database isn't set by a URL (DATABASE_URL), so it can't be restored here.",
    )?;
    readable(&plan.backups.pg_restore, file).await?;
    ensure_stopped(url, plan.core).await?;
    let safety = dump(&plan.backups, BEFORE_RESTORE)
        .await
        .map_err(|error| format!("Nothing was changed: the safety backup failed: {error}"))?;
    let kept = plan.backups.dir.join(&safety.name);
    load(plan, url, file).await.map_err(|error| {
        format!(
            "The restore failed and the database was left as it was: {error} A copy of it from just before is in {}.",
            kept.display()
        )
    })?;
    Ok(safety)
}

/// Refuses while anything uses the database: Core answering at `core`, or any other connection.
async fn ensure_stopped(url: &str, core: Option<SocketAddr>) -> Result<(), String> {
    const STOP: &str =
        "Stop Core first (its service, or `ak dev`), then restore. Nothing was changed.";
    if let Some(addr) = core
        && TcpStream::connect_timeout(&addr, Duration::from_secs(1)).is_ok()
    {
        return Err(format!("Core is running: it answers on {addr}. {STOP}"));
    }
    let unreachable = |error: laravel::Error| format!("Core's database can't be reached: {error}.");
    let database = laravel::resolve::<DatabaseManager>()
        .await
        .map_err(unreachable)?;
    let connection = database
        .connect(ConnectionConfig::new(url))
        .map_err(unreachable)?;
    let counted = db::query!(
        connection,
        "SELECT count(*) FROM pg_stat_activity
         WHERE datname = current_database() AND pid <> pg_backend_pid()
           AND backend_type = 'client backend'"
    )
    .scalar::<i64>()
    .await;
    connection.close().await;
    let others = counted.map_err(unreachable)?.unwrap_or(0);
    if others > 0 {
        return Err(format!(
            "Something is using Core's database ({others} other connection{}): Core, or another program. {STOP}",
            if others == 1 { "" } else { "s" }
        ));
    }
    Ok(())
}

/// pg_restore can read the file as a backup (`--list` reads its table of contents), and it has
/// no large objects, which pg_restore would write outside the one transaction.
async fn readable(pg_restore: &str, file: &Path) -> Result<(), String> {
    if !file.is_file() {
        return Err(format!("There is no backup at {}.", file.display()));
    }
    let listed = toc(pg_restore, file).await.map_err(|why| {
        format!(
            "{} isn't a backup pg_restore can read{why} Nothing was changed.",
            file.display()
        )
    })?;
    let large_objects = listed
        .lines()
        .filter(|line| !line.starts_with(';'))
        .any(|line| line.contains(" BLOB") || line.contains(" LARGE OBJECT"));
    if large_objects {
        return Err(format!(
            "{} has large objects, which can't be restored in one transaction. Nothing was changed.",
            file.display()
        ));
    }
    Ok(())
}

fn didnt_run(tool: &str, setting: &str, error: &std::io::Error) -> String {
    if error.kind() == std::io::ErrorKind::NotFound {
        format!(
            "{tool} isn't installed on the Core box. Install the PostgreSQL client tools, or set {setting}. Nothing was changed."
        )
    } else {
        format!("{tool} didn't run: {error}. Nothing was changed.")
    }
}

/// pg_restore's SQL into psql, inside one transaction that commits only if pg_restore succeeded.
async fn load(plan: &Restore, url: &str, file: &Path) -> Result<(), String> {
    let (url, password) = split_url(url)?;
    let pg_restore = &plan.backups.pg_restore;
    let mut reader = tokio::process::Command::new(pg_restore)
        .args(["--no-owner", "--no-acl", "--schema=public", "--file=-"])
        .arg(file)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true)
        .spawn()
        .map_err(|error| didnt_run(pg_restore, "PG_RESTORE", &error))?;
    let mut psql = tokio::process::Command::new(&plan.psql);
    psql.args([
        "--no-psqlrc",
        "--quiet",
        "--set=ON_ERROR_STOP=1",
        "--file=-",
    ])
    .arg(format!("--dbname={url}"))
    .stdin(Stdio::piped())
    .stdout(Stdio::null())
    .stderr(Stdio::piped())
    .kill_on_drop(true);
    if let Some(password) = password {
        psql.env("PGPASSWORD", password);
    }
    let mut writer = psql
        .spawn()
        .map_err(|error| didnt_run(&plan.psql, "PSQL", &error))?;
    let (Some(mut sql), Some(mut input), Some(reader_err), Some(writer_err)) = (
        reader.stdout.take(),
        writer.stdin.take(),
        reader.stderr.take(),
        writer.stderr.take(),
    ) else {
        return Err("pg_restore and psql couldn't be connected.".to_owned());
    };
    let pump = async {
        input
            .write_all(
                b"SET client_min_messages = warning;\nBEGIN;\nDROP SCHEMA public CASCADE;\nCREATE SCHEMA public;\n",
            )
            .await?;
        tokio::io::copy(&mut sql, &mut input).await?;
        let status = reader.wait().await?;
        if status.success() {
            input.write_all(b"COMMIT;\n").await?;
        }
        // Closing psql's input without COMMIT ends its session: the transaction rolls back.
        drop(input);
        Ok::<_, std::io::Error>(status)
    };
    let (pumped, reader_said, writer_said) =
        tokio::join!(pump, read_all(reader_err), read_all(writer_err));
    let wrote = writer.wait().await;
    match (pumped, wrote) {
        (Ok(status), _) if !status.success() => Err(format!(
            "pg_restore failed ({status}){}",
            said(&reader_said)
        )),
        (_, Ok(status)) if !status.success() => {
            Err(format!("psql failed ({status}){}", said(&writer_said)))
        }
        (Err(error), _) => Err(format!(
            "feeding psql failed: {error}{}",
            said(&writer_said)
        )),
        (_, Err(error)) => Err(format!("psql didn't finish: {error}.")),
        (Ok(_), Ok(_)) => Ok(()),
    }
}

async fn read_all(mut from: impl tokio::io::AsyncRead + Unpin) -> Vec<u8> {
    let mut all = Vec::new();
    let _ = from.read_to_end(&mut all).await;
    all
}
