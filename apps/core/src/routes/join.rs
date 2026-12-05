use laravel::prelude::*;

use crate::http::handlers::join;

/// The one-line machine join, outside `/api` so the line stays short.
pub fn routes(route: &mut Router) {
    route.get("/j/{code}", join::show);
}
