//! The Brain (contracts §Brain): the record of what was said in AI Sessions.

use jiff::Timestamp;
use jiff::civil::Date;
use serde::{Deserialize, Serialize};

use crate::ids::{ProjectId, SessionId};

/// Where a piece of the record came from. Only what the person typed can become a rule.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RecordOrigin {
    /// What the person wrote in a prompt.
    Typed,
    /// What the person pasted into a prompt: someone else's words, a log, code.
    Pasted,
    /// A message the agent wrote.
    Agent,
    /// A tool call: its title, like the command it ran, and the start of what it answered.
    Tool,
    /// A tool call that read a file.
    File,
    /// A tool call that fetched from the web.
    Fetched,
}

impl RecordOrigin {
    /// Its name in the API and the database.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Typed => "typed",
            Self::Pasted => "pasted",
            Self::Agent => "agent",
            Self::Tool => "tool",
            Self::File => "file",
            Self::Fetched => "fetched",
        }
    }
}

/// One match of `GET /api/brain/record`: a message of an AI Session.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct RecordHit {
    /// The session it was said in.
    pub session_id: SessionId,
    /// That session's title.
    pub session_title: String,
    /// Its project.
    pub project_id: ProjectId,
    /// Where the message starts in the session's history.
    pub seq: u64,
    /// When it was said.
    pub at: Timestamp,
    /// Who said it.
    pub origin: RecordOrigin,
    /// The part that matched, on one line.
    pub snippet: String,
    /// What matched: `[start, end)` in UTF-16 code units of `snippet`.
    #[serde(default)]
    pub ranges: Vec<[u32; 2]>,
}

/// `GET /api/brain`: how much the record holds and how it is searched.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BrainStatus {
    /// Messages in the record.
    pub messages: u64,
    /// Those the local model has read, so a search finds them by what they mean. Tool calls are
    /// never among them: they are found by their words.
    pub embedded: u64,
    /// The local model, like `multilingual-e5-small`; `None` while search goes by words only
    /// (the model is still loading, or the server's Postgres has no pgvector).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    /// The last weeks with a prompt in them, newest first.
    pub weeks: Vec<RecordWeek>,
}

/// A week of prompts, and how many of them said again what an earlier session's did.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct RecordWeek {
    /// Its Monday (UTC).
    pub week: Date,
    /// Prompts the person typed.
    pub typed: u64,
    /// Those of five words or more that say the same as a prompt of an earlier session.
    pub repeated: u64,
}
