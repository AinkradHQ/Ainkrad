use laravel::Application;
use laravel::foundation::ApplicationBuilder;

use crate::routes;

laravel::db::migrations!(fn migrations = "database/migrations");

/// Core's application: migrations and the API routes. API only: no web routes, no frontend.
pub fn configure() -> ApplicationBuilder {
    Application::configure()
        .with_migrations(migrations())
        .with_schema(laravel::db::schema!("database/schema"))
        .with_routing(|routing, _| {
            routing.api(routes::api::routes).health("/up");
        })
}

/// Build the application.
pub fn create() -> Application {
    configure().create()
}
