//! `ainkrad core backup` and `ainkrad core backups` through Core's API, so they work from any
//! computer connected to it. `ainkrad core restore` runs on the Core box (`account::core`).

use ainkrad_protocol::api::{CoreBackup, CoreBackups};
use ainkrad_runner::Result;
use jiff::Timestamp;

use crate::connection::Connection;
use crate::output::{show, table};

/// `ainkrad core backup`: one backup now; answers when Core has written it.
pub fn backup(connection: &Connection, json: bool) -> Result<()> {
    let made: CoreBackup = connection.send("POST", "/api/core/backups", None)?;
    show(json, &made, |made| {
        vec![format!(
            "Backed up {} on {}: {} ({}).",
            connection.core_name,
            connection.core_url,
            made.name,
            size(made.size)
        )]
    });
    Ok(())
}

/// `ainkrad core backups`: the backups on the Core box, newest first, and the last run.
pub fn list(connection: &Connection, json: bool) -> Result<()> {
    let index: CoreBackups = connection.get("/api/core/backups")?;
    show(json, &index, |index| lines(index, Timestamp::now()));
    Ok(())
}

fn lines(index: &CoreBackups, now: Timestamp) -> Vec<String> {
    let mut lines = if index.backups.is_empty() {
        vec!["No backups yet: ainkrad core backup".to_owned()]
    } else {
        table(
            &["NAME", "SIZE", "AGE"],
            index.backups.iter().map(|backup| {
                vec![
                    backup.name.clone(),
                    size(backup.size),
                    age(now, backup.created_at),
                ]
            }),
        )
    };
    if let Some(last) = index.last.as_ref().filter(|last| !last.ok) {
        lines.push(format!(
            "The last backup failed {}: {}",
            age(now, last.at),
            last.error.as_deref().unwrap_or("no reason given")
        ));
    }
    lines.push(format!(
        "Kept on the Core box in {}: the newest {} daily backups, safety copies until you delete them.",
        index.folder, index.keep
    ));
    lines
}

fn size(bytes: u64) -> String {
    match bytes {
        0..1_000 => format!("{bytes} B"),
        1_000..1_000_000 => format!("{:.1} KB", bytes as f64 / 1e3),
        _ => format!("{:.1} MB", bytes as f64 / 1e6),
    }
}

fn age(now: Timestamp, at: Timestamp) -> String {
    let seconds = (now.as_second() - at.as_second()).max(0);
    match seconds {
        0..60 => "just now".to_owned(),
        60..3_600 => format!("{} min ago", seconds / 60),
        3_600..86_400 => format!("{} h ago", seconds / 3_600),
        _ => format!("{} d ago", seconds / 86_400),
    }
}

#[cfg(test)]
mod tests {
    use ainkrad_protocol::api::{BackupRun, CoreBackup, CoreBackups};

    use super::lines;

    #[test]
    fn the_list_shows_size_age_and_a_failure() {
        let at = |s: &str| s.parse().unwrap();
        let index = CoreBackups {
            folder: "/srv/backups".into(),
            keep: 7,
            hour: 3,
            backups: vec![CoreBackup {
                name: "core-2026-12-20-030000-000Z.dump".into(),
                size: 482_133,
                created_at: at("2026-12-20T03:00:01Z"),
            }],
            last: Some(BackupRun {
                at: at("2026-12-20T13:00:00Z"),
                ok: false,
                error: Some("pg_dump failed (exit status: 1): no space left.".into()),
                backup: None,
            }),
        };
        assert_eq!(
            lines(&index, at("2026-12-20T15:00:00Z")),
            [
                "NAME                              SIZE      AGE",
                "core-2026-12-20-030000-000Z.dump  482.1 KB  11 h ago",
                "The last backup failed 2 h ago: pg_dump failed (exit status: 1): no space left.",
                "Kept on the Core box in /srv/backups: the newest 7 daily backups, safety copies until you delete them.",
            ]
        );
    }
}
