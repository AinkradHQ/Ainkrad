//! The notes tools and the search of past sessions: their schemas, and what each asks Core and
//! tells the agent.

use ainkrad_protocol::api::{
    MAX_FOLDER_NAME, MAX_ID, MAX_NOTE_BODY, MAX_NOTE_TITLE, MAX_QUERY, Note, NoteConflict,
    NoteFolder, NoteHit, RecordHit,
};
use serde::de::DeserializeOwned;
use serde_json::{Value, json};

use super::Caller;
use crate::join::encoded;

/// The most hits a search returns, and the most a title lookup reads.
const MAX_HITS: u64 = 50;

/// The tools and their input schemas.
pub fn tools() -> Value {
    json!([
        {
            "name": "notes_search",
            "title": "Search notes",
            "description": "Full-text search over the owner's notes (titles and bodies), best first. Returns each note's title, id, folder, version and the line that matched.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "query": { "type": "string", "minLength": 1, "maxLength": MAX_QUERY, "description": "Words to find; \"quoted phrases\", -word and or work." },
                    "limit": { "type": "integer", "minimum": 1, "maximum": MAX_HITS, "default": 10, "description": "The most notes to return." },
                },
                "required": ["query"],
                "additionalProperties": false,
            },
            "annotations": { "readOnlyHint": true },
        },
        {
            "name": "notes_read",
            "title": "Read a note",
            "description": "One note in Markdown, with its version (send it as base_version to change the note). Give its id, or its exact title (any case: the newest note of that title).",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "id": { "type": "string", "maxLength": MAX_ID, "description": "A note id from notes_search, like not_01JF…" },
                    "title": { "type": "string", "minLength": 1, "maxLength": MAX_NOTE_TITLE, "description": "The note's exact title." },
                },
                "additionalProperties": false,
            },
            "annotations": { "readOnlyHint": true },
        },
        {
            "name": "notes_write",
            "title": "Write a note",
            "description": "Adds a note (title, body, folder), or changes one (id, body, base_version; title to rename it). The body is the whole note in Markdown, not a diff. Every save is kept in the note's History. When someone else changed the same lines since base_version, nothing is saved and both texts come back: merge them and write again with the new base_version.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "id": { "type": "string", "maxLength": MAX_ID, "description": "The note to change; leave out to add a note." },
                    "base_version": { "type": "integer", "minimum": 1, "description": "The version you read (notes_read); needed with id." },
                    "title": { "type": "string", "minLength": 1, "maxLength": MAX_NOTE_TITLE, "description": "A new note's title, or a new title for the note." },
                    "body": { "type": "string", "maxLength": MAX_NOTE_BODY, "description": "The whole note in Markdown." },
                    "folder": { "type": "string", "maxLength": MAX_FOLDER_NAME, "description": "A new note's folder, by name; top level when left out." },
                },
                "required": ["body"],
                "additionalProperties": false,
            },
            "annotations": { "readOnlyHint": false, "destructiveHint": false },
        },
        {
            "name": "record_search",
            "title": "Search past sessions",
            "description": "Search over what was said in the owner's past AI Sessions, best first, by its words and by what it means: what the owner typed, what agents answered and the tools they ran. Use it to find how something was done or decided before. Returns each match with its date, its session and who said it (typed is the owner's own words, pasted is text the owner pasted in).",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "query": { "type": "string", "minLength": 1, "maxLength": MAX_QUERY, "description": "Words to find; \"quoted phrases\", -word and or work." },
                    "limit": { "type": "integer", "minimum": 1, "maximum": MAX_HITS, "default": 10, "description": "The most matches to return." },
                    "everywhere": { "type": "boolean", "default": false, "description": "Search every project's sessions, not only this project's." },
                },
                "required": ["query"],
                "additionalProperties": false,
            },
            "annotations": { "readOnlyHint": true },
        },
    ])
}

/// How a session's thread names a call to tool `name`: a past-tense sentence and its ACP kind.
pub(crate) fn step(name: &str) -> Option<(&'static str, &'static str)> {
    match name {
        "notes_search" => Some(("Searched your notes", "search")),
        "notes_read" => Some(("Read a note", "read")),
        "notes_write" => Some(("Wrote a note", "edit")),
        "record_search" => Some(("Searched past sessions", "search")),
        _ => None,
    }
}

/// `tools/call`: a tool's failure is a result with `isError`, so the agent reads it and retries;
/// an unknown tool is a protocol error.
pub(super) fn call(
    params: &Value,
    core: &mut impl Caller,
) -> std::result::Result<Value, (i64, String)> {
    let args = &params["arguments"];
    let outcome = match params["name"].as_str().unwrap_or_default() {
        "notes_search" => search(args, core),
        "notes_read" => read(args, core),
        "notes_write" => write(args, core),
        "record_search" => record(args, core),
        other => return Err((-32602, format!("There is no tool `{other}`."))),
    };
    let (text, failed) = match outcome {
        Ok(text) => (text, false),
        Err(text) => (text, true),
    };
    Ok(json!({ "content": [{ "type": "text", "text": text }], "isError": failed }))
}

type Told = std::result::Result<String, String>;

/// A text argument, if given.
fn text(args: &Value, key: &str) -> std::result::Result<Option<String>, String> {
    match args.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(s)) => Ok(Some(s.clone())),
        Some(_) => Err(format!("`{key}` must be text.")),
    }
}

/// A whole-number argument, if given.
fn number(args: &Value, key: &str) -> std::result::Result<Option<u64>, String> {
    match args.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(n) => n
            .as_u64()
            .map(Some)
            .ok_or_else(|| format!("`{key}` must be a whole number.")),
    }
}

/// A note id, before it goes into a path.
fn id_ok(id: &str) -> std::result::Result<(), String> {
    let fine = !id.is_empty()
        && id.len() <= MAX_ID
        && id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_');
    if fine {
        Ok(())
    } else {
        // Only its start: an id too long to be one may be anything.
        let shown: String = id.chars().take(24).collect();
        let cut = if id.chars().count() > 24 { "…" } else { "" };
        Err(format!(
            "`{shown}{cut}` isn't a note id: use one from notes_search."
        ))
    }
}

/// Core's answer as `T`, or its error in a sentence.
fn answered<T: DeserializeOwned>(answer: (u16, Value)) -> std::result::Result<T, String> {
    let (status, value) = answer;
    if (200..300).contains(&status) {
        return serde_json::from_value(value)
            .map_err(|_| "Core answered with something unexpected.".into());
    }
    Err(core_error(status, &value))
}

fn core_error(status: u16, value: &Value) -> String {
    let mut message = value["error"]["message"]
        .as_str()
        .map_or_else(|| format!("Core answered {status}."), str::to_owned);
    if let Some(fields) = value["error"]["fields"].as_object() {
        for (field, problems) in fields {
            for problem in problems
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(Value::as_str)
            {
                message.push_str(&format!(" {field}: {problem}"));
            }
        }
    }
    message
}

fn get<T: DeserializeOwned>(core: &mut impl Caller, path: &str) -> std::result::Result<T, String> {
    answered(core("GET", path, None)?)
}

fn folders(core: &mut impl Caller) -> std::result::Result<Vec<NoteFolder>, String> {
    get(core, "/api/runner/lore/folders")
}

/// The folder's name, or "top level".
fn folder_name(folders: &[NoteFolder], id: Option<&str>) -> String {
    id.and_then(|id| folders.iter().find(|f| f.id.as_str() == id))
        .map_or_else(|| "top level".to_owned(), |f| f.name.clone())
}

/// A search's `query`, trimmed, and its `limit`.
fn asked(args: &Value) -> std::result::Result<(String, u64), String> {
    let query = text(args, "query")?.unwrap_or_default();
    let query = query.trim();
    if query.is_empty() || query.chars().count() > MAX_QUERY {
        return Err(format!("Give a query of 1 to {MAX_QUERY} characters."));
    }
    let limit = number(args, "limit")?.unwrap_or(10);
    if !(1..=MAX_HITS).contains(&limit) {
        return Err(format!("`limit` is 1 to {MAX_HITS}."));
    }
    Ok((query.to_owned(), limit))
}

/// `record_search`.
fn record(args: &Value, core: &mut impl Caller) -> Told {
    let (query, limit) = asked(args)?;
    let everywhere = match args.get("everywhere") {
        None | Some(Value::Null) => false,
        Some(Value::Bool(everywhere)) => *everywhere,
        Some(_) => return Err("`everywhere` must be true or false.".into()),
    };
    let hits: Vec<RecordHit> = get(
        core,
        &format!(
            "/api/runner/brain/record?q={}&limit={limit}&everywhere={everywhere}",
            encoded(&query)
        ),
    )?;
    if hits.is_empty() {
        return Ok(format!("Nothing said in a past session matches “{query}”."));
    }
    let lines: Vec<String> = hits
        .iter()
        .map(|hit| {
            format!(
                "- {} · {} · {}\n  {}",
                hit.at.strftime("%Y-%m-%d"),
                hit.session_title,
                hit.origin.as_str(),
                hit.snippet,
            )
        })
        .collect();
    Ok(lines.join("\n"))
}

/// `notes_search`.
fn search(args: &Value, core: &mut impl Caller) -> Told {
    let (query, limit) = asked(args)?;
    let query = query.as_str();
    let hits: Vec<NoteHit> = get(
        core,
        &format!("/api/runner/lore/search?q={}&limit={limit}", encoded(query)),
    )?;
    if hits.is_empty() {
        return Ok(format!("No notes match “{query}”."));
    }
    let folders = folders(core)?;
    let lines: Vec<String> = hits
        .iter()
        .map(|hit| {
            let note = &hit.note;
            format!(
                "- {} (id {}, in {}, version {})\n  {}",
                note.title,
                note.id.as_str(),
                folder_name(&folders, note.folder_id.as_ref().map(|f| f.as_str())),
                note.version,
                hit.snippet.replace('\n', " "),
            )
        })
        .collect();
    Ok(lines.join("\n"))
}

/// `notes_read`.
fn read(args: &Value, core: &mut impl Caller) -> Told {
    let id = match (text(args, "id")?, text(args, "title")?) {
        (Some(id), None) => {
            id_ok(&id)?;
            id
        }
        (None, Some(title)) => titled(core, title.trim())?,
        _ => return Err("Give the note's id or its title (one of them).".into()),
    };
    let note: Note = get(core, &format!("/api/runner/lore/notes/{id}"))?;
    let folders = folders(core)?;
    let summary = &note.summary;
    let trashed = if summary.deleted_at.is_some() {
        " (in Trash: it can't be changed)"
    } else {
        ""
    };
    Ok(format!(
        "title: {}{trashed}\nid: {}\nfolder: {}\nversion: {}\n\n{}",
        summary.title,
        summary.id.as_str(),
        folder_name(&folders, summary.folder_id.as_ref().map(|f| f.as_str())),
        summary.version,
        note.body,
    ))
}

/// The id of the newest live note titled `title`, in any case.
fn titled(core: &mut impl Caller, title: &str) -> Told {
    let hits: Vec<NoteHit> = get(
        core,
        &format!(
            "/api/runner/lore/search?q={}&titles=true&exact=true&limit={MAX_HITS}",
            encoded(title)
        ),
    )?;
    let wanted = title.to_lowercase();
    hits.iter()
        .filter(|hit| hit.note.title.to_lowercase() == wanted)
        .max_by_key(|hit| hit.note.updated_at)
        .map(|hit| String::from(hit.note.id.as_str()))
        .ok_or_else(|| format!("No note is titled “{title}”. Find it with notes_search."))
}

/// `notes_write`.
fn write(args: &Value, core: &mut impl Caller) -> Told {
    let body = text(args, "body")?.ok_or("Give the note's whole body (`body`).")?;
    if body.len() > MAX_NOTE_BODY {
        return Err(format!("A note holds at most {MAX_NOTE_BODY} bytes."));
    }
    // Core checks the title and says what is wrong with it.
    let title = text(args, "title")?.map(|t| t.trim().to_owned());
    let folder = text(args, "folder")?;
    let base = number(args, "base_version")?;
    match text(args, "id")? {
        Some(id) => {
            id_ok(&id)?;
            if folder.is_some() {
                return Err(
                    "Only a new note takes `folder`: leave it out to change a note.".into(),
                );
            }
            let base = base
                .filter(|b| *b >= 1)
                .ok_or("Send `base_version`: the version you read with notes_read.")?;
            let mut edit = json!({ "base_version": base, "body": body });
            if let Some(title) = title {
                edit["title"] = title.into();
            }
            let (status, answer) = core(
                "PATCH",
                &format!("/api/runner/lore/notes/{id}"),
                Some(&edit),
            )?;
            if status == 409
                && let Ok(clash) = serde_json::from_value::<NoteConflict>(answer.clone())
            {
                return Err(conflict(&clash));
            }
            let note: Note = answered((status, answer))?;
            let summary = &note.summary;
            Ok(match &note.merged_from {
                Some(from) => format!(
                    "Saved “{}” as version {}. Core merged in a change from {} made since version {base}; the note now reads:\n\n{}",
                    summary.title, summary.version, from.device, note.body
                ),
                None => format!("Saved “{}” as version {}.", summary.title, summary.version),
            })
        }
        None => {
            let folder_id = match folder.as_deref().map(str::trim).filter(|f| !f.is_empty()) {
                None => None,
                Some(name) => {
                    let folders = folders(core)?;
                    let wanted = name.to_lowercase();
                    let found = folders.iter().find(|f| f.name.to_lowercase() == wanted);
                    match found {
                        Some(found) => Some(String::from(found.id.as_str())),
                        None => {
                            let names: Vec<&str> =
                                folders.iter().map(|f| f.name.as_str()).collect();
                            return Err(format!(
                                "There is no folder “{name}”. The folders: {}. Leave `folder` out for the top level.",
                                names.join(", ")
                            ));
                        }
                    }
                }
            };
            let new = json!({ "title": title, "body": body, "folder_id": folder_id });
            let note: Note = answered(core("POST", "/api/runner/lore/notes", Some(&new))?)?;
            let summary = &note.summary;
            Ok(format!(
                "Added “{}” (id {}, version {}).",
                summary.title,
                summary.id.as_str(),
                summary.version
            ))
        }
    }
}

/// A save that clashed: both texts, so the agent merges and writes again.
fn conflict(clash: &NoteConflict) -> String {
    let head = &clash.conflict.head;
    let who = head.summary.updated_by.as_deref().unwrap_or("someone");
    let mut text = format!(
        "{} Nothing was saved.\n\nThe note now (version {}, saved by {who}):\n<<<\n{}\n>>>\n\nYour text:\n<<<\n{}\n>>>\n",
        clash.error.message, head.summary.version, head.body, clash.conflict.yours
    );
    if let Some(title) = &clash.conflict.title {
        text.push_str(&format!(
            "\nThe title is now “{}”; you sent “{}”.\n",
            title.head, title.yours
        ));
    }
    text.push_str(&format!(
        "\nMerge both into one text and call notes_write again with base_version {}.",
        head.summary.version
    ));
    text
}
