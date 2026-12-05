use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::http::errors::problem;
use crate::models::{Device, Kind, Project, Session, State};
use crate::sessions;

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
    #[validate(exists(Device::id, filter = Device::kind.eq(Kind::Runner) & Device::revoked_at.is_null()).message("Pick a machine that is joined to this Core."))]
    runner_id: Option<String>,
    #[validate(max_length(200), not_regex(r"\A-|\s|\.\.").message("A branch name can't start with -, contain spaces or contain .."))]
    branch: Option<String>,
    #[validate(max_length(100))]
    mode: Option<String>,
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
    let project = Project::find(&input.project_id)
        .await?
        .ok_or_else(|| problem(404, "Project not found."))?;
    let session = sessions::create(sessions::NewSession {
        project,
        agent: input.agent,
        prompt: input.prompt,
        runner_id: input.runner_id,
        branch: input.branch,
        mode: input.mode,
    })
    .await?;
    Ok((StatusCode::CREATED, Json(session.to_api())))
}

/// `GET /api/sessions/{session}`.
pub async fn show(session: Session) -> Json<api::Session> {
    Json(session.to_api())
}
