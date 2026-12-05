use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::hub::Hub;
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
