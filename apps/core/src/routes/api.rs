use laravel::auth::Authenticate;
use laravel::http::middleware::Throttle;
use laravel::prelude::*;

use crate::http::guards::{AnyTokens, AppTokens};
use crate::http::handlers::{devices, events, health, me, pair};

/// Every API route, under `/api` (contracts/openapi.yaml).
pub fn routes(route: &mut Router) {
    route.get("/health", health::show);
    route
        .post("/pair/claim", pair::claim)
        .middleware(Throttle::per_minute(5).bucket("pair-claim"));

    route
        .middleware(Authenticate::via::<AnyTokens>())
        .group(|route| {
            route.get("/me", me::show);
        });

    route
        .middleware(Authenticate::via::<AppTokens>())
        .group(|route| {
            route.post("/pair/codes", pair::store);
            route.get("/devices", devices::index);
            route.patch("/devices/{device}", devices::update);
            route.delete("/devices/{device}", devices::destroy);
            route.get("/events", events::index);
            route.get("/events/stream", events::stream);
        });

    route.fallback(async || laravel::abort(404));
}
