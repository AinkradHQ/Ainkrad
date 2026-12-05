use ainkrad_protocol::api::Health;
use laravel::config::Section;
use laravel::prelude::*;

use crate::config::core::Core;

/// `GET /api/health`: open to anyone, so apps can check a URL before pairing.
pub async fn show(core: Section<Core>) -> Json<Health> {
    Json(Health {
        ok: true,
        api: ainkrad_protocol::API,
        version: env!("CARGO_PKG_VERSION").to_owned(),
        name: core.name.clone(),
    })
}
