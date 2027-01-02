//! A machine's presence as Core stores it: online on `hello` (with what it reported), offline
//! when its link ends, and its slots and missing agents, set over the link.

use ainkrad_protocol::api::{AGENT_CHECKING, AgentInfo, MachineUpdate};
use ainkrad_protocol::link::{Down, Up};
use laravel::db;
use laravel::model::update;

use super::{Hub, NoReply};
use crate::event_log;
use crate::http::errors::problem;
use crate::models::Device;

/// Asks the linked machine to run `slots` sessions at once. It says hello again with the count
/// before it answers, so the machine comes back as stored from that hello.
pub async fn set_slots(device: Device, slots: u32) -> laravel::Result<Device> {
    let hub = laravel::resolve::<Hub>().await?;
    let reply = hub
        .request(&device.id, |req| Down::RunnerSlots { req, slots })
        .await
        .map_err(|why| match why {
            NoReply::Offline => problem(503, "That machine isn't connected."),
            NoReply::Timeout => problem(504, "The machine didn't answer in time. Try again."),
        })?;
    if !reply.ok {
        tracing::warn!(runner = %device.id, error = ?reply.error, "the machine couldn't change its slots");
        return Err(problem(409, "The machine couldn't save its slots."));
    }
    Device::find(&device.id)
        .await?
        .ok_or_else(|| problem(404, "Machine not found."))
}

/// Asks the linked machine to install a missing agent. It says hello with the agent `installing`
/// before it answers, so the machine comes back as stored from that hello; the install goes on in
/// the background and ends with another hello.
pub async fn install_agent(device: Device, agent: String) -> laravel::Result<Device> {
    let hub = laravel::resolve::<Hub>().await?;
    let reply = hub
        .request(&device.id, |req| Down::AgentInstall { req, agent })
        .await
        .map_err(|why| match why {
            NoReply::Offline => problem(503, "That machine isn't connected."),
            NoReply::Timeout => problem(504, "The machine didn't answer in time. Try again."),
        })?;
    if !reply.ok {
        return Err(problem(
            409,
            "That agent isn't missing on this machine, or it is being installed already.",
        ));
    }
    Device::find(&device.id)
        .await?
        .ok_or_else(|| problem(404, "Machine not found."))
}

/// The agents a hello reports, each still being checked replaced by what Core knew of it: a restarted
/// machine links before its checks, and "Checking…" must not read as an agent that stopped working
/// (no new AI Sessions, a "stopped working" alert).
fn keep_while_checking(device: &Device, mut agents: Vec<AgentInfo>) -> Vec<AgentInfo> {
    let known: Vec<AgentInfo> = device
        .agents
        .clone()
        .and_then(|value| serde_json::from_value(value).ok())
        .unwrap_or_default();
    for agent in &mut agents {
        if agent.error.as_deref() != Some(AGENT_CHECKING) {
            continue;
        }
        if let Some(old) = known.iter().find(|old| old.id == agent.id) {
            *agent = old.clone();
        }
    }
    agents
}

/// Stores what the machine reported and records `runner.online`.
pub(super) async fn online(device: &mut Device, hello: Up) -> laravel::Result<()> {
    let Up::Hello {
        version,
        platform,
        agents,
        slots,
        memory_mb,
        tools,
        renews_github,
        api,
        update,
        ..
    } = hello
    else {
        unreachable!("first_frame returns only hello");
    };
    let agents = serde_json::to_value(keep_while_checking(device, agents)).ok();
    db::transaction(async |_| {
        // Revoked between the upgrade and hello: its link must not come up.
        let live =
            Device::first_where(Device::id.eq(&device.id) & Device::revoked_at.is_null()).await?;
        if live.is_none() {
            return Err(laravel::Error::msg(
                "the machine was revoked before it said hello",
            ));
        }
        // What the machine says it is on now: an update a restart ended is gone.
        let update_state = update.and_then(|update| serde_json::to_value(update).ok());
        update!(device {
            version: Some(version),
            api: api.and_then(|n| i32::try_from(n).ok()),
            update_state,
            platform,
            agents,
            slots: slots.and_then(|n| i32::try_from(n).ok()),
            memory_mb: memory_mb.and_then(|n| i32::try_from(n).ok()),
            tools: tools.and_then(|tools| serde_json::to_value(tools).ok()),
            renews_github,
            last_seen_at: Some(seen_now())
        })
        .await?;
        event_log::append("runner.online", &device.id, device.to_runner(true)).await?;
        Ok(())
    })
    .await
}

/// Keeps a machine's memory from its heartbeat. The figure is stored when it moved by a gigabyte;
/// clients hear of it (`runner.online`, the machine as it is now) only when it turns short of
/// memory or has enough again, so a heartbeat every 20 seconds doesn't fill the event log.
pub(super) async fn memory(runner: &str, free_mb: u64, low: bool) -> laravel::Result<()> {
    db::transaction(async |_| {
        let Some(mut device) = locked_live(runner).await? else {
            return Ok(());
        };
        let free = i32::try_from(free_mb).unwrap_or(i32::MAX);
        let turned = device.low_memory.unwrap_or(false) != low;
        let moved = (device.free_memory_mb).is_none_or(|was| (was - free).abs() >= 1024);
        if !turned && !moved {
            return Ok(());
        }
        update!(device {
            free_memory_mb: Some(free),
            low_memory: Some(low)
        })
        .await?;
        if turned {
            event_log::append("runner.online", &device.id, device.to_runner(true)).await?;
        }
        Ok(())
    })
    .await
}

/// The machine as stored now, unless it was revoked. Its row is locked until the transaction
/// ends, so a revoke committing meanwhile is seen here. Call inside a transaction.
async fn locked_live(id: &str) -> laravel::Result<Option<Device>> {
    let live: Option<String> = db::table("devices")
        .filter(db::col("id").eq(id) & db::col("revoked_at").is_null())
        .lock_for_update()
        .value("id")
        .await?;
    match live {
        Some(id) => Device::find(&id).await,
        None => Ok(None),
    }
}

/// Records when Core last heard from the machine, and `runner.offline`. A revoked machine says nothing: its
/// `device.revoked` already took it off every list, and a late `runner.offline` would put it back. The event carries
/// the row as it is now (a rename while linked).
pub async fn offline(device: Device) -> laravel::Result<()> {
    db::transaction(async |_| {
        let Some(mut device) = locked_live(&device.id).await? else {
            return Ok(());
        };
        update!(device {
            last_seen_at: Some(seen_now())
        })
        .await?;
        event_log::append("runner.offline", &device.id, device.to_runner(false)).await?;
        Ok(())
    })
    .await
}

/// Stores how the machine's update is going, and says so with `runner.online`.
pub async fn update_state(runner: &str, update: MachineUpdate) -> laravel::Result<()> {
    let Some(mut device) = Device::find(runner).await? else {
        return Ok(());
    };
    update!(device {
        update_state: serde_json::to_value(update).ok()
    })
    .await?;
    event_log::append("runner.online", &device.id, device.to_runner(true)).await?;
    Ok(())
}

/// Now, to the microsecond Postgres keeps: an event built from this device and a later one read back from the
/// database then carry the same `last_seen_at`, and the app, which keeps the newer copy by that time, takes both.
fn seen_now() -> laravel::time::Timestamp {
    let now = laravel::now().timestamp();
    laravel::time::Timestamp::from_microsecond(now.as_microsecond()).unwrap_or(now)
}
