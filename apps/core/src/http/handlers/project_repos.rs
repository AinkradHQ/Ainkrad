//! A project's repos as a sub-resource: `/projects/{project}/repos`.

use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::http::errors::problem;
use crate::http::handlers::projects::{NewRepo, live};
use crate::models::{Project, ProjectRepo};
use crate::project_repos;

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
    project_repos::remove(&mut project, repo).await?;
    Ok(StatusCode::NO_CONTENT)
}
