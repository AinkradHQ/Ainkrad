//! The event log: every change clients follow, in one sequence. Clients page it from a cursor
//! (`GET /events`) or follow it live (`GET /events/stream`).
//!
//! [`append`] is the only way to write an event, inside the transaction that makes the change.
//! Postgres hands out `seq` before commit, so two transactions could commit out of order and a
//! reader could skip one for good; `append` takes one transaction-scoped advisory lock first,
//! so commit order is seq order. One global lock is fine for one owner; if writes ever queue,
//! move to a per-stream lock or an outbox.
//!
//! Retention, hourly: events older than 7 days go, but the newest 10k always stay, and never
//! more than 200k are kept.

use std::collections::VecDeque;

use ainkrad_protocol::api;
use futures_util::Stream;
use futures_util::stream;
use laravel::container::singleton;
use laravel::db;
use laravel::model::create;
use laravel::prelude::*;
use serde::Serialize;
use tokio::sync::watch;

use crate::http::errors::problem;
use crate::models::Event;

/// The advisory lock that serialises event writes.
const LOCK: i64 = 0x41_4B_45_56; // "AKEV"
/// The most events one page or one wake returns.
pub const PAGE: u32 = 1000;
const KEEP_DAYS: i64 = 7;
const KEEP_AT_LEAST: i64 = 10_000;
const KEEP_AT_MOST: i64 = 200_000;

/// Holds the newest committed seq, so streams wake when it moves. Only Core writes the
/// database, so an in-process channel is enough.
pub struct Notifier(watch::Sender<i64>);

#[singleton]
async fn notifier() -> laravel::Result<Notifier> {
    Ok(Notifier(watch::Sender::new(0)))
}

/// Appends an event and returns its seq. Call it inside the transaction that makes the
/// change: the event commits or rolls back with it, and streams wake after the commit.
pub async fn append(kind: &str, subject: &str, data: impl Serialize) -> laravel::Result<i64> {
    let data = serde_json::to_value(data)?;
    // Inside a caller's transaction this is a savepoint, and the lock lasts until the outer
    // commit; alone, it is its own transaction.
    let event = db::transaction(async |_| {
        db::query!("SELECT pg_advisory_xact_lock({LOCK})")
            .select()
            .await?;
        create!(Event {
            at: laravel::now().timestamp(),
            kind,
            subject,
            data
        })
        .await
    })
    .await?;
    let seq = event.seq;
    db::after_commit(async move || {
        laravel::resolve::<Notifier>()
            .await?
            .0
            .send_if_modified(|newest| (seq > *newest).then(|| *newest = seq).is_some());
        Ok(())
    })
    .await?;
    Ok(seq)
}

/// Up to `limit` events after `after`, oldest first.
pub async fn page(after: i64, limit: u32) -> laravel::Result<Vec<api::Event>> {
    let events = Event::query()
        .filter(Event::seq.gt(after))
        .order_by(Event::seq)
        .limit(u64::from(limit.clamp(1, PAGE)))
        .get()
        .await?;
    Ok(events.iter().map(Event::to_api).collect())
}

/// The newest seq, or 0 when the log is empty.
pub async fn newest() -> laravel::Result<i64> {
    Ok(db::query!("SELECT COALESCE(MAX(seq), 0) FROM events")
        .scalar::<i64>()
        .await?
        .unwrap_or(0))
}

/// Checks a client's cursor: `410 cursor_expired` if events after it were already pruned, or
/// if it is past the newest event (a cursor from a Core that was reset). `0` means "from the
/// oldest event kept" and is always fine.
pub async fn check_cursor(after: i64) -> laravel::Result<()> {
    if after == 0 {
        return Ok(());
    }
    let (oldest, newest): (Option<i64>, Option<i64>) =
        db::query!("SELECT MIN(seq), MAX(seq) FROM events")
            .select_one()
            .await?
            .map_or(Ok((None, None)), |row| {
                Ok::<_, laravel::Error>((row.try_get(0)?, row.try_get(1)?))
            })?;
    let expired = match (oldest, newest) {
        (Some(oldest), Some(newest)) => after < oldest - 1 || after > newest,
        _ => true,
    };
    if expired {
        return Err(problem(410, "That cursor is too old: load from the start."));
    }
    Ok(())
}

/// Every event after `after`, then each new one as it commits. Ends only if Core shuts down.
pub fn follow(after: i64) -> impl Stream<Item = laravel::Result<api::Event>> + Send {
    struct Follow {
        after: i64,
        ready: VecDeque<api::Event>,
        changes: Option<watch::Receiver<i64>>,
    }
    let start = Follow {
        after,
        ready: VecDeque::new(),
        changes: None,
    };
    stream::unfold(start, |mut state| async move {
        loop {
            if let Some(event) = state.ready.pop_front() {
                state.after = event.seq;
                return Some((Ok(event), state));
            }
            let changes = match &mut state.changes {
                Some(changes) => changes,
                None => match laravel::resolve::<Notifier>().await {
                    Ok(notifier) => state.changes.insert(notifier.0.subscribe()),
                    Err(error) => return Some((Err(error), state)),
                },
            };
            // Mark the current value seen before reading, so a commit between the read and
            // the wait still wakes us.
            changes.borrow_and_update();
            match page(state.after, PAGE).await {
                Ok(events) if !events.is_empty() => state.ready.extend(events),
                Ok(_) => {
                    if state.changes.as_mut()?.changed().await.is_err() {
                        return None;
                    }
                }
                Err(error) => return Some((Err(error), state)),
            }
        }
    })
}

/// Deletes events past retention. Runs hourly.
pub async fn prune() -> laravel::Result<()> {
    let cutoff = laravel::now().timestamp() - (KEEP_DAYS * 24).hours();
    let newest = newest().await?;
    let (at_most, at_least) = (newest - KEEP_AT_MOST, newest - KEEP_AT_LEAST);
    let deleted = db::query!(
        "DELETE FROM events WHERE seq <= {at_most} OR (at < {cutoff} AND seq <= {at_least})"
    )
    .delete()
    .await?;
    if deleted > 0 {
        tracing::info!(deleted, "pruned the event log");
    }
    Ok(())
}
