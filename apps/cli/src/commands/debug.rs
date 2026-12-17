//! For debugging, hidden from help: `events` and `api`.

use ainkrad_protocol::api::Event;
use ainkrad_runner::{Error, Result};
use serde_json::Value;

use crate::connection::Connection;
use crate::output::print_json;

/// `ainkrad events [--after N]`: the event log from there to now, one JSON object per line.
pub fn events(after: u64) -> Result<()> {
    // Small pages: session events carry whole rows, and a response is capped at 10 MB.
    const PAGE: usize = 100;
    let connection = Connection::load()?;
    let mut after = after;
    loop {
        let events: Vec<Event> =
            connection.get(&format!("/api/events?after={after}&limit={PAGE}"))?;
        for event in &events {
            println!("{}", serde_json::to_string(event).unwrap_or_default());
        }
        match events.last() {
            Some(last) if events.len() == PAGE => after = last.seq.max(0) as u64,
            _ => return Ok(()),
        }
    }
}

/// `ainkrad api <METHOD> <path> [json]`: any API call, printed as JSON.
pub fn api(method: &str, path: &str, body: Option<&str>) -> Result<()> {
    let connection = Connection::load()?;
    let method = method.to_ascii_uppercase();
    if !["GET", "POST", "PUT", "PATCH", "DELETE"].contains(&method.as_str()) {
        return Err(Error::Cli(format!(
            "`{method}` isn't one of GET, POST, PUT, PATCH, DELETE."
        )));
    }
    let path = if path.starts_with("/api/") {
        path.to_owned()
    } else {
        format!("/api/{}", path.trim_start_matches('/'))
    };
    let body = body
        .map(serde_json::from_str::<Value>)
        .transpose()
        .map_err(|e| Error::Cli(format!("The body isn't JSON: {e}")))?;
    let answer: Value = connection.send(&method, &path, body.as_ref())?;
    // A 204 has no body: print nothing rather than `null`.
    if !answer.is_null() {
        print_json(&answer);
    }
    Ok(())
}
