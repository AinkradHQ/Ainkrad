//! Each machine's daily clean of old workspaces. Core starts it, so it can lend the GitHub tokens
//! a private repo's origin needs; it is due once a day per machine, across links and restarts.

use std::time::Duration;

use ainkrad_protocol::link::Down;
use laravel::model::update;

use crate::models::Device;

/// How long after it links a machine is first checked for a clean that is due: not while it is
/// busy reconnecting.
pub const FIRST_CHECK: Duration = Duration::from_secs(300);
/// How often a linked machine is checked after that.
pub const CHECK_EVERY: Duration = Duration::from_secs(3600);
/// How long after one clean the next is due.
const DUE_AFTER_SECONDS: i64 = 24 * 3600;

/// The clean `runner` is due, with the tokens it needs, marked as sent; `None` when it isn't due.
pub async fn due(runner: &str) -> laravel::Result<Option<Down>> {
    let Some(mut device) = Device::find(runner).await? else {
        return Ok(None);
    };
    let now = laravel::now().timestamp();
    if device
        .cleaned_at
        .is_some_and(|at| now.as_second() - at.as_second() < DUE_AFTER_SECONDS)
    {
        return Ok(None);
    }
    let github = crate::github::connections::for_clean(runner).await?;
    let updated_at = device.updated_at;
    update!(device {
        cleaned_at: now,
        updated_at
    })
    .await?;
    Ok(Some(Down::WorkspaceClean { github }))
}
