//! The Brain (contracts §Brain): the record of what was said in AI Sessions, and the memories a
//! session is told before its first prompt.

use jiff::Timestamp;
use jiff::civil::Date;
use serde::{Deserialize, Serialize};

use crate::ids::{MemoryId, ProjectId, SessionId, SuggestionId};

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

/// What a memory is. A session is told them in this order.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MemoryKind {
    /// Something to always or never do.
    Rule,
    /// How the person likes things done.
    Preference,
    /// The steps to do something here.
    Procedure,
    /// Something decided, with its reason.
    Decision,
    /// Something true that the repo doesn't say.
    Fact,
}

impl MemoryKind {
    /// Every kind, in the order a session is told them.
    pub const ALL: [Self; 5] = [
        Self::Rule,
        Self::Preference,
        Self::Procedure,
        Self::Decision,
        Self::Fact,
    ];

    /// Its name in the API and the database.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Rule => "rule",
            Self::Preference => "preference",
            Self::Procedure => "procedure",
            Self::Decision => "decision",
            Self::Fact => "fact",
        }
    }

    /// The kind of that name.
    pub fn named(name: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|kind| kind.as_str() == name)
    }
}

/// How a memory was saved.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MemoryVia {
    /// Added in an app.
    App,
    /// Added with `ainkrad brain remember`.
    Cli,
    /// The person typed "remember: …" in an AI Session.
    Session,
    /// The Brain proposed it from what the person typed; they kept it, or it was saved for them.
    Suggested,
}

impl MemoryVia {
    /// Every way a memory is saved.
    pub const ALL: [Self; 4] = [Self::App, Self::Cli, Self::Session, Self::Suggested];

    /// Its name in the API and the database.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::App => "app",
            Self::Cli => "cli",
            Self::Session => "session",
            Self::Suggested => "suggested",
        }
    }

    /// The way of that name.
    pub fn named(name: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|via| via.as_str() == name)
    }
}

/// The prompt a memory was saved from.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MemorySource {
    /// The session it was typed in.
    pub session_id: SessionId,
    /// That session's title.
    pub session_title: String,
    /// Where the prompt is in the session's history.
    pub seq: u64,
}

/// What a memory said before it was changed.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MemoryVersion {
    /// The sentence it was.
    pub body: String,
    /// Its reason then.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub why: Option<String>,
    /// When it was replaced.
    pub until: Timestamp,
}

/// Why a memory needs a recheck: a file its words name was changed in an AI Session.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MemoryRecheck {
    /// The file, as the memory names it.
    pub file: String,
    /// When it changed, by its machine's clock.
    pub at: Timestamp,
}

/// One thing the Brain knows: a sentence a session is told before its first prompt.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Memory {
    /// Stays the same when the memory is changed.
    pub id: MemoryId,
    /// What it is.
    pub kind: MemoryKind,
    /// The sentence.
    pub body: String,
    /// The reason for it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub why: Option<String>,
    /// The project whose sessions are told it; `None` for every session.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub project_id: Option<ProjectId>,
    /// How it was saved.
    pub via: MemoryVia,
    /// The prompt it was saved from, while that session exists.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source: Option<MemorySource>,
    /// How many sessions were told it.
    pub given: u64,
    /// When a session was last told it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_given_at: Option<Timestamp>,
    /// How often the person said it again, or said it still holds.
    pub confirmed: u64,
    /// How many sessions had a prompt it was told with, because it bore on what was asked.
    #[serde(default)]
    pub matched: u64,
    /// Set once it is archived: no session is told it. One the Brain proposed is archived when it
    /// bore on no prompt of many sessions; standing by it, in words sent as typed, brings it back.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub archived_at: Option<Timestamp>,
    /// Set while it waits for the person to look at it again; sessions are told it with its date.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub recheck: Option<MemoryRecheck>,
    /// The memory for every project that its own project's sessions are told this in place of,
    /// as that one says now.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub instead_of: Option<String>,
    /// When it was first saved.
    pub created_at: Timestamp,
    /// When the person last changed or confirmed it.
    pub updated_at: Timestamp,
    /// What it said before, newest first.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub history: Vec<MemoryVersion>,
    /// It is its project's note: how the project works, on several lines.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub note: bool,
}

/// What saving, changing or deleting a memory answers, and what the `memory.changed` event
/// carries.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MemoryChanged {
    /// The memory as it is now; `None` once deleted.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub memory: Option<Memory>,
    /// The change, for `POST /api/brain/changes/{change}/undo`. 0 in the event of a memory that
    /// now needs a recheck or was confirmed: nothing to undo.
    pub change: u64,
}

/// `GET /api/brain/brief`: what a new session is told before its first prompt.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Brief {
    /// The notes, as the agent reads them.
    pub text: String,
    /// The memories in it.
    pub memories: u64,
    /// Those that didn't fit on the page.
    pub left_out: u64,
    /// The words of its memories, the project's note apart.
    pub words: u64,
    /// The most words of memories a page holds.
    pub page: u64,
    /// Ainkrad's own rules, word for word as a new session's machine tells its agent: how to
    /// branch and commit, to share its plan, to say when it stops short.
    #[serde(default)]
    pub rules: String,
    /// The words of the project's note in it; they take none of the page.
    #[serde(default)]
    pub note_words: u64,
}

/// Why the Brain thinks something the person typed lasts.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SuggestionSignal {
    /// They said the same in an earlier session.
    Repeat,
    /// They asked for it to be remembered, in words looser than "remember: …".
    Remember,
    /// They corrected the agent.
    Correction,
}

impl SuggestionSignal {
    /// Every signal.
    pub const ALL: [Self; 3] = [Self::Repeat, Self::Remember, Self::Correction];

    /// Its name in the API and the database.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Repeat => "repeat",
            Self::Remember => "remember",
            Self::Correction => "correction",
        }
    }

    /// The signal of that name.
    pub fn named(name: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|signal| signal.as_str() == name)
    }
}

/// Where a suggestion is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SuggestionState {
    /// The person hasn't answered its decision yet.
    Waiting,
    /// It became a memory.
    Kept,
    /// The person said no: the same lesson isn't proposed again.
    Skipped,
    /// Nobody answered in time, or nobody was asked.
    Expired,
}

impl SuggestionState {
    /// Every state.
    pub const ALL: [Self; 4] = [Self::Waiting, Self::Kept, Self::Skipped, Self::Expired];

    /// Its name in the API and the database.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Waiting => "waiting",
            Self::Kept => "kept",
            Self::Skipped => "skipped",
            Self::Expired => "expired",
        }
    }

    /// The state of that name.
    pub fn named(name: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|state| state.as_str() == name)
    }
}

/// A lesson the Brain proposed to keep (`GET /api/brain/suggestions`). Its id is the `subject`
/// of its `brain.keep` decision.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Suggestion {
    /// Its id.
    pub id: SuggestionId,
    /// When it was written.
    pub at: Timestamp,
    /// What the memory would be.
    pub kind: MemoryKind,
    /// The sentence, written by the writer model from what the person typed.
    pub body: String,
    /// The person's own reason, when they gave one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub why: Option<String>,
    /// The project whose sessions would be told it: the one it was said in.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub project_id: Option<ProjectId>,
    /// Why it is proposed.
    pub signal: SuggestionSignal,
    /// Whether it still waits for an answer, and what came of it.
    pub state: SuggestionState,
    /// The prompt it was written from, while that session exists.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source: Option<MemorySource>,
    /// The memory it would replace, as that one says now.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub replaces: Option<String>,
    /// The memory for every project it would be told in place of in its project, as that one
    /// says now: that one stays for the other projects.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub instead_of: Option<String>,
}

/// The model that writes the Brain's suggestions and picks the memories for a prompt
/// (`GET /api/brain/writer`): any server that speaks the OpenAI chat API. Never its key.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BrainWriter {
    /// Where it is, like `https://openrouter.ai/api/v1`. Empty: no writer, nothing is proposed.
    pub address: String,
    /// The model's name there.
    pub model: String,
    /// A key is saved for it.
    pub key_set: bool,
    /// The most turns a day it is given to word a lesson.
    pub daily: u32,
    /// The most prompts a day it picks memories for; 0: none.
    #[serde(default)]
    pub picks: u32,
    /// Why its last call for a lesson failed, else its last pick, each until one of its kind works.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub failed: Option<String>,
    /// Why no lesson is looked for right now, as a sentence for the person.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub idle: Option<String>,
}
