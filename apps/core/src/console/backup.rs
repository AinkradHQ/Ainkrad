//! `backup [path]`: the whole database in pg_dump's custom format, for `pg_restore`.

use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;

use laravel::config::database::Source;
use laravel::console::{Console, command};

use crate::config::core::Core;

/// Back up the database with pg_dump (custom format; restore with pg_restore).
#[command("backup")]
async fn backup(
    /// Where to write it. Default: storage/backups/core-<date-time>.dump
    path: Option<PathBuf>,
    console: &mut Console,
) -> laravel::Result<u8> {
    let config = laravel::config();
    let database = &config.database;
    let Some(Source::Url(url)) = database
        .connections
        .get(&database.default)
        .map(|connection| &connection.source)
    else {
        console.error("The database isn't set by a URL (DATABASE_URL), so pg_dump can't reach it.");
        return Ok(1);
    };
    let path = path.unwrap_or_else(|| {
        let now = laravel::now().strftime("%Y-%m-%d-%H%M%S");
        config.app.storage_path(format!("backups/core-{now}.dump"))
    });
    if let Some(parent) = path.parent().filter(|p| !p.as_os_str().is_empty()) {
        std::fs::create_dir_all(parent)?;
    }
    let pg_dump = config.section::<Core>().pg_dump.clone();
    let status = tokio::process::Command::new(&pg_dump)
        .args(["--format=custom", "--no-owner", "--file"])
        .arg(&path)
        .arg(format!("--dbname={url}"))
        .status()
        .await;
    match status {
        Ok(status) if status.success() => {
            // It holds token hashes and the encrypted logins: for the owner only.
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600))?;
            console.success(format!("Backed up to {}", path.display()));
            console.note(
                "Restore it with",
                format!("pg_restore --clean --dbname=<url> {}", path.display()),
            );
            Ok(0)
        }
        Ok(status) => {
            console.error(format!("pg_dump failed ({status})."));
            Ok(1)
        }
        Err(error) => {
            console.error(format!(
                "`{pg_dump}` didn't run: {error}. Install the PostgreSQL client tools, or set PG_DUMP."
            ));
            Ok(1)
        }
    }
}
