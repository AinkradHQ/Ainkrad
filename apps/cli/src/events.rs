//! Core's event stream (server-sent events), read on its own thread.

use std::io::BufRead;
use std::sync::mpsc::Sender;

use ainkrad_protocol::api::Event;
use ainkrad_runner::Result;
use ainkrad_runner::join::Core;

/// Opens the stream and sends each line to `to`, wrapped by `wrap`, until either side closes.
/// Open it before the action whose events must not be missed.
pub fn read<T: Send + 'static>(
    connection: &crate::connection::Connection,
    to: Sender<T>,
    wrap: fn(std::io::Result<String>) -> T,
) -> Result<()> {
    let stream = Core::new(&connection.core_url).stream(&connection.token)?;
    std::thread::spawn(move || {
        for line in stream.lines() {
            if to.send(wrap(line)).is_err() {
                return;
            }
        }
    });
    Ok(())
}

/// The event on a `data:` line.
pub fn parse(line: &str) -> Option<Event> {
    let data = line.strip_prefix("data:")?;
    serde_json::from_str(data.trim()).ok()
}
