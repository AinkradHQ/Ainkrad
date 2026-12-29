//! The Brain (contracts §Brain): the record of what was said in AI Sessions.

use jiff::Timestamp;
use serde::{Deserialize, Serialize};

use crate::ids::{ProjectId, SessionId};

/// Where a piece of the record came from. Only what the person typed can become a rule.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RecordOrigin {
    /// A prompt the person sent.
    Typed,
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
