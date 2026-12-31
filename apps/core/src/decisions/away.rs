//! Away: the person isn't there to answer. They say so by hand, or an app does after no key or
//! pointer for a while. Only then does a kind that acts answer a session's request for them.

use ainkrad_protocol::Timestamp;
use ainkrad_protocol::api::AwayBy;
use serde::{Deserialize, Serialize};

use laravel::db;

use crate::settings;

const KEY: &str = "decisions.away";

/// Whether the person is away, and what they chose about it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Away {
    pub on: bool,
    pub by: Option<AwayBy>,
    pub since: Option<Timestamp>,
    /// Minutes without a key or pointer before an app turns it on; 0: never.
    pub after: u32,
    /// Edits inside a session's folder are answered while away.
    pub edits: bool,
    /// Refusals in a row after which a session's requests all wait.
    pub stop: u32,
}

impl Default for Away {
    fn default() -> Self {
        Self {
            on: false,
            by: None,
            since: None,
            after: 15,
            edits: true,
            stop: 3,
        }
    }
}

/// What a person changes about Away; what is `None` stays.
#[derive(Default)]
pub struct Edit {
    pub on: Option<bool>,
    pub by: Option<AwayBy>,
    pub after: Option<u32>,
    pub edits: Option<bool>,
    pub stop: Option<u32>,
}

/// Away as it is now. Unreadable: the person is there, so everything waits for them.
pub async fn read() -> Away {
    stored().await.unwrap_or_else(|error| {
        tracing::warn!(%error, "couldn't read whether the person is away");
        Away::default()
    })
}

async fn stored() -> laravel::Result<Away> {
    Ok(match settings::get(KEY).await? {
        Some(stored) => serde_json::from_value(stored)?,
        None => Away::default(),
    })
}

/// Changes Away. Turning it on keeps since when; turning it off forgets who did. One change at
/// a time, on what is stored: an app that saw no key for a while and the person turning it off
/// don't undo each other's other choices, and a value that can't be read isn't written over.
pub async fn change(edit: Edit) -> laravel::Result<()> {
    db::transaction(async |_| {
        db::query!("SELECT pg_advisory_xact_lock(hashtext({KEY}))")
            .statement()
            .await?;
        changed(edit).await
    })
    .await
}

async fn changed(edit: Edit) -> laravel::Result<()> {
    let before = stored().await?;
    let mut away = before;
    match edit.on {
        Some(true) if !away.on => {
            away.on = true;
            away.by = Some(edit.by.unwrap_or(AwayBy::You));
            away.since = Some(laravel::now().timestamp());
        }
        Some(false) => (away.on, away.by, away.since) = (false, None, None),
        _ => {}
    }
    away.after = edit.after.unwrap_or(away.after);
    away.edits = edit.edits.unwrap_or(away.edits);
    away.stop = edit.stop.unwrap_or(away.stop);
    if away == before {
        return Ok(());
    }
    settings::set(KEY, serde_json::to_value(away)?).await
}
