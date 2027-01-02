//! Cleanup: ended terminals go an hour after they ended; a terminal unwatched and idle for a
//! day is warned (`closes_at`), then closed an hour later. Any use clears a warning.

use std::time::Duration;

use ainkrad_protocol::ids::TerminalId;
use ainkrad_protocol::link::Down;
use ainkrad_protocol::link::term::{CLOSE_IDLE_WITHIN, unix_ms};
use laravel::model::update;
use laravel::prelude::*;

use super::{end, finish, remove, save_and_announce, services};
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
    save_and_announce(terminal, async |terminal| {
        update!(terminal { closes_at: None }).await?;
        Ok(true)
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
        save_and_announce(&mut terminal, async |terminal| {
            update!(terminal { closes_at }).await?;
            Ok(true)
        })
        .await?;
        relay.set_warned(&activity.id, !busy);
    }
    let due = Terminal::query()
        .filter(Terminal::state.ne(TermState::Ended) & Terminal::closes_at.le(now))
        .get()
        .await?;
    for mut terminal in due {
        if !relay.watched(&terminal.id) && hub.online(&terminal.runner_id) {
            end(&mut terminal, EndReason::Idle).await?;
        }
    }
    Ok(())
}

/// How long the machine has to say whether the shell was idle; past it the terminal is kept.
const IDLE_WITHIN: Duration = CLOSE_IDLE_WITHIN.saturating_add(Duration::from_secs(1));

/// Ends a terminal only if its machine, asked now, finds its shell idle and ends it. Offline,
/// silent, too old to know the frame or busy: it is left as it is.
pub async fn end_if_idle(terminal: &mut Terminal) -> laravel::Result<()> {
    if terminal.state != TermState::Running {
        return Ok(());
    }
    let (hub, _) = services().await?;
    let term_id: TerminalId = terminal.id.clone().into();
    let reply = hub
        .request_within(&terminal.runner_id, IDLE_WITHIN, |req| {
            // A second early: the machine still has to end the shell and answer in time.
            let wait = u64::try_from(CLOSE_IDLE_WITHIN.as_millis()).unwrap_or(0);
            Down::TermCloseIdle {
                req,
                term_id,
                expires_at: unix_ms().saturating_add(wait),
            }
        })
        .await;
    if reply.is_ok_and(|reply| reply.data.is_some_and(|data| data["ended"] == true)) {
        finish(terminal, EndReason::Ended, None, None, None).await?;
    }
    Ok(())
}
