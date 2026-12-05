use laravel::prelude::*;

use crate::http::handlers::health;

/// Every API route, under `/api` (contracts/openapi.yaml).
pub fn routes(route: &mut Router) {
    route.get("/health", health::show);

    route.fallback(async || laravel::abort(404));
}
