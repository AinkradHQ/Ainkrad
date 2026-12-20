//! `backup`, `backups` and `restore`: Core's database backups, on the Core box (`ainkrad core …`).

use std::net::{SocketAddr, ToSocketAddrs};
use std::path::PathBuf;

use laravel::console::{Console, command};

use crate::backups::{self, Backups, Restore};
use crate::config::core::Core;

/// Back up the database now (pg_dump, custom format), into the backups folder.
#[command("backup")]
async fn backup(console: &mut Console) -> laravel::Result<u8> {
    let backups = Backups::from_config();
    match backups::run(&backups).await {
        Ok(made) => {
            console.success(format!(
                "Backed up to {}",
                backups.dir.join(&made.name).display()
            ));
            console.note(
                "Restore it on this box, with Core stopped",
                format!("ainkrad core restore {}", made.name),
            );
            Ok(0)
        }
        Err(error) => {
            console.error(format!("Couldn't back up: {error}"));
            Ok(1)
        }
    }
}

/// List the backups in the backups folder, newest first.
#[command("backups")]
async fn list(console: &mut Console) -> laravel::Result<u8> {
    let index = backups::index(&Backups::from_config());
    if index.backups.is_empty() {
        console.line(format!("No backups yet in {}.", index.folder));
    } else {
        console.table(
            ["Name", "Size", "Made"],
            index.backups.iter().map(|backup| {
                [
                    backup.name.clone(),
                    size(backup.size),
                    backup.created_at.strftime("%Y-%m-%d %H:%M UTC").to_string(),
                ]
            }),
        );
    }
    if let Some(last) = index.last.filter(|last| !last.ok) {
        console.warn(format!(
            "The last backup failed ({}): {}",
            last.at.strftime("%Y-%m-%d %H:%M UTC"),
            last.error.unwrap_or_default()
        ));
    }
    console.note(
        "Kept",
        format!(
            "the newest {} daily backups in {}; safety copies until you delete them",
            index.keep, index.folder
        ),
    );
    Ok(0)
}

/// Replace the database with a backup: Core must be stopped; a safety backup is made first.
#[command("restore")]
async fn restore(
    /// The backup: a file, or a name in the backups folder (see `backups`).
    file: PathBuf,
    /// Don't ask for the typed confirmation.
    #[arg(long)]
    yes: bool,
    console: &mut Console,
) -> laravel::Result<u8> {
    let config = laravel::config();
    let core = config.section::<Core>();
    let backups = Backups::from_config();
    let file = if file.is_file() {
        file
    } else {
        backups.dir.join(&file)
    };
    console.warn(format!(
        "This replaces everything in Core's database (notes, hosts, keys, logins, sessions) with {}.",
        file.display()
    ));
    if !yes {
        let answer = console.ask("Type restore to go on").default("").await?;
        if answer.trim() != "restore" {
            console.error(
                "Nothing was changed. Type restore, or pass --yes, to replace the database.",
            );
            return Ok(1);
        }
    }
    let plan = Restore {
        backups,
        pg_restore: core.pg_restore.clone(),
        psql: core.psql.clone(),
        core: serving_at(&config.server.host, config.server.port),
    };
    let safety = match backups::restore(&plan, &file).await {
        Ok(safety) => safety,
        Err(error) => {
            console.error(error);
            return Ok(1);
        }
    };
    let safety = plan.backups.dir.join(&safety.name);
    console.success(format!("Restored {}.", file.display()));
    console.note("The database from before", safety.display().to_string());
    // An older backup has an older schema: bring it up to this Core's now, not at the next start.
    let migrated = std::env::current_exe().and_then(|exe| {
        std::process::Command::new(exe)
            .args(["migrate", "--force"])
            .status()
    });
    if !migrated.is_ok_and(|status| status.success()) {
        console.error(format!(
            "The migrations failed after the restore. To go back: ainkrad core restore {}",
            safety.display()
        ));
        return Ok(1);
    }
    console.success("Migrated. Start Core again.");
    Ok(0)
}

/// Where Core listens, as a client reaches it (0.0.0.0 and :: are reached on loopback).
fn serving_at(host: &str, port: u16) -> Option<SocketAddr> {
    let host = match host {
        "0.0.0.0" | "" => "127.0.0.1",
        "::" => "::1",
        host => host,
    };
    (host, port).to_socket_addrs().ok()?.next()
}

fn size(bytes: u64) -> String {
    match bytes {
        0..1_000 => format!("{bytes} B"),
        1_000..1_000_000 => format!("{:.1} KB", bytes as f64 / 1e3),
        _ => format!("{:.1} MB", bytes as f64 / 1e6),
    }
}
