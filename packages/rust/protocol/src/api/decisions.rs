//! Decisions (contracts §Decisions): what Core chose by itself, among which options, and why.

pub use ainkrad_decide::{Candidate as DecisionCandidate, Score as DecisionScore};
use jiff::Timestamp;
use serde::{Deserialize, Serialize};

use crate::ids::DecisionId;

/// How a kind of decision runs.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DecisionMode {
    /// The code from before still chooses; the decision is made beside it and recorded with
    /// whether the two agree.
    Shadow,
    /// The decision is what happens.
    Live,
}

/// A kind of decision and how it runs (`GET /api/decision-kinds`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DecisionKind {
    /// Like `session.machine`.
    pub id: String,
    /// What it decides, for people.
    pub title: String,
    /// How it runs now.
    pub mode: DecisionMode,
}

/// One decision as it was made (`GET /api/decisions`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Decision {
    /// Its id.
    pub id: DecisionId,
    /// When it was made.
    pub at: Timestamp,
    /// A [`DecisionKind::id`].
    pub kind: String,
    /// What it was made for, like the AI Session's id.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub subject: Option<String>,
    /// How its kind ran when it was made.
    pub mode: DecisionMode,
    /// Who chose: `rules` (Core's rules and scores) or `human` (the person asked for it).
    pub decider: String,
    /// The chosen candidate's id. Absent: every option was ruled out ([`Self::blocked`]).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub chosen: Option<String>,
    /// Why nothing could be chosen.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub blocked: Option<String>,
    /// Every option in the order it was considered, with why it lost or how it scored.
    pub candidates: Vec<DecisionCandidate>,
    /// In shadow: whether the code from before chose the same.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agrees: Option<bool>,
    /// In shadow: what the code from before chose.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub expected: Option<String>,
}
