//! Core's database backups (M3 E4-3): the API, retention, failures and the atomic write, and the
//! restore's safety rules. pg_dump, pg_restore and psql are small scripts here; the real round
//! trip (a note backed up, changed and restored) is in `ak e2e`.
#![allow(clippy::unwrap_used)]

use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};

use app::backups::{self, Backups, Kind, Restore};
use laravel::config::database::ConnectionConfig;
use laravel::db::sqlx::AssertSqlSafe;
use laravel::db::{self, DatabaseManager};
use laravel::testing::prelude::*;

#[path = "support/terminals.rs"]
mod terminals;
use terminals::paired;

static NEXT: AtomicUsize = AtomicUsize::new(0);

fn scratch(what: &str) -> PathBuf {
    let n = NEXT.fetch_add(1, Ordering::Relaxed);
    // Cargo's scratch folder for these tests, inside the build folder: nothing piles up in /tmp.
    let dir =
        Path::new(env!("CARGO_TARGET_TMPDIR")).join(format!("{what}-{}-{n}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    dir
}

/// The test app with a backups folder of its own.
fn with_backups() -> Application {
    app::testing::configure()
        .with_env("BACKUP_PATH", scratch("backups").to_str().unwrap())
        .create()
}

/// A shell script standing in for a tool.
fn tool(dir: &Path, name: &str, body: &str) -> String {
    std::fs::create_dir_all(dir).unwrap();
    let path = dir.join(name);
    std::fs::write(&path, format!("#!/bin/sh\n{body}\n")).unwrap();
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
    path.to_str().unwrap().to_owned()
}

/// A pg_dump writing `text` where the dump goes, then exiting with `code`.
fn pg_dump(dir: &Path, text: &str, code: u8) -> String {
    let body = format!(
        "prev=''; for a in \"$@\"; do [ \"$prev\" = --file ] && out=\"$a\"; prev=\"$a\"; done\nprintf '{text}' > \"$out\"\nexit {code}"
    );
    tool(dir, &format!("pg_dump-{code}-{}", text.len()), &body)
}

fn names(dir: &Path) -> Vec<String> {
    let mut all: Vec<String> = std::fs::read_dir(dir)
        .map(|entries| {
            entries
                .flatten()
                .map(|e| e.file_name().to_string_lossy().into_owned())
                .collect()
        })
        .unwrap_or_default();
    all.sort();
    all
}

fn mode(path: &Path) -> u32 {
    std::fs::metadata(path).unwrap().permissions().mode() & 0o777
}

#[laravel::test(app = with_backups)]
async fn the_api_is_for_app_tokens_only(app: Application) {
    let (machine, _) = paired(&app, app::models::Kind::Runner).await;
    app.get("/api/core/backups").await.assert_unauthorized();
    app.get("/api/core/backups")
        .token(&machine)
        .await
        .assert_unauthorized();
    app.post("/api/core/backups")
        .token(&machine)
        .await
        .assert_unauthorized();
    assert!(names(&Backups::from_config().dir).is_empty(), "nothing ran");
}

#[laravel::test(app = with_backups)]
async fn back_up_now_writes_a_private_backup_and_lists_it(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let dir = Backups::from_config().dir;
    let made = app.post("/api/core/backups").token(&token).await;
    made.assert_created();
    let name = made.json()["name"].as_str().unwrap().to_owned();
    assert!(
        name.starts_with("manual-") && name.ends_with("Z.dump"),
        "{name}"
    );
    // The script pg_dump wrote its arguments: custom format, Core's own database.
    let args = std::fs::read_to_string(dir.join(&name)).unwrap();
    assert!(args.contains("--format=custom"), "{args}");
    let url = backups::database_url().unwrap();
    assert!(
        args.lines().any(|line| line == format!("--dbname={url}")),
        "{args}"
    );
    assert_eq!(mode(&dir), 0o700);
    assert_eq!(mode(&dir.join(&name)), 0o600);
    assert_eq!(names(&dir), ["last-run.json".to_owned(), name.clone()]);

    let listed = app.get("/api/core/backups").token(&token).await;
    listed.assert_ok().assert_json(json!({
        "folder": dir.display().to_string(), "keep": 7, "manual_keep": 3, "hour": 99,
        "backups": [{ "name": name }],
        "last": { "ok": true, "backup": { "name": name } },
    }));
    assert!(listed.json()["last"].get("error").is_none());
}

#[laravel::test(app = with_backups)]
async fn a_failed_dump_keeps_every_backup_and_retention_waits_for_a_success(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let mut backups = Backups::from_config();
    let dir = backups.dir.clone();
    let tools = scratch("tools");
    std::fs::create_dir_all(&dir).unwrap();
    let old: Vec<String> = (10..18)
        .map(|day| format!("core-2026-11-{day}-030000-000Z.dump"))
        .collect();
    for name in &old {
        std::fs::write(dir.join(name), "old").unwrap();
    }

    // pg_dump writes half a dump, then fails: nothing new looks like a backup, nothing is deleted.
    backups.pg_dump = pg_dump(&tools, "half", 1);
    let error = backups::run(&backups, Kind::Daily).await.unwrap_err();
    assert!(error.starts_with("pg_dump failed"), "{error}");
    assert_eq!(
        names(&dir),
        [old.clone(), vec!["last-run.json".to_owned()]].concat()
    );
    let listed = app.get("/api/core/backups").token(&token).await.json();
    assert_eq!(listed["last"]["ok"], false);
    assert!(
        listed["last"]["error"]
            .as_str()
            .unwrap()
            .starts_with("pg_dump failed")
    );
    assert_eq!(listed["backups"].as_array().unwrap().len(), 8);

    // Exit 0 but an empty file is no backup either; a missing pg_dump says so.
    backups.pg_dump = pg_dump(&tools, "", 0);
    assert_eq!(
        backups::run(&backups, Kind::Daily).await.unwrap_err(),
        "pg_dump wrote nothing."
    );
    backups.pg_dump = tools.join("nowhere").to_str().unwrap().to_owned();
    let error = backups::run(&backups, Kind::Daily).await.unwrap_err();
    assert!(error.contains("isn't installed on the Core box"), "{error}");
    assert_eq!(names(&dir).len(), 9, "{:?}", names(&dir));

    // pg_dump succeeds, but the dump doesn't read back: a failed run, and nothing is deleted.
    backups.pg_dump = pg_dump(&tools, "dump", 0);
    let pg_restore = backups.pg_restore.clone();
    backups.pg_restore = tool(
        &tools,
        "pg_restore-bad",
        "echo 'pg_restore: error: could not read from input file: end of file' >&2\nexit 1",
    );
    let error = backups::run(&backups, Kind::Daily).await.unwrap_err();
    assert_eq!(
        error,
        "the new dump doesn't read back: pg_restore: error: could not read from input file: end of file."
    );
    assert_eq!(names(&dir).len(), 9, "{:?}", names(&dir));
    let listed = app.get("/api/core/backups").token(&token).await.json();
    assert_eq!(listed["last"]["ok"], false);
    backups.pg_restore = pg_restore;

    // A success: the new one is in, then the oldest days past 7 go.
    backups.pg_dump = pg_dump(&tools, "dump", 0);
    let made = backups::run(&backups, Kind::Daily).await.unwrap();
    let left = names(&dir);
    assert_eq!(left.len(), 8, "7 backups and last-run.json: {left:?}");
    assert!(left.contains(&made.name));
    assert!(
        !left.contains(&old[0]) && !left.contains(&old[1]),
        "{left:?}"
    );
    assert!(left.contains(&old[2]), "{left:?}");
    assert_eq!(
        app.get("/api/core/backups").token(&token).await.json()["last"]["ok"],
        true
    );
    std::fs::remove_dir_all(&tools).unwrap();
}

#[laravel::test(app = with_backups)]
async fn back_up_now_never_pushes_a_daily_out(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let dir = Backups::from_config().dir;
    std::fs::create_dir_all(&dir).unwrap();
    let dailies: Vec<String> = (10..17)
        .map(|day| format!("core-2026-11-{day}-030000-000Z.dump"))
        .collect();
    for name in &dailies {
        std::fs::write(dir.join(name), "daily").unwrap();
    }
    for _ in 0..5 {
        app.post("/api/core/backups")
            .token(&token)
            .await
            .assert_created();
    }
    let left = names(&dir);
    assert!(dailies.iter().all(|daily| left.contains(daily)), "{left:?}");
    assert_eq!(
        left.iter().filter(|n| n.starts_with("manual-")).count(),
        3,
        "{left:?}"
    );
}

#[laravel::test(app = with_backups)]
async fn the_password_reaches_pg_dump_only_through_its_environment() {
    let mut backups = Backups::from_config();
    backups.url = Some("postgres://app:s3cret@127.0.0.1/ainkrad?password=other".to_owned());
    let made = backups::run(&backups, Kind::Manual).await.unwrap();
    let written = std::fs::read_to_string(backups.dir.join(&made.name)).unwrap();
    let (args, env): (Vec<&str>, Vec<&str>) = written
        .lines()
        .partition(|line| !line.starts_with("PGPASSWORD="));
    assert!(
        args.contains(&"--dbname=postgres://app@127.0.0.1/ainkrad"),
        "{written}"
    );
    assert!(
        !args
            .iter()
            .any(|arg| arg.contains("s3cret") || arg.contains("other")),
        "{written}"
    );
    assert_eq!(env, ["PGPASSWORD=s3cret"]);
}

#[laravel::test(app = with_backups)]
async fn a_folder_the_owner_made_keeps_its_permissions() {
    let backups = Backups::from_config();
    std::fs::create_dir_all(&backups.dir).unwrap();
    std::fs::set_permissions(&backups.dir, std::fs::Permissions::from_mode(0o750)).unwrap();
    backups::run(&backups, Kind::Manual).await.unwrap();
    assert_eq!(mode(&backups.dir), 0o750);
}

fn failing_pg_dump() -> Application {
    app::testing::configure()
        .with_env("BACKUP_PATH", scratch("backups").to_str().unwrap())
        .with_env("PG_DUMP", "/nonexistent/pg_dump")
        .create()
}

#[laravel::test(app = failing_pg_dump)]
async fn back_up_now_says_why_it_failed(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let failed = app.post("/api/core/backups").token(&token).await;
    failed.assert_status(500);
    let message = failed.json()["error"]["message"]
        .as_str()
        .unwrap()
        .to_owned();
    assert!(
        message.starts_with("Couldn't back up: /nonexistent/pg_dump isn't installed"),
        "{message}"
    );
    let listed = app.get("/api/core/backups").token(&token).await.json();
    assert_eq!(listed["backups"], json!([]));
    assert_eq!(listed["last"]["ok"], false);
}

/// A database of its own for a restore test, made and dropped outside the test's transaction.
struct Throwaway {
    server: String,
    name: String,
    url: String,
}

impl Throwaway {
    async fn new() -> Self {
        let url = backups::database_url().unwrap();
        let (base, _) = url.rsplit_once('/').unwrap();
        let name = format!(
            "ainkrad_restore_{}_{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        );
        let made = Self {
            server: format!("{base}/postgres"),
            url: format!("{base}/{name}"),
            name,
        };
        made.admin(&format!("CREATE DATABASE {}", made.name)).await;
        made
    }

    async fn admin(&self, sql: &str) {
        let database = laravel::resolve::<DatabaseManager>().await.unwrap();
        let server = database
            .connect(ConnectionConfig::new(&self.server))
            .unwrap();
        server
            .query(AssertSqlSafe(sql.to_owned()))
            .statement()
            .await
            .unwrap();
        server.close().await;
    }

    async fn drop(self) {
        self.admin(&format!("DROP DATABASE {} WITH (FORCE)", self.name))
            .await;
    }
}

/// A restore of the throwaway database with script tools; psql writes what it was fed to `psql.in`.
fn plan(target: &Throwaway, tools: &Path, pg_restore_code: u8) -> Restore {
    let mut backups = Backups::from_config();
    backups.url = Some(target.url.clone());
    // A dump the script pg_restore reads back.
    backups.pg_dump = pg_dump(tools, "BACKUP", 0);
    // `--list` lists a file's lines after BACKUP, so a test can put large objects in it.
    backups.pg_restore = tool(
        tools,
        "pg_restore",
        &format!(
            "[ \"$1\" = --list ] && {{ grep -q BACKUP \"$2\" || {{ echo 'pg_restore: error: input file does not appear to be a valid archive' >&2; exit 1; }}; grep -v BACKUP \"$2\"; exit 0; }}\necho 'CREATE TABLE notes (body text);'\nexit {pg_restore_code}"
        ),
    );
    Restore {
        backups,
        psql: tool(
            tools,
            "psql",
            &format!("cat > '{}/psql.in'", tools.display()),
        ),
        core: None,
    }
}

fn backup_file(tools: &Path) -> PathBuf {
    std::fs::create_dir_all(tools).unwrap();
    let file = tools.join("core-2026-12-01-030000-000Z.dump");
    std::fs::write(&file, "BACKUP").unwrap();
    file
}

#[laravel::test(app = with_backups)]
async fn restore_takes_the_safety_backup_then_loads_in_one_transaction() {
    let target = Throwaway::new().await;
    let tools = scratch("tools");
    let plan = plan(&target, &tools, 0);
    let safety = backups::restore(&plan, &backup_file(&tools)).await.unwrap();
    assert!(
        safety.name.starts_with("before-restore-"),
        "{}",
        safety.name
    );
    assert!(plan.backups.dir.join(&safety.name).is_file());
    let fed = std::fs::read_to_string(tools.join("psql.in")).unwrap();
    assert_eq!(
        fed,
        "SET client_min_messages = warning;\nBEGIN;\nDROP SCHEMA public CASCADE;\nCREATE SCHEMA public;\nCREATE TABLE notes (body text);\nCOMMIT;\n"
    );
    std::fs::remove_dir_all(&tools).unwrap();
    target.drop().await;
}

#[laravel::test(app = with_backups)]
async fn a_failing_pg_restore_never_commits() {
    let target = Throwaway::new().await;
    let tools = scratch("tools");
    let plan = plan(&target, &tools, 1);
    let error = backups::restore(&plan, &backup_file(&tools))
        .await
        .unwrap_err();
    assert!(
        error.starts_with(
            "The restore failed and the database was left as it was: pg_restore failed"
        ),
        "{error}"
    );
    assert!(
        error.contains(&plan.backups.dir.display().to_string()),
        "names the safety backup: {error}"
    );
    let fed = std::fs::read_to_string(tools.join("psql.in")).unwrap();
    assert!(
        fed.starts_with("SET client_min_messages = warning;\nBEGIN;\n") && !fed.contains("COMMIT"),
        "{fed}"
    );
    std::fs::remove_dir_all(&tools).unwrap();
    target.drop().await;
}

#[laravel::test(app = with_backups)]
async fn restore_refuses_while_the_database_is_in_use() {
    let target = Throwaway::new().await;
    let tools = scratch("tools");
    let plan = plan(&target, &tools, 0);
    // Core, still running: a connection of its own to the database.
    let database = laravel::resolve::<DatabaseManager>().await.unwrap();
    let core = database
        .connect(ConnectionConfig::new(&target.url))
        .unwrap();
    db::query!(core, "SELECT 1").statement().await.unwrap();

    let error = backups::restore(&plan, &backup_file(&tools))
        .await
        .unwrap_err();
    assert!(
        error.starts_with("Something is using Core's database (1 other connection)"),
        "{error}"
    );
    assert!(error.ends_with("Nothing was changed."), "{error}");
    assert!(
        names(&plan.backups.dir).is_empty(),
        "no safety backup either"
    );
    assert!(!tools.join("psql.in").exists(), "psql never ran");
    drop(core);
    std::fs::remove_dir_all(&tools).unwrap();
    target.drop().await;
}

#[laravel::test(app = with_backups)]
async fn restore_refuses_while_core_answers() {
    let target = Throwaway::new().await;
    let tools = scratch("tools");
    let mut plan = plan(&target, &tools, 0);
    let serving = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    plan.core = Some(serving.local_addr().unwrap());
    let error = backups::restore(&plan, &backup_file(&tools))
        .await
        .unwrap_err();
    assert!(
        error.starts_with("Core is running: it answers on 127.0.0.1:"),
        "{error}"
    );
    assert!(names(&plan.backups.dir).is_empty() && !tools.join("psql.in").exists());
    std::fs::remove_dir_all(&tools).unwrap();
    target.drop().await;
}

#[laravel::test(app = with_backups)]
async fn nothing_is_restored_without_a_readable_backup_or_a_safety_backup() {
    let target = Throwaway::new().await;
    let tools = scratch("tools");
    let mut plan = plan(&target, &tools, 0);
    let junk = tools.join("junk.dump");
    std::fs::write(&junk, "not a dump").unwrap();
    let error = backups::restore(&plan, &junk).await.unwrap_err();
    assert!(
        error.contains("isn't a backup pg_restore can read"),
        "{error}"
    );
    let error = backups::restore(&plan, &tools.join("missing.dump"))
        .await
        .unwrap_err();
    assert!(error.starts_with("There is no backup at"), "{error}");

    plan.backups.pg_dump = pg_dump(&tools, "half", 1);
    let error = backups::restore(&plan, &backup_file(&tools))
        .await
        .unwrap_err();
    assert!(
        error.starts_with("Nothing was changed: the safety backup failed: pg_dump failed"),
        "{error}"
    );
    assert!(!tools.join("psql.in").exists(), "psql never ran");
    assert!(
        names(&plan.backups.dir).is_empty(),
        "{:?}",
        names(&plan.backups.dir)
    );
    std::fs::remove_dir_all(&tools).unwrap();
    target.drop().await;
}

#[laravel::test(app = with_backups)]
async fn a_backup_with_large_objects_is_refused() {
    let target = Throwaway::new().await;
    let tools = scratch("tools");
    let plan = plan(&target, &tools, 0);
    let file = backup_file(&tools);
    std::fs::write(
        &file,
        "BACKUP\n;\n; Archive created at 2026-12-01\n3345; 2613 16385 LARGE OBJECT - 16385 postgres\n",
    )
    .unwrap();
    let error = backups::restore(&plan, &file).await.unwrap_err();
    assert!(
        error.ends_with(
            "has large objects, which can't be restored in one transaction. Nothing was changed."
        ),
        "{error}"
    );
    std::fs::write(&file, "BACKUP\n3346; 2614 16386 BLOB - 16386 postgres\n").unwrap();
    assert!(
        backups::restore(&plan, &file)
            .await
            .unwrap_err()
            .contains("has large objects")
    );
    assert!(names(&plan.backups.dir).is_empty(), "no safety backup");
    assert!(!tools.join("psql.in").exists(), "psql never ran");
    std::fs::remove_dir_all(&tools).unwrap();
    target.drop().await;
}

#[laravel::test(app = with_backups)]
async fn restore_asks_for_a_typed_confirmation(app: Application) {
    let tools = scratch("tools");
    let file = backup_file(&tools);
    // Without a terminal the answer is empty: nothing happens.
    app.command_args(["restore", file.to_str().unwrap()])
        .await
        .assert_exit_code(1)
        .assert_error_output_contains("Nothing was changed. Type restore, or pass --yes");
    app.command_args(["restore", file.to_str().unwrap()])
        .expects_question("Type restore to go on", "yes")
        .await
        .assert_exit_code(1)
        .assert_error_output_contains("Nothing was changed. Type restore, or pass --yes");
    assert!(
        names(&Backups::from_config().dir).is_empty(),
        "no safety backup was made"
    );
    std::fs::remove_dir_all(&tools).unwrap();
}
