//! Core's own periodic work, started with the server (`app::serving`): the terminal sweep and the
//! daily backup's and the daily update's checks each tick (a minute), the sessions' pull requests
//! every five, and pruning (events, the decision record) and the Brain record's catch-up every hour.
//!
//! It lives here rather than in the framework's schedule (`console/mod.rs`) because scheduled
//! tasks only run under `schedule:work` or `schedule:run`, and nothing starts those beside
//! Core: not `ak dev`, the e2e or a deploy. The event pruning was scheduled there and never ran
//! for the same reason, so it moved here with the sweep. Core is one process; this needs no
//! scheduler.

use std::time::Duration;

/// The sessions' pull requests are read again every this many ticks.
const PULLS_EVERY: u64 = 5;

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
            crate::backups::tick();
            crate::updates::tick();
            if n.is_multiple_of(per_hour)
                && let Err(error) = crate::event_log::prune().await
            {
                tracing::error!(%error, "pruning the event log failed");
            }
            if n.is_multiple_of(per_hour)
                && let Err(error) = crate::decisions::prune().await
            {
                tracing::error!(%error, "pruning the decision record failed");
            }
            // Apart from the tick: the first one downloads the model, and a backlog takes a while to read.
            if n.is_multiple_of(per_hour) {
                laravel::task::spawn(async {
                    if let Err(error) = crate::brain::record::catch_up().await {
                        tracing::error!(%error, "catching the record up failed");
                    }
                });
            }
            // Apart from the tick: it asks GitHub, which may be slow.
            if n.is_multiple_of(PULLS_EVERY) {
                laravel::task::spawn(async {
                    if let Err(error) = crate::session_pulls::tick().await {
                        tracing::error!(%error, "following the sessions' pull requests failed");
                    }
                });
            }
            n = n.wrapping_add(1);
        }
    });
}
