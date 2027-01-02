//! A project's repos as a sub-resource: `/projects/{project}/repos`.

use ainkrad_protocol::api;
use laravel::prelude::*;
use laravel::validation::Sometimes;

use crate::branch_names::BranchName;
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
    #[validate(BranchName)]
    pub default_branch: Option<String>,
    /// Its own base branch, as an undone removal sends it back.
    #[validate(BranchName)]
    pub base_branch: Option<String>,
}

#[laravel::input]
#[validate(authenticated)]
pub struct EditRepo {
    /// `""` or `null`: the repo follows the project's base branch again. Left out: unchanged.
    #[validate(BranchName)]
    pub base_branch: Sometimes<Option<String>>,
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

/// `PATCH /api/projects/{project}/repos/{project_repo}`: its own base branch.
pub async fn update(
    project: Project,
    repo: ProjectRepo,
    Valid(input): Valid<EditRepo>,
) -> laravel::Result<Json<api::Project>> {
    let mut project = live(project)?;
    let Sometimes::Present(base_branch) = input.base_branch else {
        project.load(Project::repos_in_order()).await?;
        return Ok(Json(project.to_api()));
    };
    let shown = project_repos::set_base(&mut project, repo, base_branch).await?;
    Ok(Json(shown))
}

/// `DELETE /api/projects/{project}/repos/{project_repo}`: the route's scoped bindings find only
/// the project's own repos.
pub async fn destroy(project: Project, repo: ProjectRepo) -> laravel::Result<StatusCode> {
    let mut project = live(project)?;
    project_repos::remove(&mut project, &repo.id).await?;
    Ok(StatusCode::NO_CONTENT)
}
