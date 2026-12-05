//! Device tokens: `Authorization: Bearer ak_…` → the device that holds it, unless revoked.
//! One guard per route group, so a machine token on an app route is a 401.

use laravel::auth::RequestGuard;
use laravel::container::singleton;
use laravel::model::update;
use laravel::prelude::*;

use crate::models::{Device, Kind};
use crate::pairing;

/// `last_seen_at` is written at most this often, so busy clients don't write on every request.
const SEEN_EVERY_SECONDS: i64 = 60;

async fn device(request: &Request, kind: Option<Kind>) -> laravel::Result<Option<Device>> {
    let Some(token) = request.bearer_token() else {
        return Ok(None);
    };
    let mut found = Device::token_hash.eq(pairing::hash(token)) & Device::revoked_at.is_null();
    if let Some(kind) = kind {
        found &= Device::kind.eq(kind);
    }
    let Some(mut device) = Device::first_where(found).await? else {
        return Ok(None);
    };
    let now = laravel::now().timestamp();
    if device
        .last_seen_at
        .is_none_or(|seen| now.as_second() - seen.as_second() >= SEEN_EVERY_SECONDS)
    {
        let updated_at = device.updated_at;
        update!(device {
            last_seen_at: now,
            updated_at
        })
        .await?;
    }
    Ok(Some(device))
}

macro_rules! guard {
    ($(#[$doc:meta])* $name:ident, $kind:expr) => {
        $(#[$doc])*
        #[singleton]
        pub struct $name;

        impl RequestGuard for $name {
            type User = Device;

            async fn user(&self, request: &Request) -> laravel::Result<Option<Device>> {
                device(request, $kind).await
            }
        }
    };
}

guard!(
    /// App and laptop tokens (`ak_app_…`).
    AppTokens,
    Some(Kind::App)
);
guard!(
    /// Machine tokens (`ak_run_…`).
    RunnerTokens,
    Some(Kind::Runner)
);
guard!(
    /// Any device, for routes both use, like `/me`.
    AnyTokens,
    None
);
