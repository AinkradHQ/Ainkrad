//! Lore notes: `notes`, `note show`, `note new` and `note today`. Notes live in Core; these
//! print their Markdown, so they pipe into other tools.

use ainkrad_protocol::api::{FolderKind, Note, NoteFolder, NoteHit, NoteSummary};
use ainkrad_runner::{Error, Result};
use serde_json::json;

use crate::connection::Connection;
use crate::lookup::named;
use crate::output::{show as print, table};

/// `ainkrad notes [--folder X] [--search q]`.
pub fn list(folder: Option<&str>, search: Option<&str>, json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let folders: Vec<NoteFolder> = connection.get("/api/lore/folders")?;
    let folder_name = |note: &NoteSummary| {
        (note.folder_id.as_ref())
            .and_then(|id| folders.iter().find(|f| f.id == *id))
            .map(|f| f.name.clone())
            .unwrap_or_default()
    };
    if let Some(q) = search {
        let hits: Vec<NoteHit> = connection.get(&format!("/api/lore/search?q={}", encoded(q)))?;
        print(json, &hits, |hits| {
            if hits.is_empty() {
                return vec![format!("No notes match `{q}`.")];
            }
            let rows = hits.iter().map(|h| {
                vec![
                    h.note.title.clone(),
                    folder_name(&h.note),
                    h.snippet.clone(),
                ]
            });
            table(&["TITLE", "FOLDER", "MATCH"], rows)
        });
        return Ok(());
    }
    let path = match folder {
        Some(wanted) => format!("/api/lore/notes?folder={}", folder_id(&folders, wanted)?),
        None => "/api/lore/notes".into(),
    };
    let mut notes: Vec<NoteSummary> = connection.get(&path)?;
    // The templates are notes too, but only listed when their folder is asked for.
    if folder.is_none() {
        let templates = folders
            .iter()
            .find(|f| f.kind == Some(FolderKind::Templates));
        notes.retain(|n| n.folder_id.is_none() || n.folder_id.as_ref() != templates.map(|t| &t.id));
    }
    print(json, &notes, |notes| {
        if notes.is_empty() {
            return vec!["No notes. Add one: ainkrad note new \"Title\"".into()];
        }
        let zone = jiff::tz::TimeZone::system();
        let rows = notes.iter().map(|n| {
            let when = n.updated_at.to_zoned_datetime(zone.clone());
            vec![
                n.title.clone(),
                folder_name(n),
                when.strftime("%Y-%m-%d %H:%M").to_string(),
                n.word_count.to_string(),
            ]
        });
        table(&["TITLE", "FOLDER", "UPDATED", "WORDS"], rows)
    });
    Ok(())
}

fn folder_id(folders: &[NoteFolder], wanted: &str) -> Result<String> {
    named(folders, wanted, |f| (&f.name, f.id.to_string()))
        .map(|f| f.id.to_string())
        .ok_or_else(|| Error::Cli(format!("No folder named `{wanted}`. See: ainkrad notes")))
}

/// `ainkrad note show <title|id>`: its Markdown.
pub fn show(wanted: &str, json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let notes: Vec<NoteSummary> = connection.get("/api/lore/notes")?;
    let found = named(&notes, wanted, |n| (&n.title, n.id.to_string()))
        .ok_or_else(|| Error::Cli(format!("No note called `{wanted}`. See: ainkrad notes")))?;
    let note: Note = connection.get(&format!("/api/lore/notes/{}", found.id))?;
    print_note(&note, json);
    Ok(())
}

fn print_note(note: &Note, json: bool) {
    if json {
        crate::output::print_json(note);
    } else {
        print!("{}", note.body);
        if !note.body.ends_with('\n') {
            println!();
        }
    }
}

/// `ainkrad note new <title> [--folder] [--template]`, its text from stdin when piped.
pub fn new(title: &str, folder: Option<&str>, template: Option<&str>, json: bool) -> Result<()> {
    use std::io::{IsTerminal, Read};
    let connection = Connection::load()?;
    let folders: Vec<NoteFolder> = connection.get("/api/lore/folders")?;
    let mut body = json!({ "title": title });
    if let Some(folder) = folder {
        body["folder_id"] = folder_id(&folders, folder)?.into();
    }
    if let Some(wanted) = template {
        let templates = (folders.iter())
            .find(|f| f.kind == Some(FolderKind::Templates))
            .ok_or_else(|| Error::Cli("This Core has no Templates folder.".into()))?;
        let path = format!("/api/lore/notes?folder={}", templates.id);
        let notes: Vec<NoteSummary> = connection.get(&path)?;
        let found = named(&notes, wanted, |n| (&n.title, n.id.to_string())).ok_or_else(|| {
            Error::Cli(format!(
                "No template called `{wanted}`. See: ainkrad notes --folder Templates"
            ))
        })?;
        body["template_id"] = found.id.to_string().into();
        body["date"] = local_day().to_string().into();
    }
    let stdin = std::io::stdin();
    if !stdin.is_terminal() {
        let mut text = String::new();
        stdin
            .lock()
            .read_to_string(&mut text)
            .map_err(|e| Error::Cli(format!("Couldn't read the note from stdin: {e}")))?;
        if template.is_some() && !text.is_empty() {
            return Err(Error::Cli(
                "Give a template or piped text, not both.".into(),
            ));
        }
        if template.is_none() {
            body["body"] = text.into();
        }
    }
    let note: Note = connection.send("POST", "/api/lore/notes", Some(&body))?;
    print(json, &note, |n| {
        vec![format!(
            "Added {}. Show it: ainkrad note show \"{}\"",
            n.summary.title, n.summary.title
        )]
    });
    Ok(())
}

/// `ainkrad note today`: this computer's date.
pub fn today(json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let note: Note = connection.get(&format!("/api/lore/today?date={}", local_day()))?;
    print_note(&note, json);
    Ok(())
}

/// This computer's date: the one a person means by "today".
fn local_day() -> jiff::civil::Date {
    jiff::Timestamp::now()
        .to_zoned_datetime(jiff::tz::TimeZone::system())
        .date()
}

/// `s` for a query string: everything but unreserved characters percent-encoded.
fn encoded(s: &str) -> String {
    s.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' => {
                (b as char).to_string()
            }
            _ => format!("%{b:02X}"),
        })
        .collect()
}

#[cfg(test)]
mod tests {
    #[test]
    fn queries_are_encoded() {
        assert_eq!(
            super::encoded("roll back \"now\"&é"),
            "roll%20back%20%22now%22%26%C3%A9"
        );
    }
}
