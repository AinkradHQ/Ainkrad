use ainkrad_protocol::api;
use laravel::prelude::*;
use serde::Deserialize;

use crate::http::errors::problem;
use crate::hub::{self, Hub};
use crate::machine_here;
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

/// `GET /api/runners/here`: whether the server Core runs on can join as a machine.
pub async fn here() -> laravel::Result<Json<api::RunnerHere>> {
    Ok(Json(api::RunnerHere {
        available: machine_here::file().is_some(),
    }))
}

/// `POST /api/runners/here`: join the server Core runs on as a machine.
pub async fn join_here(
    Authenticated(device): Authenticated<Device>,
) -> laravel::Result<(StatusCode, Json<api::RunnerHere>)> {
    if !machine_here::request(device.id).await? {
        return Err(problem(
            409,
            "This Core's server can't run AI Sessions. Install Core with ainkrad core install.",
        ));
    }
    Ok((
        StatusCode::ACCEPTED,
        Json(api::RunnerHere { available: true }),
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
    let runner = hub::set_slots(machine(device)?, input.slots).await?;
    Ok(Json(runner.to_runner(true)))
}

#[derive(Deserialize)]
pub struct AgentParams {
    agent: String,
}

/// `POST /api/runners/{device}/agents/{agent}/install`: install an agent the machine is missing.
pub async fn install_agent(
    device: Device,
    Params(params): Params<AgentParams>,
) -> laravel::Result<(StatusCode, Json<api::Runner>)> {
    let runner = hub::install_agent(machine(device)?, params.agent).await?;
    Ok((StatusCode::ACCEPTED, Json(runner.to_runner(true))))
}

#[laravel::input]
#[validate(authenticated)]
pub struct UpdateMachine {
    #[serde(default)]
    now: bool,
}

/// `POST /api/runners/{device}/update`: update the machine to Core's version; with `now`,
/// without waiting for its AI Sessions.
pub async fn update_machine(
    device: Device,
    Valid(input): Valid<UpdateMachine>,
) -> laravel::Result<(StatusCode, Json<api::Runner>)> {
    let device = machine(device)?;
    crate::machine_update::ask(&device, input.now).await?;
    let device = Device::find(&device.id)
        .await?
        .ok_or_else(|| problem(404, "Machine not found."))?;
    Ok((StatusCode::ACCEPTED, Json(device.to_runner(true))))
}

/// The device as a machine: another kind, or a revoked one, isn't found.
fn machine(device: Device) -> laravel::Result<Device> {
    if device.kind != Kind::Runner || device.revoked_at.is_some() {
        return Err(problem(404, "Machine not found."));
    }
    Ok(device)
}
