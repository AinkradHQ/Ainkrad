use ainkrad_protocol::api;
use laravel::db::Json;
use laravel::model::model;
use laravel::prelude::*;
use laravel::time::Timestamp;
use serde::{Deserialize, Serialize};

/// Where a terminal is (contracts §Terminals).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Enum)]
#[serde(rename_all = "snake_case")]
pub enum TermState {
    Running,
    MachineOffline,
    Ended,
}

/// Why a terminal ended.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Enum)]
#[serde(rename_all = "snake_case")]
pub enum EndReason {
    Exited,
    Ended,
    Idle,
    MachineRestarted,
    Failed,
}

impl From<EndReason> for api::EndReason {
    fn from(reason: EndReason) -> Self {
        match reason {
            EndReason::Exited => Self::Exited,
            EndReason::Ended => Self::Ended,
            EndReason::Idle => Self::Idle,
            EndReason::MachineRestarted => Self::MachineRestarted,
            EndReason::Failed => Self::Failed,
        }
    }
}

impl EndReason {
    /// A reason a machine reported; one this build doesn't know reads as `exited`.
    pub fn from_api(reason: &api::EndReason) -> Self {
        match reason {
            api::EndReason::Ended => Self::Ended,
            api::EndReason::Idle => Self::Idle,
            api::EndReason::MachineRestarted => Self::MachineRestarted,
            api::EndReason::Failed => Self::Failed,
            api::EndReason::Exited | api::EndReason::Unknown(_) => Self::Exited,
        }
    }
}

/// A terminal on a machine: metadata only, never its output.
#[model]
pub struct Terminal {
    pub id: String,
    pub runner_id: String,
    pub folder: Json<api::TerminalFolder>,
    /// The folder's label, then the title its shell sets, until a person renames it.
    pub title: String,
    /// A person named it: shell titles no longer change it.
    pub renamed: bool,
    pub state: TermState,
    pub reason: Option<EndReason>,
    pub exit_code: Option<i32>,
    pub signal: Option<String>,
    pub error: Option<String>,
    pub closes_at: Option<Timestamp>,
    pub ended_at: Option<Timestamp>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

impl Terminal {
    /// The terminal as the API shows it. `online` corrects a row still `running` whose machine
    /// isn't linked (after Core restarts); `last_line` only ever comes from memory.
    pub fn to_api(&self, online: bool, last_line: Option<String>) -> api::Terminal {
        let state = match self.state {
            TermState::Running if online => api::TerminalState::Running,
            TermState::Running | TermState::MachineOffline => api::TerminalState::MachineOffline,
            TermState::Ended => api::TerminalState::Ended,
        };
        api::Terminal {
            id: self.id.clone().into(),
            runner_id: self.runner_id.clone().into(),
            folder: self.folder.0.clone(),
            title: self.title.clone(),
            state,
            last_line,
            reason: self.reason.map(Into::into),
            exit_code: self.exit_code,
            signal: self.signal.clone(),
            error: self.error.clone(),
            closes_at: self.closes_at,
            created_at: self.created_at,
            updated_at: self.updated_at,
            ended_at: self.ended_at,
        }
    }

    /// As events carry it: as stored, without a last line.
    pub fn to_event(&self) -> api::Terminal {
        self.to_api(self.state == TermState::Running, None)
    }
}
