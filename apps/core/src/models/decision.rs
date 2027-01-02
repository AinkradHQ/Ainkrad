use ainkrad_decide::Candidate;
use ainkrad_protocol::api;
use laravel::db::Json;
use laravel::model::model;
use laravel::prelude::*;
use laravel::time::Timestamp;
use serde::{Deserialize, Serialize};

use crate::decisions::model::Judged;

/// The most characters of a request's command that go out with its decision.
const ABOUT: usize = 200;

/// How much a kind of decision may do without the person. Stored as its snake_case name.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize, Enum)]
#[serde(rename_all = "snake_case")]
pub enum Level {
    #[default]
    Watch,
    Suggest,
    Act,
}

impl From<Level> for api::DecisionLevel {
    fn from(level: Level) -> Self {
        match level {
            Level::Watch => Self::Watch,
            Level::Suggest => Self::Suggest,
            Level::Act => Self::Act,
        }
    }
}

/// How a decision was put to the person. Stored as its snake_case name.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Enum)]
#[serde(rename_all = "snake_case")]
pub enum Ask {
    Suggest,
    Blind,
    Spot,
}

impl Ask {
    /// What the decision is for waits for the answer.
    pub fn holds(self) -> bool {
        self != Self::Spot
    }
}

impl From<Ask> for api::DecisionAsk {
    fn from(ask: Ask) -> Self {
        match ask {
            Ask::Suggest => Self::Suggest,
            Ask::Blind => Self::Blind,
            Ask::Spot => Self::Spot,
        }
    }
}

/// One decision Core made. Written only by [`crate::decisions::record`].
#[model]
pub struct Decision {
    #[key]
    pub id: String,
    pub kind: String,
    pub subject: Option<String>,
    pub level: Level,
    pub decider: String,
    pub rules: i32,
    #[serde(skip)]
    pub facts: serde_json::Value,
    pub candidates: Json<Vec<Candidate>>,
    pub chosen: Option<String>,
    pub pick: Option<String>,
    pub blocked: Option<String>,
    pub expected: Option<String>,
    pub agrees: Option<bool>,
    pub asked: Option<Ask>,
    pub open: bool,
    pub answer: Option<String>,
    pub answered_at: Option<Timestamp>,
    pub correct: Option<bool>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

impl Decision {
    /// The decision as the API shows it: without its facts, which can name private things. The
    /// one that goes along is a request's command, which its request showed already.
    pub fn to_api(&self) -> api::Decision {
        api::Decision {
            id: self.id.clone().into(),
            at: self.created_at,
            kind: self.kind.clone(),
            subject: self.subject.clone(),
            level: self.level.into(),
            decider: self.decider.clone(),
            model: serde_json::from_value::<Judged>(self.facts["model"].clone())
                .ok()
                .map(|judged| judged.to_api()),
            chosen: self.chosen.clone(),
            blocked: self.blocked.clone(),
            candidates: self.candidates.0.clone(),
            agrees: self.agrees,
            expected: self.expected.clone(),
            pick: self.pick.clone(),
            asked: self.asked.map(Into::into),
            open: self.open,
            answer: self.answer.clone(),
            right: self.correct,
            about: self.command(),
        }
    }

    /// The command a session's request was for, on one line.
    fn command(&self) -> Option<String> {
        let command = (self.facts["command"].as_str())
            .filter(|_| self.kind == crate::decisions::permission::KIND.id)?;
        let line = command.lines().next().unwrap_or_default();
        Some(line.chars().take(ABOUT).collect())
    }
}
