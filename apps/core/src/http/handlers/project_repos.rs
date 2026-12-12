//! A project's repos as a sub-resource: `/projects/{project}/repos`.

use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::http::errors::problem;
use crate::http::handlers::projects::live;
use crate::models::{Project, ProjectRepo};
use crate::project_repos;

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

/// `POST /api/projects/{project}/repos`: adds a repo after the others.
pub async fn store(
    project: Project,
    Valid(input): Valid<NewRepo>,
) -> laravel::Result<(StatusCode, Json<api::ProjectRepo>)> {
    let mut project = live(project)?;
    let repo = project_repos::add(&mut project, input).await?;
    Ok((StatusCode::CREATED, Json(repo)))
}

/// `DELETE /api/projects/{project}/repos/{project_repo}`.
pub async fn destroy(project: Project, repo: ProjectRepo) -> laravel::Result<StatusCode> {
    let mut project = live(project)?;
    if repo.project_id != project.id {
        return Err(problem(404, "Repo not found."));
    }
    project_repos::remove(&mut project, &repo.id).await?;
    Ok(StatusCode::NO_CONTENT)
}
