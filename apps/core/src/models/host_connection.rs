use ainkrad_protocol::api;
use laravel::model::model;
use laravel::time::Timestamp;

use super::EndReason;

/// One time a host was connected to: its terminal, and how it ended. Never any output.
#[model]
pub struct HostConnection {
    pub id: String,
    pub host_id: String,
    pub runner_id: String,
    pub terminal_id: String,
    pub ended_at: Option<Timestamp>,
    pub reason: Option<EndReason>,
    pub exit_code: Option<i32>,
    pub signal: Option<String>,
    /// When it started.
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

impl HostConnection {
    pub fn to_api(&self) -> api::HostConnection {
        api::HostConnection {
            id: self.id.clone().into(),
            host_id: self.host_id.clone().into(),
            runner_id: self.runner_id.clone().into(),
            terminal_id: self.terminal_id.clone().into(),
            state: match self.ended_at {
                None => api::ConnectionState::Running,
                Some(_) => api::ConnectionState::Ended,
            },
            started_at: self.created_at,
            ended_at: self.ended_at,
            reason: self.reason.map(Into::into),
            exit_code: self.exit_code,
            signal: self.signal.clone(),
        }
    }
}
