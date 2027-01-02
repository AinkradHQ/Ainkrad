use laravel::Application;
use laravel::foundation::ApplicationBuilder;
use laravel::http::middleware::{ConvertEmptyStringsToNull, TrimStrings};

use crate::{http, routes};

laravel::db::migrations!(fn migrations = "database/migrations");

/// Core's application: migrations, the API routes and the machine join script. No web routes, no
/// frontend.
pub fn configure() -> ApplicationBuilder {
    Application::configure()
        .with_migrations(migrations())
        .with_schema(laravel::db::schema!("database/schema"))
        // App-wide: a top-level `body` field (a Lore note's) is kept exactly as sent, never
        // trimmed, and "" stays "". A memory's `body` is the only other one: `memories::add` makes
        // it one line itself.
        .with_middleware(|middleware, _| {
            middleware.replace(TrimStrings::except(["body"]));
            middleware.replace(ConvertEmptyStringsToNull::except(["body"]));
        })
        .with_errors(|errors, _| {
            errors.respond(http::errors::envelope);
        })
        .with_routing(|routing, _| {
            routing
                .api(routes::api::routes)
                .routes(routes::join::routes)
                .health("/up");
        })
}

/// The application as `serve` runs it: with Core's own periodic work ([`background`]), every
/// `every` (a minute; tests shorten it).
pub fn serving(builder: ApplicationBuilder, every: std::time::Duration) -> ApplicationBuilder {
    builder.booted(async move |_| {
        crate::github::check_key().await;
        crate::background::start(every);
        Ok(())
    })
}

/// Build the application.
pub fn create() -> Application {
    configure().create()
}
