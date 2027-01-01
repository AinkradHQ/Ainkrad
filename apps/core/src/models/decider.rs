use ainkrad_protocol::api;
use laravel::crypt::Encrypted;
use laravel::model::model;
use laravel::prelude::*;
use laravel::time::Timestamp;
use serde::{Deserialize, Serialize};

/// How a decision model is asked. Stored as its snake_case name.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Enum)]
#[serde(rename_all = "snake_case")]
pub enum Shape {
    /// The typed-decision API: `state` and `questions` in, `answers` out.
    State,
    /// The same with the state as text under `input`, and the key in `x-goog-api-key`.
    Input,
    /// An OpenAI chat API, told to answer yes or no.
    Chat,
}

impl From<Shape> for api::DeciderShape {
    fn from(shape: Shape) -> Self {
        match shape {
            Shape::State => Self::State,
            Shape::Input => Self::Input,
            Shape::Chat => Self::Chat,
        }
    }
}

/// A decision model in the catalog. Its key never leaves Core.
#[model]
pub struct Decider {
    #[key]
    pub id: String,
    pub name: String,
    pub shape: Shape,
    pub address: String,
    pub model: String,
    #[serde(skip)]
    pub key: Option<Encrypted<String>>,
    /// Why its last call failed; `None` once one works.
    pub failed: Option<String>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

impl Decider {
    pub fn to_api(&self) -> api::Decider {
        api::Decider {
            id: self.id.clone().into(),
            name: self.name.clone(),
            shape: self.shape.into(),
            address: self.address.clone(),
            model: self.model.clone(),
            key_set: self.key.is_some(),
            failed: self.failed.clone(),
        }
    }
}
