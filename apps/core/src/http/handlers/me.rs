use ainkrad_protocol::api;
use laravel::auth::Authenticated;
use laravel::config::Section;
use laravel::prelude::*;

use crate::config::core::Core;
use crate::models::Device;
use crate::pairing;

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

/// `DELETE /api/me`: the device leaves. Its token stops working, and a machine's link closes.
pub async fn destroy(
    Authenticated(mut device): Authenticated<Device>,
) -> laravel::Result<StatusCode> {
    pairing::revoke(&mut device).await?;
    Ok(StatusCode::NO_CONTENT)
}
