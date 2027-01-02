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

impl State {
    /// A session in these may be using its machine and files.
    pub const BUSY: [State; 3] = [State::Starting, State::Working, State::Asking];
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

/// One repo of a session, as it started: its folder in the session, where it came from, and the
/// branch it started from.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionRepo {
    pub name: String,
    pub url: String,
    pub base: String,
    /// The branch checked out in it, across repos (a single repo's is [`Session::branch`]).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub current: Option<String>,
    /// The branch of origin it started on, to go on with; none when it started from `base`,
    /// as most do.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub start: Option<String>,
}

/// An AI session: one agent on one machine, in its own worktree of each repo of its project,
/// where it makes its own branches.
#[model]
pub struct Session {
    pub id: String,
    pub project_id: String,
    pub runner_id: String,
    pub agent: String,
    pub title: String,
    pub state: State,
    pub mode: Option<String>,
    /// The branch checked out (across repos, in the focused repo, else the first that has one);
    /// `None` until the agent makes one.
    pub branch: Option<String>,
    /// Every branch it made, oldest first, each with its repo and its pull request once opened.
    pub branches: Json<Vec<api::SessionBranch>>,
    /// The project's repos when it started, first to last; empty for a project with none.
    pub repos: Json<Vec<SessionRepo>>,
    /// The repo the work is about, by name; only said to the agent.
    pub focus: Option<String>,
    pub base: String,
    #[serde(skip)]
    pub prompt: String,
    pub acp_session_id: Option<String>,
    pub pending_ask: Option<serde_json::Value>,
    pub usage: Option<serde_json::Value>,
    pub error: Option<String>,
    pub step: Option<String>,
    pub step_call: Option<String>,
    pub archived_at: Option<Timestamp>,
    pub deleted_at: Option<Timestamp>,
    pub model: Option<String>,
    /// The person chose the model: Auto never moves it.
    pub model_pinned: bool,
    /// Why none of its requests is answered for the person any more: `refused` or `outside`.
    pub answers_stopped: Option<String>,
    /// Tool kinds Core allows without asking (`read`, `edit`, `execute`).
    pub allow: Json<Vec<String>>,
    /// Put before every branch name its agent makes, like `ahmed/`.
    pub branch_prefix: Option<String>,
    /// The agent account it runs on, when Core holds one.
    pub login_id: Option<String>,
    /// The person chose the account: it never switches.
    pub login_pinned: bool,
    /// Since when it has been working without a pause.
    pub working_since: Option<Timestamp>,
    /// What it needs from the person, once it stopped without finishing ([`api::Needs`]).
    pub needs: Option<serde_json::Value>,
    /// What its job reaches GitHub with, in a sentence, once Core's GitHub App is set up.
    pub github_access: Option<String>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

impl Session {
    /// The models its agent offers on its machine; `None` when the machine is gone.
    pub async fn offered_models(&self) -> laravel::Result<Option<Vec<api::Choice>>> {
        let Some(machine) = super::Device::find(&self.runner_id).await? else {
            return Ok(None);
        };
        let mut agents = machine.to_runner(true).agents.into_iter();
        let agent = agents.find(|agent| agent.id == self.agent);
        Ok(Some(agent.map(|agent| agent.models).unwrap_or_default()))
    }

    /// It has a worktree per repo, so a change must name its repo.
    pub fn across_repos(&self) -> bool {
        self.repos.0.len() > 1
    }

    /// The branch checked out in `repo` (one of [`Session::repos`]; `None` for a session with
    /// none).
    pub fn current_in<'a>(&'a self, repo: Option<&'a SessionRepo>) -> Option<&'a String> {
        match repo {
            Some(repo) if self.across_repos() => repo.current.as_ref(),
            _ => self.branch.as_ref(),
        }
    }

    /// The branch checked out in `repo` has a pull request.
    pub fn pull_request_open(&self, repo: Option<&SessionRepo>) -> bool {
        let current = self.current_in(repo);
        let name = repo.map(|repo| &repo.name);
        self.branches
            .0
            .iter()
            .any(|b| b.repo.as_ref() == name && Some(&b.name) == current && b.pr_url.is_some())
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
            login_id: self.login_id.clone().map(Into::into),
            model_auto: !self.model_pinned,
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
            step: self.step.clone(),
            prompt: Some(self.prompt.clone()),
            archived: self.archived_at.is_some(),
            answers_stopped: (self.answers_stopped.clone())
                .and_then(|why| serde_json::from_value(why.into()).ok()),
            working_since: self.working_since.filter(|_| self.state == State::Working),
            needs: (self.needs.clone()).and_then(|needs| serde_json::from_value(needs).ok()),
            github_access: self.github_access.clone(),
            created_at: self.created_at,
            updated_at: self.updated_at,
        }
    }
}
