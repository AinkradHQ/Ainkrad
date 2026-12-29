//! Decisions (contracts §Decisions): what Core chose by itself, among which options, and why.

pub use ainkrad_decide::{Candidate as DecisionCandidate, Score as DecisionScore};
use jiff::Timestamp;
use serde::{Deserialize, Serialize};

use crate::ids::DecisionId;

/// How much a kind of decision may do without the person.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DecisionLevel {
    /// The code from before still chooses; the decision is made beside it and recorded.
    Watch,
    /// The person is asked when there is more than one option, with or without the pick shown.
    Suggest,
    /// The decision is what happens. Some still go to the person afterwards as a spot check.
    Act,
}

/// How a decision was put to the person.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DecisionAsk {
    /// With the pick shown. What it is for waits for the answer.
    Suggest,
    /// Without the pick, so the answer is the person's own. What it is for waits for the answer.
    Blind,
    /// After it was acted on, without the pick. Nothing waits.
    Spot,
}

/// What the checked decisions of a kind say, under its rules as they are now. A decision is
/// checked when the person chose without seeing the pick, or changed a pick they were shown.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DecisionEvidence {
    /// How many decisions were checked.
    pub checked: u32,
    /// How many of them the person chose the same.
    pub right: u32,
    /// The percent right the kind can be counted on for (the 95% lower bound), rounded down.
    pub at_least: u8,
    /// Checked because the person asked for an option themselves.
    pub watched: u32,
    /// Checked as blind suggestions.
    pub blind: u32,
    /// Checked as spot checks after acting.
    pub spot: u32,
    /// The checked decisions a kind needs before it may act.
    pub needed: u32,
    /// The percent [`Self::at_least`] must reach before it may act.
    pub target: u8,
    /// Whether the kind may be set to act.
    pub ready: bool,
}

/// When and why Core took a kind back from acting.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DecisionBack {
    /// When.
    pub at: Timestamp,
    /// Why, in a sentence.
    pub why: String,
}

/// A kind of decision and how far it is trusted (`GET /api/decision-kinds`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DecisionKind {
    /// Like `session.machine`.
    pub id: String,
    /// What it decides, for people.
    pub title: String,
    /// The level the person set. While autonomy is paused, `act` runs as `suggest`.
    pub level: DecisionLevel,
    /// What its checked decisions say.
    pub evidence: DecisionEvidence,
    /// While it acts, one decision in this many goes to the person as a spot check.
    pub spot_in: u32,
    /// Set after Core took it back from acting, until the person sets a level again.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub back: Option<DecisionBack>,
}

/// Whether Core may act by itself at all (`GET /api/autonomy`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Autonomy {
    /// Paused: every kind set to act asks instead. The levels are kept.
    pub paused: bool,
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
    /// The level its kind had when it was made.
    pub level: DecisionLevel,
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
    /// What Core's own rules picked. Differs from [`Self::chosen`] when the person chose another.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pick: Option<String>,
    /// How it was put to the person, when it was.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub asked: Option<DecisionAsk>,
    /// It waits for the person's answer.
    #[serde(default)]
    pub open: bool,
    /// What the person answered.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub answer: Option<String>,
    /// Checked: whether the person chose the same as [`Self::pick`]. Absent: not checked.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub right: Option<bool>,
    /// At watch: whether the code from before chose the same.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agrees: Option<bool>,
    /// At watch: what the code from before chose.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub expected: Option<String>,
}
