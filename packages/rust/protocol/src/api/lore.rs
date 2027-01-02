//! Lore notes, their folders and versions, as the REST API under `/api/lore` shows them. Events
//! (`note.*`, `note_folder.*`) carry ids and titles only, never a body.
//!
//! A note's text is the owner's: the types that hold a body or a line of it print only sizes in
//! `Debug`, so a log line or a panic message never carries one.

use std::fmt;

use jiff::Timestamp;
use jiff::civil::Date;
use serde::{Deserialize, Serialize};

use super::ErrorBody;
use crate::ids::{DeviceId, NoteFolderId, NoteId, SessionId};

/// The most bytes a note's body holds.
pub const MAX_NOTE_BODY: usize = 1_000_000;
/// The most characters a note's title holds.
pub const MAX_NOTE_TITLE: usize = 200;
/// The longest search (`q`).
pub const MAX_QUERY: usize = 200;
/// The longest note or folder id a request may name.
pub const MAX_ID: usize = 64;
/// The longest folder name.
pub const MAX_FOLDER_NAME: usize = 100;

/// A folder of notes (`GET /api/lore/folders`). One level: no folders inside.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct NoteFolder {
    /// Its id.
    pub id: NoteFolderId,
    /// Unique among live folders, in any case.
    pub name: String,
    /// One of the two folders Core seeds; `None` for an ordinary folder.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kind: Option<FolderKind>,
    /// Ascending.
    pub position: i32,
    /// Its live notes.
    pub note_count: u32,
    /// When it was made.
    pub created_at: Timestamp,
}

/// The folders Core seeds, which can't be deleted.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FolderKind {
    /// The today notes.
    Daily,
    /// The templates: its notes are the New Note menu.
    Templates,
    /// A kind this build does not know, kept as sent.
    #[serde(untagged)]
    Other(String),
}

/// A note without its body: lists, search hits and links.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct NoteSummary {
    /// Its id.
    pub id: NoteId,
    /// Its folder; `None` for none.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub folder_id: Option<NoteFolderId>,
    /// Not unique: a link goes to the newest-changed live note of that title.
    pub title: String,
    /// The first lines of text after the first heading, without Markdown markers.
    pub preview: String,
    /// Pinned in the drawer.
    pub pinned: bool,
    /// The newest version's `n`, sent back as `base_version`.
    pub version: u64,
    /// Words in the body.
    pub word_count: u32,
    /// Its checklist; `None` when it has none.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tasks: Option<NoteTasks>,
    /// Live notes that link here.
    pub linked_count: u32,
    /// Only on a today note: its day.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub day: Option<Date>,
    /// The device that saved the newest version, by name.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub updated_by: Option<String>,
    /// When it was made.
    pub created_at: Timestamp,
    /// When it last changed.
    pub updated_at: Timestamp,
    /// In Trash since.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub deleted_at: Option<Timestamp>,
}

/// A note's checklist: its `- [ ]` and `- [x]` lines.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct NoteTasks {
    /// Ticked.
    pub done: u32,
    /// All of them.
    pub total: u32,
}

/// A note with its body (`GET /api/lore/notes/{id}`, and every write's answer).
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct Note {
    /// Everything but the body.
    #[serde(flatten)]
    pub summary: NoteSummary,
    /// Markdown, `\n` line endings.
    pub body: String,
    /// Its wikilinks in order, each title once.
    #[serde(default)]
    pub links_out: Vec<NoteLink>,
    /// Only in a save's answer, when Core merged another device's changes into it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub merged_from: Option<MergedFrom>,
}

/// One wikilink of a note.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NoteLink {
    /// As written.
    pub title: String,
    /// The live note it opens; `None` when there is none yet.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub note_id: Option<NoteId>,
}

/// Whose changes a save merged in.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MergedFrom {
    /// The version merged with: the newest before this save.
    pub version: u64,
    /// The device that saved the newest version merged with, by name (the latest by, when
    /// several devices saved since the base).
    pub device: String,
    /// When it was made.
    pub at: Timestamp,
    /// How many of its lines came in.
    pub lines: u32,
    /// The heading above the first of them.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub section: Option<String>,
}

/// The 409 of a save whose lines overlap another device's: an error with the conflict beside it.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct NoteConflict {
    /// `conflict`, with a sentence.
    pub error: ErrorBody,
    /// Both sides.
    pub conflict: Conflict,
}

/// Both sides of an overlapping save. Nothing was saved.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct Conflict {
    /// As sent.
    pub base_version: u64,
    /// The note as it is now, with its body.
    pub head: Note,
    /// The body as sent.
    pub yours: String,
    /// Where both sides changed the same lines, in order; empty when only the title clashed.
    pub regions: Vec<ConflictRegion>,
    /// Both sides renamed the note, differently.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<TitleConflict>,
}

/// A rename on both sides.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TitleConflict {
    /// The title at the base.
    pub base: String,
    /// The title now.
    pub head: String,
    /// The title as sent.
    pub yours: String,
}

/// Lines both sides changed.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConflictRegion {
    /// Where it starts in the head's body, from 1.
    pub line: u32,
    /// The lines as they were at the base.
    pub base: String,
    /// Those lines now.
    pub head: String,
    /// Those lines as sent.
    pub yours: String,
}

/// One saved version of a note (`GET /api/lore/notes/{id}/versions`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct NoteVersion {
    /// 1 is the first.
    pub n: u64,
    /// When it was saved.
    pub at: Timestamp,
    /// The device that saved it, by name as it was then.
    pub device: String,
    /// `None` when that device is gone.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device_id: Option<DeviceId>,
    /// The AI Session that saved it; `None` for a person's save, and when the session is gone.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub session_id: Option<SessionId>,
    /// How it came to be.
    pub kind: VersionKind,
    /// The title then.
    pub title: String,
    /// Against the version before.
    pub words_added: u32,
    /// Against the version before.
    pub words_removed: u32,
}

/// How a version came to be.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum VersionKind {
    /// The note was made.
    Created,
    /// A save.
    Edited,
    /// A save Core merged with another device's.
    Merged,
    /// An old version put back.
    Restored,
    /// A kind this build does not know, kept as sent.
    #[serde(untagged)]
    Other(String),
}

/// A version with its body (`GET /api/lore/notes/{id}/versions/{n}`).
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct NoteVersionBody {
    /// Everything but the body.
    #[serde(flatten)]
    pub version: NoteVersion,
    /// The body then.
    pub body: String,
}

/// A search hit, a backlink or a mention.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct NoteHit {
    /// The note.
    pub note: NoteSummary,
    /// The one line that matched best, cut to about 200 characters.
    pub snippet: String,
    /// What matched: `[start, end)` in UTF-16 code units of `snippet`.
    #[serde(default)]
    pub ranges: Vec<[u32; 2]>,
}

/// `GET /api/lore/notes/{id}/links`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct NoteLinks {
    /// Notes with a `[[link]]` here.
    pub linked: Vec<NoteHit>,
    /// Notes whose text holds the title without linking it.
    pub mentioned: Vec<NoteHit>,
}

/// `DELETE /api/lore/trash`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct TrashEmptied {
    /// Notes deleted forever.
    pub deleted: u32,
}

/// The data of a `note.*` event: never a body.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NoteRef {
    /// The note.
    pub id: NoteId,
    /// Its title.
    pub title: String,
    /// Its folder.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub folder_id: Option<NoteFolderId>,
    /// Its newest version.
    pub version: u64,
    /// The saving device's name, on `note.created` and `note.updated`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device: Option<String>,
}

/// A text in `Debug`: its size only.
struct Size<'a>(&'a str);

impl fmt::Debug for Size<'_> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "<{} bytes>", self.0.len())
    }
}

impl fmt::Debug for Note {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Note")
            .field("id", &self.summary.id)
            .field("version", &self.summary.version)
            .field("body", &Size(&self.body))
            .field("links_out", &self.links_out.len())
            .field("merged_from", &self.merged_from.is_some())
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for NoteConflict {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("NoteConflict")
            .field("code", &self.error.code)
            .field("conflict", &self.conflict)
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for Conflict {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Conflict")
            .field("base_version", &self.base_version)
            .field("head", &self.head)
            .field("yours", &Size(&self.yours))
            .field("regions", &self.regions)
            .field("title", &self.title.is_some())
            .finish()
    }
}

impl fmt::Debug for ConflictRegion {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ConflictRegion")
            .field("line", &self.line)
            .field("base", &Size(&self.base))
            .field("head", &Size(&self.head))
            .field("yours", &Size(&self.yours))
            .finish()
    }
}

impl fmt::Debug for NoteVersionBody {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("NoteVersionBody")
            .field("n", &self.version.n)
            .field("body", &Size(&self.body))
            .finish_non_exhaustive()
    }
}

impl fmt::Debug for NoteHit {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("NoteHit")
            .field("note", &self.note.id)
            .field("snippet", &Size(&self.snippet))
            .field("ranges", &self.ranges)
            .finish()
    }
}

/// Lore's settings kept in Core (`GET /api/lore/settings`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LoreSettings {
    /// AI Sessions can search, read and write notes (the tools of `ainkrad mcp`).
    pub ai_access: bool,
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn a_note_reads_flat_and_keeps_unknown_kinds() {
        let note: Note = serde_json::from_value(json!({
            "id": "not_1", "title": "Plan", "preview": "", "pinned": false, "version": 2,
            "word_count": 0, "linked_count": 0, "day": "2026-12-19",
            "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-19T10:00:00Z",
            "body": "# Plan\n", "links_out": [{ "title": "Soup" }]
        }))
        .unwrap();
        assert_eq!(note.summary.version, 2);
        assert_eq!(
            note.summary.day.map(|d| d.to_string()).as_deref(),
            Some("2026-12-19")
        );
        assert_eq!(note.links_out[0].note_id, None);
        let back = serde_json::to_value(&note).unwrap();
        assert_eq!(back["title"], "Plan");
        assert!(back.get("merged_from").is_none());
        let kind: FolderKind = serde_json::from_value(json!("archive")).unwrap();
        assert_eq!(kind, FolderKind::Other("archive".into()));
        let hit: NoteHit = serde_json::from_value(json!({
            "note": back, "snippet": "x", "ranges": [[0, 1]]
        }))
        .unwrap();
        assert_eq!(hit.ranges, vec![[0, 1]]);
    }

    #[test]
    fn bodies_never_show_in_debug() {
        let note: Note = serde_json::from_value(json!({
            "id": "not_1", "title": "Plan", "preview": "", "pinned": false, "version": 2,
            "word_count": 1, "linked_count": 0,
            "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-19T10:00:00Z",
            "body": "secret\n", "links_out": []
        }))
        .unwrap();
        let conflict = NoteConflict {
            error: super::super::ErrorBody {
                code: super::super::ErrorCode::Conflict,
                message: "x".into(),
                fields: None,
            },
            conflict: Conflict {
                base_version: 1,
                head: note.clone(),
                yours: "secret".into(),
                regions: vec![ConflictRegion {
                    line: 1,
                    base: "secret".into(),
                    head: "secret".into(),
                    yours: "secret".into(),
                }],
                title: None,
            },
        };
        let hit = NoteHit {
            note: note.summary.clone(),
            snippet: "secret".into(),
            ranges: vec![],
        };
        let shown = format!("{note:?} {conflict:?} {hit:?}");
        assert!(!shown.contains("secret"), "{shown}");
    }
}
