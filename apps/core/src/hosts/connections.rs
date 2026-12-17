//! A host's recent sessions: a row per connect, written in the transaction that makes its
//! terminal (so it exists before the machine can say the terminal ended) and closed when the
//! terminal ends. It outlives the terminal; only the last [`KEPT`] per host stay.

use ainkrad_protocol::api;
use ainkrad_protocol::ids::HostConnectionId;
use laravel::model::create;

use crate::http::errors::problem;
use crate::models::{Host, HostConnection, Terminal};

/// Connections kept per host.
pub const KEPT: u64 = 50;

/// `terminal` opened for `host`: a running row, and the oldest beyond [`KEPT`] go. Under the
/// host's row lock: a host deleted meanwhile is a 404 (and the terminal isn't made).
pub async fn opened(host: &str, terminal: &Terminal) -> laravel::Result<()> {
    let live = Host::query()
        .filter(Host::id.eq(host))
        .lock_for_update()
        .first()
        .await?;
    if live.is_none() {
        return Err(problem(404, "This host was deleted just now."));
    }
    create!(HostConnection {
        id: String::from(HostConnectionId::generate()),
        host_id: host.to_owned(),
        runner_id: terminal.runner_id.clone(),
        terminal_id: terminal.id.clone(),
    })
    .await?;
    let old: Vec<String> = HostConnection::query()
        .filter(HostConnection::host_id.eq(host))
        .latest(HostConnection::created_at)
        .offset(KEPT)
        .pluck(HostConnection::id)
        .await?;
    if !old.is_empty() {
        HostConnection::query()
            .filter(HostConnection::id.is_in(&old))
            .delete()
            .await?;
    }
    Ok(())
}

/// `terminal` ended, or how it ended was corrected: its row says so.
pub async fn closed(terminal: &Terminal) -> laravel::Result<()> {
    if terminal.host_id.is_none() {
        return Ok(());
    }
    let rows = HostConnection::query()
        .filter(HostConnection::terminal_id.eq(&terminal.id))
        .get()
        .await?;
    for mut row in rows {
        laravel::model::update!(row {
            ended_at: terminal.ended_at.or(Some(laravel::now().timestamp())),
            reason: terminal.reason,
            exit_code: terminal.exit_code,
            signal: terminal.signal.clone()
        })
        .await?;
    }
    Ok(())
}

/// A terminal removed before it ever ran (its machine went away as it opened): no session.
pub async fn forget(terminal: &str) -> laravel::Result<()> {
    HostConnection::query()
        .filter(HostConnection::terminal_id.eq(terminal) & HostConnection::ended_at.is_null())
        .delete()
        .await?;
    Ok(())
}

/// The host's last `limit` connections, newest first.
pub async fn list(host: &str, limit: u64) -> laravel::Result<Vec<api::HostConnection>> {
    let rows = HostConnection::query()
        .filter(HostConnection::host_id.eq(host))
        .latest(HostConnection::created_at)
        .limit(limit.clamp(1, KEPT))
        .get()
        .await?;
    Ok(rows.iter().map(HostConnection::to_api).collect())
}
