use laravel::Application;
use laravel::foundation::ApplicationBuilder;

use crate::{http, routes};

laravel::db::migrations!(fn migrations = "database/migrations");

/// Core's application: migrations, the API routes and the machine join script. No web routes, no
/// frontend.
pub fn configure() -> ApplicationBuilder {
    Application::configure()
        .with_migrations(migrations())
        .with_schema(laravel::db::schema!("database/schema"))
        .with_errors(|errors, _| {
            errors.respond(http::errors::envelope);
        })
        .booted(async |_| {
            crate::discovery::announce();
            Ok(())
        })
        .with_routing(|routing, _| {
            routing
                .api(routes::api::routes)
                .routes(routes::join::routes)
                .health("/up");
        })
}

/// Build the application.
pub fn create() -> Application {
    configure().create()
}
