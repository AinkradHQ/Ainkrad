//! Core's own commands (E2-7).
#![allow(clippy::unwrap_used)]

use laravel::testing::prelude::*;

#[laravel::test]
async fn backup_runs_pg_dump_in_custom_format_on_cores_database(app: Application) {
    let dir = std::env::temp_dir().join(format!("ainkrad-backup-{}", std::process::id()));
    let path = dir.join("nested/core.dump");
    app.command_args(["backup", path.to_str().unwrap()])
        .await
        .assert_successful()
        .assert_error_output_contains("Backed up to");
    // The fake pg_dump wrote its arguments where the dump goes.
    let args = std::fs::read_to_string(&path).unwrap();
    assert!(args.contains("--format=custom"), "{args}");
    assert!(args.contains("--dbname=postgres://"), "{args}");
    let mode =
        std::os::unix::fs::PermissionsExt::mode(&std::fs::metadata(&path).unwrap().permissions());
    assert_eq!(mode & 0o777, 0o600);
    std::fs::remove_dir_all(&dir).unwrap();
}
