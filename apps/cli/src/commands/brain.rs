//! The Brain: `brain search`, over what was said in AI Sessions.

use ainkrad_protocol::api::RecordHit;
use ainkrad_runner::Result;
use ainkrad_runner::join::encoded;

use crate::connection::Connection;
use crate::lookup::project_id;
use crate::output::{show, table};

/// `ainkrad brain search <query> [-p project] [--limit n]`.
pub fn search(query: &str, project: Option<&str>, limit: u8, json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let mut path = format!("/api/brain/record?q={}&limit={limit}", encoded(query));
    if let Some(wanted) = project {
        path.push_str(&format!(
            "&project={}",
            project_id(&connection, Some(wanted))?
        ));
    }
    let hits: Vec<RecordHit> = connection.get(&path)?;
    show(json, &hits, |hits| {
        if hits.is_empty() {
            return vec![format!("Nothing said in an AI Session matches `{query}`.")];
        }
        let zone = jiff::tz::TimeZone::system();
        let rows = hits.iter().map(|hit| {
            let when = hit.at.to_zoned_datetime(zone.clone());
            vec![
                when.strftime("%Y-%m-%d %H:%M").to_string(),
                hit.session_title.clone(),
                hit.origin.as_str().to_owned(),
                hit.snippet.clone(),
            ]
        });
        table(&["WHEN", "AI SESSION", "FROM", "MATCH"], rows)
    });
    Ok(())
}
