use laravel::Application;
use laravel::foundation::ApplicationBuilder;

/// A fresh application for tests, reading `.env.testing` or `.env`.
pub fn create() -> Application {
    configure().create()
}

/// The test application: each test gets its own copy of the database.
pub fn configure() -> ApplicationBuilder {
    crate::configure()
        .for_testing(env!("CARGO_MANIFEST_DIR"))
        // The framework's own test fallbacks (memory cache, sync queue, …) cover the rest.
        .with_envs([
            ("CORE_NAME", "Test Core"),
            // No GitHub App, whatever a developer's `.env` sets; tests that mint name their own.
            ("GITHUB_APP_ID", ""),
            ("GITHUB_APP_PRIVATE_KEY_PATH", ""),
            // No daily backup from the tests' ticks; tests that back up name their own folder.
            ("BACKUP_HOUR", "99"),
            // No daily look for a release either; tests that look name their own address.
            ("UPDATES_URL", ""),
            // No model download: the stand-in that needs none (`brain::meaning`).
            ("BRAIN_MODEL", "words"),
            (
                "PG_RESTORE",
                concat!(
                    env!("CARGO_MANIFEST_DIR"),
                    "/tests/support/fake_pg_restore.sh"
                ),
            ),
            (
                "PSQL",
                concat!(env!("CARGO_MANIFEST_DIR"), "/tests/support/fake_psql.sh"),
            ),
            (
                "BACKUP_PATH",
                concat!(env!("CARGO_MANIFEST_DIR"), "/target/test-backups"),
            ),
            (
                "PG_DUMP",
                concat!(env!("CARGO_MANIFEST_DIR"), "/tests/support/fake_pg_dump.sh"),
            ),
        ])
        .refresh_database()
}
