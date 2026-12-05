use ainkrad_protocol::api;
use laravel::model::update;
use laravel::prelude::*;

use crate::http::errors::problem;
use crate::models::Device;

/// `GET /api/devices`: every device that isn't revoked, oldest first.
pub async fn index() -> laravel::Result<Json<Vec<api::Device>>> {
    let devices = Device::query()
        .filter(Device::revoked_at.is_null())
        .oldest(Device::created_at)
        .get()
        .await?;
    Ok(Json(devices.iter().map(Device::to_api).collect()))
}

#[laravel::input]
#[validate(authenticated)]
pub struct Rename {
    #[validate(required, max_length(100))]
    name: String,
}

/// `PATCH /api/devices/{device}`.
pub async fn update(
    device: Device,
    Valid(input): Valid<Rename>,
) -> laravel::Result<Json<api::Device>> {
    let mut device = live(device)?;
    update!(device { name: input.name }).await?;
    Ok(Json(device.to_api()))
}

/// `DELETE /api/devices/{device}`: revokes its token. The row stays, so history keeps its name.
pub async fn destroy(device: Device) -> laravel::Result<StatusCode> {
    let mut device = live(device)?;
    update!(device {
        revoked_at: laravel::now().timestamp()
    })
    .await?;
    Ok(StatusCode::NO_CONTENT)
}

/// A revoked device is gone, as far as the API is concerned.
fn live(device: Device) -> laravel::Result<Device> {
    match device.revoked_at {
        None => Ok(device),
        Some(_) => Err(problem(404, "Device not found.")),
    }
}
