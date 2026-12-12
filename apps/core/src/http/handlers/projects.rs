use ainkrad_protocol::api;
use laravel::prelude::*;
use laravel::validation::Sometimes;

use crate::http::errors::problem;
use crate::models::{Device, Kind, Project, Session};
use crate::{project_repos, projects};

#[laravel::input(fills = Project)]
#[validate(authenticated)]
pub struct NewProject {
    #[validate(required, max_length(100))]
    pub name: String,
    /// A repo machines can clone: `https://`, `ssh://` or `git@host:path`. Never a local path or
    /// an option, since it reaches `git clone` on a machine; a branch never starts with `-`.
    #[validate(max_length(2000), regex(r"\A(https?://|ssh://|git@)[^\s-][^\s]*\z").message("Use a repo address that starts with https://, ssh:// or git@."))]
    pub repo_url: Option<String>,
    #[validate(max_length(255), not_regex(r"\A-|\s").message("A branch name can't start with - or contain spaces."))]
    pub default_branch: Option<String>,
    #[validate(exists(Device::id, filter = Device::kind.eq(Kind::Runner) & Device::revoked_at.is_null()).message("Pick a machine that is joined to this Core."))]
    pub runner_id: Option<String>,
    /// Its repos, first to last; clients from before repos send one in `repo_url` instead.
    #[fill(skip)]
    #[serde(default)]
    #[validate(max_items(10).message("A project holds at most 10 repos."))]
    pub repos: Vec<NewRepo>,
}

/// A repo to add to a project, at creation or later. The name, short and unique in the project,
/// is the repo's own (from its URL) when left out.
#[laravel::input]
#[validate(authenticated)]
pub struct NewRepo {
    #[validate(required, max_length(2000), regex(r"\A(https?://|ssh://|git@)[^\s-][^\s]*\z").message("Use a repo address that starts with https://, ssh:// or git@."))]
    pub url: String,
    #[validate(max_length(100))]
    pub name: Option<String>,
    #[validate(max_length(255), not_regex(r"\A-|\s").message("A branch name can't start with - or contain spaces."))]
    pub default_branch: Option<String>,
}

#[laravel::input(fills = Project)]
#[validate(authenticated)]
pub struct EditProject {
    #[validate(required, max_length(100))]
    pub name: Sometimes<String>,
    #[validate(max_length(2000), regex(r"\A(https?://|ssh://|git@)[^\s-][^\s]*\z").message("Use a repo address that starts with https://, ssh:// or git@."))]
    pub repo_url: Sometimes<Option<String>>,
    #[validate(max_length(255), not_regex(r"\A-|\s").message("A branch name can't start with - or contain spaces."))]
    pub default_branch: Sometimes<Option<String>>,
    #[validate(exists(Device::id, filter = Device::kind.eq(Kind::Runner) & Device::revoked_at.is_null()).message("Pick a machine that is joined to this Core."))]
    pub runner_id: Sometimes<Option<String>>,
}

/// `GET /api/projects`: oldest first.
pub async fn index() -> laravel::Result<Json<Vec<api::Project>>> {
    let projects = Project::query()
        .filter(Project::deleted_at.is_null())
        .oldest(Project::created_at)
        .get()
        .await?;
    let mut repos = project_repos::of_all(&projects).await?;
    Ok(Json(
        projects
            .iter()
            .map(|p| p.to_api(&repos.remove(&p.id).unwrap_or_default()))
            .collect(),
    ))
}

/// `POST /api/projects`.
pub async fn store(
    Valid(input): Valid<NewProject>,
) -> laravel::Result<(StatusCode, Json<api::Project>)> {
    Ok((StatusCode::CREATED, Json(projects::create(input).await?)))
}

#[derive(serde::Serialize)]
pub struct WithSessions {
    #[serde(flatten)]
    project: api::Project,
    sessions: Vec<api::Session>,
}

/// `GET /api/projects/{project}`: the project and its last 20 sessions, newest first.
pub async fn show(project: Project) -> laravel::Result<Json<WithSessions>> {
    let project = live(project)?;
    let sessions = Session::query()
        .filter(Session::project_id.eq(&project.id))
        .latest(Session::created_at)
        .limit(20)
        .get()
        .await?;
    let repos = project_repos::of(&project).await?;
    Ok(Json(WithSessions {
        project: project.to_api(&repos),
        sessions: sessions.iter().map(Session::to_api).collect(),
    }))
}

/// `PATCH /api/projects/{project}`: only the fields sent change; `null` clears one.
pub async fn update(
    project: Project,
    Valid(input): Valid<EditProject>,
) -> laravel::Result<Json<api::Project>> {
    let mut project = live(project)?;
    Ok(Json(projects::edit(&mut project, input).await?))
}

/// `DELETE /api/projects/{project}`.
pub async fn destroy(project: Project) -> laravel::Result<StatusCode> {
    let mut project = live(project)?;
    projects::delete(&mut project).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// The project unless it was deleted (404).
pub fn live(project: Project) -> laravel::Result<Project> {
    match project.deleted_at {
        None => Ok(project),
        Some(_) => Err(problem(404, "Project not found.")),
    }
}
