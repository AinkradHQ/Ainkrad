//! Core's own commands (E2-7).
#![allow(clippy::unwrap_used)]

use laravel::testing::prelude::*;

fn with_backups() -> Application {
    let dir = std::path::Path::new(env!("CARGO_TARGET_TMPDIR"))
        .join(format!("console-backups-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    app::testing::configure()
        .with_env("BACKUP_PATH", dir.to_str().unwrap())
        .create()
}

#[laravel::test(app = with_backups)]
async fn backup_runs_pg_dump_into_the_backups_folder(app: Application) {
    let dir = app::backups::Backups::from_config().dir;
    app.command("backup")
        .await
        .assert_successful()
        .assert_error_output_contains("Backed up to");
    let listed = app::backups::list(&dir);
    assert_eq!(listed.len(), 1);
    app.command("backups")
        .await
        .assert_successful()
        .assert_output_contains(&listed[0].name);
    std::fs::remove_dir_all(&dir).unwrap();
}
