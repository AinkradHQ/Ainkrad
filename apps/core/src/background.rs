//! Core's own periodic work, started with the server (`app::serving`): the terminal sweep each
//! tick (a minute) and event pruning every hour. Core is one process, so nothing has to run
//! `schedule:work` beside it.

use std::time::Duration;

/// Runs the periodic work every `every` for as long as Core runs.
pub fn start(every: Duration) {
    let per_hour = (3600 / every.as_secs().max(1)).max(1);
    laravel::task::spawn(async move {
        let mut tick = tokio::time::interval(every);
        tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
        let mut n = 0u64;
        loop {
            tick.tick().await;
            if let Err(error) = crate::terminals::sweep().await {
                tracing::error!(%error, "the terminal sweep failed");
            }
            if n.is_multiple_of(per_hour)
                && let Err(error) = crate::event_log::prune().await
            {
                tracing::error!(%error, "pruning the event log failed");
            }
            n = n.wrapping_add(1);
        }
    });
}
