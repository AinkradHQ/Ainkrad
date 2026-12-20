#![allow(clippy::unwrap_used)]

use std::path::PathBuf;

use laravel::time::Timestamp;

use super::{due, list, prune, said, without_password};

fn at(text: &str) -> Timestamp {
    text.parse().unwrap()
}

#[test]
fn the_daily_backup_is_due_once_a_day_after_its_hour() {
    let now = at("2026-12-20T03:05:00Z");
    assert!(due(now, 3, None, None), "never backed up");
    assert!(due(now, 3, Some(at("2026-12-19T03:00:00Z")), None));
    assert!(
        !due(at("2026-12-20T02:59:00Z"), 3, None, None),
        "before its hour"
    );
    assert!(
        !due(now, 3, Some(at("2026-12-20T00:30:00Z")), None),
        "one from today"
    );
    assert!(
        !due(now, 3, None, Some(at("2026-12-20T02:30:00Z"))),
        "tried within the hour"
    );
    assert!(
        due(now, 3, None, Some(at("2026-12-20T01:59:00Z"))),
        "a failure is tried again hourly"
    );
    assert!(
        due(
            at("2026-12-20T22:00:00Z"),
            3,
            Some(at("2026-12-19T03:00:00Z")),
            None
        ),
        "Core was down at 3"
    );
    assert!(!due(now, 24, None, None), "24 turns it off");
}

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

#[test]
fn a_tool_says_its_last_line() {
    assert_eq!(said(b"pg_dump: error: no\n\n"), ": pg_dump: error: no.");
    assert_eq!(said(b""), ".");
}

fn folder(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("ainkrad-prune-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

#[test]
fn retention_keeps_the_newest_daily_backups_and_every_safety_copy() {
    let dir = folder("keep");
    for day in 10..20 {
        std::fs::write(
            dir.join(format!("core-2026-12-{day}-030000-000Z.dump")),
            "x",
        )
        .unwrap();
    }
    std::fs::write(dir.join("before-restore-2026-12-01-120000-000Z.dump"), "x").unwrap();
    std::fs::write(dir.join("notes.txt"), "x").unwrap();
    prune(&dir, 7).unwrap();
    let mut left: Vec<String> = list(&dir).into_iter().map(|b| b.name).collect();
    left.sort();
    assert_eq!(left.len(), 8, "{left:?}");
    assert_eq!(left[0], "before-restore-2026-12-01-120000-000Z.dump");
    assert_eq!(left[1], "core-2026-12-13-030000-000Z.dump");
    assert!(
        dir.join("notes.txt").exists(),
        "other files are not touched"
    );
    std::fs::remove_dir_all(&dir).unwrap();
}
