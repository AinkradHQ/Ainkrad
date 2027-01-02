//! A session folder's terminal is named after its session.

use ainkrad_protocol::api::TerminalFolder;
use laravel::model::update;

use crate::event_log;
use crate::models::Terminal;

/// A session's terminals carry its title until a person renames one: those still named `from`
/// take `to`. Call inside the transaction that changes the session's title.
pub(crate) async fn follow_session(session_id: &str, from: &str, to: &str) -> laravel::Result<()> {
    if from == to {
        return Ok(());
    }
    let named = Terminal::query()
        .filter(Terminal::title.eq(from))
        .get()
        .await?;
    for mut terminal in named {
        let TerminalFolder::Session { id, .. } = &terminal.folder.0 else {
            continue;
        };
        if id.as_str() != session_id {
            continue;
        }
        update!(terminal {
            title: to.to_owned()
        })
        .await?;
        event_log::append("terminal.updated", &terminal.id, terminal.to_event()).await?;
    }
    Ok(())
}
