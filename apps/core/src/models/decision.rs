use ainkrad_decide::Candidate;
use ainkrad_protocol::api;
use laravel::db::Json;
use laravel::model::model;
use laravel::prelude::*;
use laravel::time::Timestamp;
use serde::{Deserialize, Serialize};

/// How a kind of decision runs. Stored as `shadow` or `live`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Enum)]
#[serde(rename_all = "snake_case")]
pub enum Mode {
    Shadow,
    Live,
}

impl From<Mode> for api::DecisionMode {
    fn from(mode: Mode) -> Self {
        match mode {
            Mode::Shadow => Self::Shadow,
            Mode::Live => Self::Live,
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
    pub mode: Mode,
    pub decider: String,
    pub rules: i32,
    #[serde(skip)]
    pub facts: serde_json::Value,
    pub candidates: Json<Vec<Candidate>>,
    pub chosen: Option<String>,
    pub blocked: Option<String>,
    pub expected: Option<String>,
    pub agrees: Option<bool>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

impl Decision {
    /// The decision as the API shows it: without its facts, which can name private things.
    pub fn to_api(&self) -> api::Decision {
        api::Decision {
            id: self.id.clone().into(),
            at: self.created_at,
            kind: self.kind.clone(),
            subject: self.subject.clone(),
            mode: self.mode.into(),
            decider: self.decider.clone(),
            chosen: self.chosen.clone(),
            blocked: self.blocked.clone(),
            candidates: self.candidates.0.clone(),
            agrees: self.agrees,
            expected: self.expected.clone(),
        }
    }
}
