//! `backup [path]`: the whole database in pg_dump's custom format, for `pg_restore`.

use std::os::unix::fs::OpenOptionsExt;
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
    // It holds token hashes and the encrypted logins: made 0600 before pg_dump writes to it.
    std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&path)?;
    let pg_dump = config.section::<Core>().pg_dump.clone();
    let (url, password) = without_password(url);
    let mut command = tokio::process::Command::new(&pg_dump);
    command
        .args(["--format=custom", "--no-owner", "--file"])
        .arg(&path)
        .arg(format!("--dbname={url}"));
    // Not in the arguments, where any user on the box could read it with ps.
    if let Some(password) = password {
        command.env("PGPASSWORD", password);
    }
    let status = command.status().await;
    if !status.as_ref().is_ok_and(std::process::ExitStatus::success) {
        let _ = std::fs::remove_file(&path);
    }
    match status {
        Ok(status) if status.success() => {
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

/// The URL without its password, and the password, decoded: `postgres://user:pass@host/db`.
fn without_password(url: &str) -> (String, Option<String>) {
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
mod tests {
    use super::without_password;

    #[test]
    fn the_password_leaves_the_url() {
        assert_eq!(
            without_password("postgres://app:s%40cret:x@db.local:5432/ainkrad?sslmode=require"),
            (
                "postgres://app@db.local:5432/ainkrad?sslmode=require".to_owned(),
                Some("s@cret:x".to_owned())
            )
        );
        assert_eq!(
            without_password("postgres://postgres@127.0.0.1/ainkrad"),
            ("postgres://postgres@127.0.0.1/ainkrad".to_owned(), None)
        );
        assert_eq!(
            without_password("postgres:///ainkrad?host=/var/run/postgresql"),
            (
                "postgres:///ainkrad?host=/var/run/postgresql".to_owned(),
                None
            )
        );
    }
}
