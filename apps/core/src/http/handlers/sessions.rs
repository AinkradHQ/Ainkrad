use ainkrad_protocol::api;
use laravel::prelude::*;
use laravel::validation::invalid;

use crate::branch_names::{self, BranchName};
use crate::http::errors::problem;
use crate::models::{Device, Kind, Project, Session, State};
use crate::{session_machine, sessions};

#[laravel::input]
#[validate(authenticated)]
pub struct NewSession {
    #[validate(required, exists(Project::id, filter = Project::deleted_at.is_null()).message("Pick a project that still exists."))]
    project_id: String,
    /// The agent's config key on the machine, like `claude`.
    #[validate(required, max_length(50), regex(r"\A[a-z0-9][a-z0-9_-]*\z"))]
    agent: String,
    #[validate(required, max_length(100000))]
    prompt: String,
    /// Images and files sent with it, checked in `store` (`session_attachments::check`).
    attachments: Option<Vec<serde_json::Value>>,
    /// The parts of `prompt` that were pasted, not typed: a list of `[start, end)` in characters.
    #[validate(max_items(100))]
    pasted: Option<Vec<Vec<u64>>>,
    /// The sender saw everything outside `pasted` typed by the person.
    typed: Option<bool>,
    #[validate(exists(Device::id, filter = Device::kind.eq(Kind::Runner) & Device::revoked_at.is_null()).message("Pick a machine that is joined to this Core."))]
    runner_id: Option<String>,
    #[validate(max_length(200), not_regex(r"\A-|\s|\.\.").message("A branch name can't start with -, contain spaces or contain .."))]
    branch: Option<String>,
    #[validate(max_length(100))]
    mode: Option<String>,
    /// One of the models the agent offers (its machine reports them).
    #[validate(max_length(200))]
    model: Option<String>,
    /// What the work is about: one of the project's repos (checked in `store`).
    focus: Option<Focus>,
    /// Put before every branch name the agent makes; trimmed, then checked in `store`.
    #[validate(max_length(40))]
    branch_prefix: Option<String>,
    /// Pins one of the agent's accounts (checked in `store`).
    #[validate(max_length(64))]
    login_id: Option<String>,
    /// Lanes of tool kinds Core allows without asking (see `session_actions::allowed_option`).
    #[validate(max_items(3))]
    allow: Option<Vec<Allow>>,
}

/// A tool kind a new session may run without asking.
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize, Enum)]
#[serde(rename_all = "snake_case")]
pub enum Allow {
    Read,
    Edit,
    Execute,
}

impl Allow {
    /// As an ACP tool call names its kind.
    fn kind(self) -> &'static str {
        match self {
            Self::Read => "read",
            Self::Edit => "edit",
            Self::Execute => "execute",
        }
    }
}

/// Where "Start from here" was: a repo, maybe one of its branches or pull requests. The agent
/// is told the repo, and with a branch its folder of that repo starts on it
/// (`sessions::NewSession::start`); the pull request is taken for the clients that send it.
#[laravel::input]
pub struct Focus {
    #[validate(required, max_length(100))]
    pub repo: String,
    #[validate(max_length(200), not_regex(r"\A-|\s|\.\.").message("A branch name can't start with -, contain spaces or contain .."))]
    pub branch: Option<String>,
    #[validate(min_value(1))]
    pub pr: Option<u64>,
}

#[laravel::input]
#[validate(authenticated)]
pub struct EditSession {
    #[validate(max_length(200))]
    pub title: Option<String>,
    pub archived: Option<bool>,
}

#[laravel::input]
#[validate(authenticated)]
pub struct OpenPr {
    /// Which of its repos, by name; needed across repos.
    #[validate(max_length(100))]
    pub repo: Option<String>,
    /// Which of its branches; the one checked out when left out. Named, when it has none yet.
    #[validate(max_length(200), not_regex(r"\A-|\s|\.\.").message("A branch name can't start with -, contain spaces or contain .."))]
    pub branch: Option<String>,
    /// Open it as a draft; left out, as the project says.
    pub draft: Option<bool>,
    /// Its title and description, as the person wrote them before it opens.
    #[validate(max_length(256))]
    pub title: Option<String>,
    #[validate(max_length(65536))]
    pub body: Option<String>,
    /// The branch it goes into.
    #[validate(BranchName)]
    pub base: Option<String>,
    /// GitHub logins, or teams as `org/team`, asked to review it.
    #[validate(bail, max_items(15), each(regex(r"\A[A-Za-z0-9-]{1,39}(/[A-Za-z0-9._-]{1,100})?\z").message("A reviewer is a GitHub login, or a team as org/team.")))]
    pub reviewers: Option<Vec<String>>,
}

#[laravel::input]
#[validate(authenticated)]
pub struct NameBranch {
    /// Which of its repos, by name; needed across repos.
    #[validate(max_length(100))]
    pub repo: Option<String>,
    #[validate(required, max_length(200), not_regex(r"\A-|\s|\.\.").message("A branch name can't start with -, contain spaces or contain .."))]
    pub name: String,
}

#[laravel::input]
#[validate(authenticated)]
pub struct Revert {
    /// Which of its repos, by name; needed across repos.
    #[validate(max_length(100))]
    pub repo: Option<String>,
    /// A file header and one hunk, as the diff gave them.
    #[validate(required, max_length(2000000))]
    pub patch: String,
}

#[laravel::input]
#[validate(authenticated)]
pub struct Rewind {
    /// A checkpoint from one of its `user` rows.
    #[validate(required, max_length(64))]
    pub checkpoint: String,
}

#[laravel::query]
pub struct Filter {
    project: Option<String>,
    state: Option<State>,
}

/// `GET /api/sessions?project&state`: newest first, at most 200.
pub async fn index(Query(filter): Query<Filter>) -> laravel::Result<Json<Vec<api::Session>>> {
    let sessions = Session::query()
        .when_some(filter.project, |query, project| {
            query.filter(Session::project_id.eq(project))
        })
        .when_some(filter.state, |query, state| {
            query.filter(Session::state.eq(state))
        })
        .filter(Session::deleted_at.is_null())
        .latest(Session::created_at)
        .limit(200)
        .get()
        .await?;
    Ok(Json(sessions.iter().map(Session::to_api).collect()))
}

/// `POST /api/sessions`: starts a session on a machine.
pub async fn store(
    Valid(input): Valid<NewSession>,
) -> laravel::Result<(StatusCode, Json<api::Session>)> {
    let project = Project::query()
        .with(Project::repos_in_order())
        .find(&input.project_id)
        .await?
        .ok_or_else(|| problem(404, "Project not found."))?;
    let (focus, start) = match input.focus {
        Some(focus) => (Some(focus.repo), focus.branch),
        None => (None, None),
    };
    if let Some(repo) = &focus
        && !project.repos.iter().any(|r| &r.name == repo)
    {
        invalid!("focus.repo" => "Pick one of the project's repos.");
    }
    let branch_prefix =
        (input.branch_prefix.map(|p| p.trim().to_owned())).filter(|p| !p.is_empty());
    if branch_prefix
        .as_deref()
        .is_some_and(|p| !branch_names::prefix_ok(p))
    {
        invalid!("branch_prefix" => branch_names::BAD_PREFIX);
    }
    let login = match &input.login_id {
        Some(id) => match crate::logins::readable(id).await {
            Some(account) if account.agent == input.agent => Some(account),
            _ => invalid!("login_id" => "Pick one of this agent's accounts."),
        },
        None => None,
    };
    let attachments = input.attachments.unwrap_or_default();
    crate::session_attachments::check(&attachments)?;
    // Boxed: creating is a large future, which the route's body limit would hold on the stack once more.
    let session = Box::pin(sessions::create(sessions::NewSession {
        project,
        agent: input.agent,
        prompt: input.prompt,
        attachments,
        pasted: input.pasted,
        typed: input.typed.unwrap_or(false),
        runner_id: input.runner_id,
        branch: input.branch,
        mode: input.mode,
        model: input.model,
        focus,
        start,
        branch_prefix,
        login,
        allow: (input.allow.unwrap_or_default().into_iter())
            .map(|allow| allow.kind().to_owned())
            .collect(),
    }))
    .await?;
    Ok((StatusCode::CREATED, Json(session.to_api())))
}

/// `GET /api/sessions/{session}`.
pub async fn show(session: Session) -> laravel::Result<Json<api::Session>> {
    Ok(Json(live(session)?.to_api()))
}

/// `PATCH /api/sessions/{session}`: renames it, or archives it (`archived: false` brings it back).
pub async fn update(
    session: Session,
    Valid(input): Valid<EditSession>,
) -> laravel::Result<Json<api::Session>> {
    let mut session = live(session)?;
    // A blank name arrives as null (empty strings become null), so it leaves the name as it was.
    let title = input.title.map(|t| t.trim().to_owned());
    sessions::edit(&mut session, title, input.archived).await?;
    Ok(Json(session.to_api()))
}

/// `DELETE /api/sessions/{session}`: removes an ended session from every list. Undo restores it.
pub async fn destroy(session: Session) -> laravel::Result<StatusCode> {
    let mut session = live(session)?;
    sessions::delete(&mut session, true).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// `POST /api/sessions/{session}/pr`: pushes one of its branches and opens its pull request.
pub async fn pr(
    session: Session,
    Valid(input): Valid<OpenPr>,
) -> laravel::Result<Json<api::Session>> {
    let session = live(session)?;
    let draft = match input.draft {
        Some(draft) => draft,
        None => (Project::find(&session.project_id).await?)
            .and_then(|project| project.pr_draft)
            .unwrap_or(false),
    };
    let choice = session_machine::PrChoice {
        title: input.title,
        body: input.body,
        base: input.base,
        draft,
        reviewers: input.reviewers.unwrap_or_default(),
    };
    let session = session_machine::open_pr(session, input.repo, input.branch, choice).await?;
    Ok(Json(session.to_api()))
}

/// `POST /api/sessions/{session}/branch`: renames the branch it is on, or names one for changes made without.
pub async fn branch(
    session: Session,
    Valid(input): Valid<NameBranch>,
) -> laravel::Result<Json<api::Session>> {
    let name = input.name.trim().to_owned();
    let session = session_machine::name_branch(live(session)?, input.repo, name).await?;
    Ok(Json(session.to_api()))
}

/// `POST /api/sessions/{session}/revert`: takes one hunk of its changes back.
pub async fn revert(session: Session, Valid(input): Valid<Revert>) -> laravel::Result<StatusCode> {
    session_machine::revert(&live(session)?, input.repo, input.patch).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// `POST /api/sessions/{session}/rewind`: puts its files back as a checkpoint holds them.
pub async fn rewind(session: Session, Valid(input): Valid<Rewind>) -> laravel::Result<StatusCode> {
    session_machine::rewind(&live(session)?, input.checkpoint).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// `POST /api/sessions/{session}/restore`: brings a deleted session back (Undo).
pub async fn restore(mut session: Session) -> laravel::Result<Json<api::Session>> {
    sessions::delete(&mut session, false).await?;
    Ok(Json(session.to_api()))
}

fn live(session: Session) -> laravel::Result<Session> {
    match session.deleted_at {
        None => Ok(session),
        Some(_) => Err(problem(404, "Session not found.")),
    }
}
