use std::sync::OnceLock;

use ainkrad_protocol::api::Health;
use laravel::config::Section;
use laravel::prelude::*;

use crate::config::core::Core;

/// The commit this binary was built from. `main` sets it: compiled in there, a new commit doesn't
/// rebuild this library and every test on it.
pub static COMMIT: OnceLock<&'static str> = OnceLock::new();

/// `GET /api/health`: open to anyone, so apps can check a URL before pairing.
pub async fn show(core: Section<Core>) -> Json<Health> {
    Json(Health {
        ok: true,
        api: ainkrad_protocol::API,
        version: env!("CARGO_PKG_VERSION").to_owned(),
        commit: COMMIT.get().map(ToString::to_string),
        name: core.name.clone(),
    })
}
