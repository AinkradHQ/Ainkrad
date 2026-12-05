use ainkrad_protocol::api;
use laravel::auth::Authenticated;
use laravel::config::Section;
use laravel::prelude::*;

use crate::config::core::Core;
use crate::models::Device;

/// `GET /api/me`: the device whose token was sent, and which Core answered.
pub async fn show(
    Authenticated(device): Authenticated<Device>,
    core: Section<Core>,
) -> Json<api::Me> {
    Json(api::Me {
        device: device.to_api(),
        core: api::CoreInfo {
            name: core.name.clone(),
            version: env!("CARGO_PKG_VERSION").to_owned(),
            api: ainkrad_protocol::API,
        },
    })
}
