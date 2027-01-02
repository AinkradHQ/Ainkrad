//! Decisions (contracts §Decisions): what Core chose by itself, among which options, and why.

pub use ainkrad_decide::{Candidate as DecisionCandidate, Score as DecisionScore};
use jiff::Timestamp;
use serde::{Deserialize, Serialize};

use crate::ids::{DeciderId, DecisionId};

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
    /// Only for a kind whose question can be put to a model: the model it has, if any.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<KindModel>,
}

/// The decision model of a kind that can have one.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct KindModel {
    /// The decider it is put to. Absent: none, the kind's rules decide alone.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub decider: Option<DeciderId>,
    /// Its answer decides. False: it is asked beside the rules, and its answer is only recorded.
    #[serde(default)]
    pub live: bool,
    /// How it did on the kind's test cases when it was last tried on them.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tried: Option<Tally>,
    /// How its recorded answers compare with the person's own.
    #[serde(default)]
    pub agreed: Tally,
    /// The share of the test cases, in percent, it must get right before its answer decides.
    pub pass: u8,
}

/// So many right, of so many.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Tally {
    /// How many were right.
    pub right: u32,
    /// Of how many.
    pub of: u32,
}

/// Whether Core may act by itself at all, and how much it may ask decision models in a day
/// (`GET /api/autonomy`).
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Autonomy {
    /// Paused: every kind set to act asks instead. The levels are kept.
    pub paused: bool,
    /// The most questions a day put to decision models.
    pub daily: u32,
    /// The most US dollars a day spent on them, as far as they report their cost.
    pub budget_usd: f64,
    /// How many questions they were asked today.
    pub asked: u32,
    /// What they reported as cost today, in US dollars.
    pub spent_usd: f64,
    /// Away: the person isn't there to answer. Only then is a session's request answered for
    /// them, and only by a kind that acts.
    pub away: bool,
    /// Who turned Away on.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub away_by: Option<AwayBy>,
    /// Since when they are away.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub away_since: Option<Timestamp>,
    /// Minutes without a key or pointer before an app turns Away on; 0: never.
    pub away_after: u32,
    /// Edits inside a session's folder are answered while away.
    pub away_edits: bool,
    /// Refusals in a row after which a session's requests all wait for the person.
    pub away_stop: u32,
    /// The percent right a kind must be counted on for before it may act: 95, 90 or 80. A
    /// session's requests always need 95.
    #[serde(default = "target")]
    pub target: u8,
}

fn target() -> u8 {
    95
}

/// Who turned Away on.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AwayBy {
    /// The person, by hand.
    You,
    /// An app, after no key or pointer for a while: the first one turns it off again.
    Idle,
}

/// How a decision model is asked.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DeciderShape {
    /// The typed-decision API: `{model, state, questions}` in, `answers` out, a bearer key.
    State,
    /// The same with the state as text under `input`, and the key in `x-goog-api-key`.
    Input,
    /// An OpenAI chat API, told to answer yes or no.
    Chat,
}

/// A decision model in the catalog (`GET /api/deciders`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Decider {
    /// Its id.
    pub id: DeciderId,
    /// What the person calls it.
    pub name: String,
    /// How it is asked.
    pub shape: DeciderShape,
    /// Where a question is posted to.
    pub address: String,
    /// The model named in each request: one version, never a `latest` alias.
    pub model: String,
    /// Whether a key is saved for it. The key itself is never returned.
    pub key_set: bool,
    /// Why its last call failed, until one works.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub failed: Option<String>,
}

/// What one test question gave (`POST /api/deciders/{id}/test`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeciderTest {
    /// It answered, and answered right.
    pub ok: bool,
    /// How long it took, in milliseconds.
    pub ms: u64,
    /// Why not, when it is not ok.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub failed: Option<String>,
}

/// What a decision model said about one decision.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DecisionModel {
    /// The decider's name when it was asked.
    pub name: String,
    /// The model it ran as.
    pub model: String,
    /// How sure it was of yes, in percent.
    pub yes: u8,
    /// Its answer decided. False: it was only recorded.
    pub live: bool,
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
    /// Who chose: `rules` (Core's rules and scores), `model` (the rules with a decision model's
    /// answer) or `human` (the person asked for it).
    pub decider: String,
    /// What the kind's decision model said, when one was asked.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<DecisionModel>,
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
    /// A session's request to run a command: that command, on one line, as its request showed
    /// it. Absent for every other decision.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub about: Option<String>,
    /// At watch: whether the code from before chose the same.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agrees: Option<bool>,
    /// At watch: what the code from before chose.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub expected: Option<String>,
}
