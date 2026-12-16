//! Cleanup: ended terminals go an hour after they ended; a terminal unwatched and idle for a
//! day is warned (`closes_at`), then closed an hour later. Any use clears a warning.

use laravel::db;
use laravel::model::update;
use laravel::prelude::*;

use super::{end, remove, services};
use crate::event_log;
use crate::models::{EndReason, TermState, Terminal};

/// How long things wait, in seconds; the sweep's tests shorten them.
#[derive(Clone, Copy)]
pub struct Limits {
    /// An ended terminal is removed this long after it ended.
    pub ended_kept: i64,
    /// Unwatched and idle this long, a terminal is warned…
    pub idle_after: i64,
    /// …and closed this long after the warning.
    pub warn_for: i64,
}

impl Default for Limits {
    fn default() -> Self {
        Self {
            ended_kept: 3600,
            idle_after: 24 * 3600,
            warn_for: 3600,
        }
    }
}

/// Someone attached: an idle warning is over, at once and for every client.
pub async fn touch(terminal: &mut Terminal) -> laravel::Result<()> {
    services().await?.1.set_warned(&terminal.id, false);
    if terminal.closes_at.is_none() {
        return Ok(());
    }
    db::transaction(async |_| {
        update!(terminal { closes_at: None }).await?;
        event_log::append("terminal.updated", &terminal.id, terminal.to_event()).await?;
        Ok(())
    })
    .await
}

/// Every minute: removes old ended terminals, and warns, then closes, idle unwatched ones.
pub async fn sweep() -> laravel::Result<()> {
    sweep_with(Limits::default()).await
}

pub async fn sweep_with(limits: Limits) -> laravel::Result<()> {
    let now = laravel::now().timestamp();
    let old = Terminal::query()
        .filter(
            Terminal::state.eq(TermState::Ended)
                & Terminal::ended_at.le(now - limits.ended_kept.seconds()),
        )
        .get()
        .await?;
    for terminal in old {
        remove(terminal).await?;
    }
    let (hub, relay) = services().await?;
    for activity in relay.activity() {
        let busy = activity.watched || activity.idle_for.as_secs() < limits.idle_after as u64;
        // Only two cases change anything: idle and not yet warned, or warned and busy again.
        if busy != activity.warned {
            continue;
        }
        let Some(mut terminal) = Terminal::find(&activity.id).await? else {
            continue;
        };
        if terminal.state == TermState::Ended {
            continue;
        }
        let closes_at = (!busy).then(|| now + limits.warn_for.seconds());
        db::transaction(async |_| {
            update!(terminal { closes_at }).await?;
            event_log::append("terminal.updated", &terminal.id, terminal.to_event()).await?;
            Ok(())
        })
        .await?;
        relay.set_warned(&activity.id, !busy);
    }
    let due = Terminal::query()
        .filter(Terminal::state.ne(TermState::Ended) & Terminal::closes_at.le(now))
        .get()
        .await?;
    for mut terminal in due {
        let watched = relay
            .activity()
            .iter()
            .any(|a| a.id == terminal.id && a.watched);
        if !watched && hub.online(&terminal.runner_id) {
            end(&mut terminal, EndReason::Idle).await?;
        }
    }
    Ok(())
}
