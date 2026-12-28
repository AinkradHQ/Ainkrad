#![allow(clippy::unwrap_used)]

use std::path::PathBuf;

use laravel::time::Timestamp;

use super::{Backups, due, list, prune_daily, prune_manual, remove, said, split_url};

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
    assert!(
        due(now, 3, None, Some(at("2026-12-20T05:00:00Z"))),
        "a try 'from the future' (the clock went back) doesn't hold the backup off"
    );
}

#[test]
fn the_password_leaves_the_url() {
    let split = |url: &str| split_url(url).unwrap();
    assert_eq!(
        split("postgres://app:s%40cret:x@db.local:5432/ainkrad?sslmode=require"),
        (
            "postgres://app@db.local:5432/ainkrad?sslmode=require".to_owned(),
            Some("s@cret:x".to_owned())
        )
    );
    assert_eq!(
        split(
            "postgres://app@db.local/ainkrad?sslmode=require&password=p%26w&application_name=core"
        ),
        (
            "postgres://app@db.local/ainkrad?sslmode=require&application_name=core".to_owned(),
            Some("p&w".to_owned())
        )
    );
    assert_eq!(
        split("postgres://postgres@127.0.0.1/ainkrad"),
        ("postgres://postgres@127.0.0.1/ainkrad".to_owned(), None)
    );
    assert_eq!(
        split("postgres:///ainkrad?host=/var/run/postgresql"),
        (
            "postgres:///ainkrad?host=/var/run/postgresql".to_owned(),
            None
        )
    );
    let refused = split_url("postgres://app@db/ainkrad?sslkey=k&sslpassword=hush").unwrap_err();
    assert!(
        refused.contains("sslpassword") && !refused.contains("hush"),
        "{refused}"
    );
}

#[test]
fn debug_never_shows_the_password() {
    let backups = Backups {
        dir: "/srv/backups".into(),
        keep: 7,
        hour: 3,
        pg_dump: "pg_dump".into(),
        pg_restore: "pg_restore".into(),
        url: Some("postgres://app:hunter2@db/ainkrad?password=other".into()),
    };
    let shown = format!("{backups:?}");
    assert!(
        !shown.contains("hunter2") && !shown.contains("other"),
        "{shown}"
    );
    assert!(
        shown.contains("postgres://app@db/ainkrad (password hidden)"),
        "{shown}"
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

fn names(dir: &std::path::Path) -> Vec<String> {
    let mut left: Vec<String> = list(dir).into_iter().map(|b| b.name).collect();
    left.sort();
    left
}

#[test]
fn dailies_keep_the_newest_of_each_day_for_keep_days_and_safety_copies_stay() {
    let dir = folder("days");
    for day in 10..20 {
        for time in ["030000-000", "141500-000"] {
            std::fs::write(dir.join(format!("core-2026-12-{day}-{time}Z.dump")), "x").unwrap();
        }
    }
    // The name format before milliseconds: still a daily of its day.
    std::fs::write(dir.join("core-2026-12-09-081055.dump"), "x").unwrap();
    std::fs::write(dir.join("before-restore-2026-12-01-120000-000Z.dump"), "x").unwrap();
    std::fs::write(dir.join("notes.txt"), "x").unwrap();
    prune_daily(&dir, 7).unwrap();
    let left = names(&dir);
    let mut want = vec!["before-restore-2026-12-01-120000-000Z.dump".to_owned()];
    want.extend((13..20).map(|day| format!("core-2026-12-{day}-141500-000Z.dump")));
    assert_eq!(left, want);
    assert!(
        dir.join("notes.txt").exists(),
        "other files are not touched"
    );
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn on_demand_backups_are_pruned_apart_from_the_dailies() {
    let dir = folder("manual");
    for day in 14..20 {
        std::fs::write(
            dir.join(format!("core-2026-12-{day}-030000-000Z.dump")),
            "x",
        )
        .unwrap();
    }
    for second in 0..6 {
        std::fs::write(
            dir.join(format!("manual-2026-12-20-14150{second}-000Z.dump")),
            "x",
        )
        .unwrap();
    }
    prune_manual(&dir, 3).unwrap();
    prune_daily(&dir, 7).unwrap();
    let left = names(&dir);
    assert_eq!(
        left.iter().filter(|n| n.starts_with("core-")).count(),
        6,
        "{left:?}"
    );
    assert_eq!(
        left.iter()
            .filter(|n| n.starts_with("manual-"))
            .collect::<Vec<_>>(),
        [
            "manual-2026-12-20-141503-000Z.dump",
            "manual-2026-12-20-141504-000Z.dump",
            "manual-2026-12-20-141505-000Z.dump"
        ]
    );
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn a_backup_already_gone_is_not_an_error() {
    let dir = folder("gone");
    remove(&dir.join("core-2026-12-01-030000-000Z.dump")).unwrap();
    std::fs::remove_dir_all(&dir).unwrap();
}
