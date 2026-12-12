use ainkrad_protocol::api;
use laravel::db::Json;
use laravel::model::model;
use laravel::prelude::*;
use laravel::time::Timestamp;
use serde::{Deserialize, Serialize};

/// Where a session is (contracts §AI Sessions).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Enum)]
#[serde(rename_all = "snake_case")]
pub enum State {
    Starting,
    Working,
    Waiting,
    Asking,
    Interrupted,
    Ended,
    Failed,
}

impl From<State> for api::SessionState {
    fn from(state: State) -> Self {
        match state {
            State::Starting => Self::Starting,
            State::Working => Self::Working,
            State::Waiting => Self::Waiting,
            State::Asking => Self::Asking,
            State::Interrupted => Self::Interrupted,
            State::Ended => Self::Ended,
            State::Failed => Self::Failed,
        }
    }
}

/// An AI session: one agent on one machine, in its own worktree of a project's repo, where it
/// makes its own branches.
#[model]
pub struct Session {
    pub id: String,
    pub project_id: String,
    pub runner_id: String,
    pub agent: String,
    pub title: String,
    pub state: State,
    pub mode: Option<String>,
    /// The branch checked out; `None` until the agent makes one.
    pub branch: Option<String>,
    /// Every branch it made, oldest first, each with its pull request once opened.
    pub branches: Json<Vec<api::SessionBranch>>,
    pub base: String,
    #[serde(skip)]
    pub prompt: String,
    pub acp_session_id: Option<String>,
    pub pending_ask: Option<serde_json::Value>,
    pub usage: Option<serde_json::Value>,
    pub error: Option<String>,
    pub archived_at: Option<Timestamp>,
    pub deleted_at: Option<Timestamp>,
    pub model: Option<String>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

impl Session {
    /// The branch it is on has a pull request.
    pub fn pull_request_open(&self) -> bool {
        self.branches
            .0
            .iter()
            .any(|b| Some(&b.name) == self.branch.as_ref() && b.pr_url.is_some())
    }

    /// The session as the API shows it.
    pub fn to_api(&self) -> api::Session {
        api::Session {
            id: self.id.clone().into(),
            project_id: self.project_id.clone().into(),
            runner_id: self.runner_id.clone().into(),
            agent: self.agent.clone(),
            title: self.title.clone(),
            state: self.state.into(),
            branch: self.branch.clone(),
            branches: self.branches.0.clone(),
            mode: self.mode.clone(),
            pending_ask: self
                .pending_ask
                .clone()
                .and_then(|ask| serde_json::from_value(ask).ok()),
            usage: self
                .usage
                .clone()
                .and_then(|usage| serde_json::from_value(usage).ok())
                .unwrap_or_default(),
            error: self.error.clone(),
            prompt: Some(self.prompt.clone()),
            archived: self.archived_at.is_some(),
            created_at: self.created_at,
            updated_at: self.updated_at,
        }
    }
}
