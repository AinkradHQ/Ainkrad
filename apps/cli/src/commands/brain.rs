//! The Brain: `brain remember` and `brain memories`, what AI Sessions are told; `brain search`,
//! over what was said in them; and `brain status`.

use ainkrad_protocol::api::{BrainStatus, Memory, MemoryChanged, Project, RecordHit};
use ainkrad_runner::Result;
use ainkrad_runner::join::encoded;
use serde_json::json;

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

/// `ainkrad brain remember <sentence> [-p project] [--kind k] [--why reason]`.
pub fn remember(
    sentence: &str,
    project: Option<&str>,
    kind: &str,
    why: Option<&str>,
    json: bool,
) -> Result<()> {
    let connection = Connection::load()?;
    let project_id = match project {
        Some(wanted) => Some(project_id(&connection, Some(wanted))?),
        None => None,
    };
    let body = json!({ "body": sentence, "kind": kind, "project_id": project_id, "why": why, "via": "cli" });
    let saved: MemoryChanged = connection.send("POST", "/api/brain/memories", Some(&body))?;
    show(json, &saved, |saved| {
        let told = match project {
            Some(name) => format!("AI Sessions in {name}"),
            None => "All AI Sessions".to_owned(),
        };
        let kept = saved.memory.as_ref().map(|memory| memory.body.as_str());
        vec![format!(
            "Saved. {told} started from now on are told: {}",
            kept.unwrap_or_default()
        )]
    });
    Ok(())
}

/// `ainkrad brain memories`.
pub fn memories(json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let memories: Vec<Memory> = connection.get("/api/brain/memories")?;
    // Projects are named for people only: `--json` has their ids.
    let projects: Vec<Project> = if json || memories.is_empty() {
        Vec::new()
    } else {
        connection.get("/api/projects")?
    };
    show(json, &memories, |memories| {
        if memories.is_empty() {
            let example = r#"ainkrad brain remember "Use pnpm here, never npm""#;
            return vec![format!("Nothing saved yet. Save a sentence: {example}")];
        }
        let rows = memories.iter().map(|memory| {
            let place = match &memory.project_id {
                Some(id) => (projects.iter().find(|p| &p.id == id))
                    .map_or_else(|| id.to_string(), |p| p.name.clone()),
                None => "everywhere".to_owned(),
            };
            let told = match &memory.why {
                Some(why) => format!("{} Why: {why}", memory.body),
                None => memory.body.clone(),
            };
            let told = match &memory.recheck {
                Some(recheck) => format!("{told} (needs a recheck: {} changed)", recheck.file),
                None => told,
            };
            let told = match memory.archived_at {
                Some(_) => format!("{told} (archived: no prompt needed it)"),
                None => told,
            };
            vec![
                place,
                memory.kind.as_str().to_owned(),
                memory.given.to_string(),
                memory.matched.to_string(),
                told,
            ]
        });
        table(&["FOR", "KIND", "GIVEN", "USED", "MEMORY"], rows)
    });
    Ok(())
}

/// `ainkrad brain status`.
pub fn status(json: bool) -> Result<()> {
    let status: BrainStatus = Connection::load()?.get("/api/brain")?;
    show(json, &status, |status| {
        let meaning = match &status.model {
            Some(model) => format!("on ({model}), {} messages read", status.embedded),
            None => "off, search goes by words only".to_owned(),
        };
        let mut lines = vec![
            format!("Record             {} messages", status.messages),
            format!("Search by meaning  {meaning}"),
        ];
        if !status.weeks.is_empty() {
            let rows = status.weeks.iter().map(|week| {
                vec![
                    week.week.to_string(),
                    week.typed.to_string(),
                    week.repeated.to_string(),
                ]
            });
            lines.push(String::new());
            lines.extend(table(&["WEEK OF", "PROMPTS", "SAID AGAIN"], rows));
        }
        lines
    });
    Ok(())
}
