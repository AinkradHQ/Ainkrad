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
            (
                "PG_DUMP",
                concat!(env!("CARGO_MANIFEST_DIR"), "/tests/support/fake_pg_dump.sh"),
            ),
        ])
        .refresh_database()
}
