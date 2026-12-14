use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::http::errors::problem;
use crate::hub::{self, Hub};
use crate::models::{Device, Kind};

/// `GET /api/runners`: every machine that isn't revoked, oldest first, and whether it is linked.
pub async fn index() -> laravel::Result<Json<Vec<api::Runner>>> {
    let hub = laravel::resolve::<Hub>().await?;
    let runners = Device::query()
        .filter(Device::kind.eq(Kind::Runner) & Device::revoked_at.is_null())
        .oldest(Device::created_at)
        .get()
        .await?;
    Ok(Json(
        runners
            .iter()
            .map(|runner| runner.to_runner(hub.online(&runner.id)))
            .collect(),
    ))
}

#[laravel::input]
#[validate(authenticated)]
pub struct Slots {
    #[validate(required, min_value(1), max_value(16))]
    slots: u32,
}

/// `PATCH /api/runners/{device}`: how many sessions the machine runs at once.
pub async fn update(
    device: Device,
    Valid(input): Valid<Slots>,
) -> laravel::Result<Json<api::Runner>> {
    if device.kind != Kind::Runner || device.revoked_at.is_some() {
        return Err(problem(404, "Machine not found."));
    }
    let runner = hub::set_slots(device, input.slots).await?;
    Ok(Json(runner.to_runner(true)))
}
