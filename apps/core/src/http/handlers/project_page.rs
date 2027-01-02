//! What a project's page shows beside its sessions: `/projects/{project}/facts`, `/timeline`,
//! deleting stale branches of a repo, and the first commit of an empty one.

use ainkrad_protocol::api::{BranchRef, DeletedBranches, ProjectFacts, Timeline};
use laravel::prelude::*;

use crate::http::handlers::projects::live;
use crate::models::{Project, ProjectRepo};
use crate::{project_branches, project_facts, project_timeline, projects};

#[laravel::query]
pub struct Refresh {
    #[default = false]
    refresh: bool,
}

/// `GET /api/projects/{project}/facts?refresh=1`.
pub async fn facts(
    project: Project,
    Query(query): Query<Refresh>,
) -> laravel::Result<Json<ProjectFacts>> {
    let mut project = live(project)?;
    project.load(Project::repos_in_order()).await?;
    let facts = project_facts::facts(&project, query.refresh).await?;
    // What its repos' languages say it needs, for the machine pick.
    projects::read_needs(&mut project, &facts).await?;
    Ok(Json(facts))
}

#[laravel::query]
pub struct Page {
    /// The app asks for 7 or 30.
    #[default = 7]
    #[validate(min_value(1), max_value(30))]
    days: u32,
    #[validate(max_length(200))]
    before: Option<String>,
    #[default = 200]
    #[validate(min_value(1), max_value(200))]
    limit: u32,
}

/// `GET /api/projects/{project}/timeline?days&before&limit`: `{events, next}`.
pub async fn timeline(
    project: Project,
    Query(page): Query<Page>,
) -> laravel::Result<Json<Timeline>> {
    let mut project = live(project)?;
    project.load(Project::repos_in_order()).await?;
    let timeline =
        project_timeline::page(&project, page.days, page.before.as_deref(), page.limit).await?;
    Ok(Json(timeline))
}

#[laravel::input]
#[validate(authenticated)]
pub struct Branches {
    #[validate(required, min_items(1), max_items(100))]
    pub names: Vec<String>,
}

/// `DELETE /api/projects/{project}/repos/{project_repo}/branches`: the route's scoped bindings
/// find only the project's own repos.
pub async fn destroy_branches(
    project: Project,
    repo: ProjectRepo,
    Valid(input): Valid<Branches>,
) -> laravel::Result<Json<DeletedBranches>> {
    live(project)?;
    Ok(Json(project_branches::delete(&repo, input.names).await?))
}

#[laravel::input]
#[validate(authenticated)]
pub struct NewBranch {
    #[validate(required, max_length(255))]
    pub name: String,
    #[validate(required, min_length(4), max_length(64))]
    pub sha: String,
}

/// `POST /api/projects/{project}/repos/{project_repo}/branches`: a deleted branch made again at
/// its last commit (Undo).
pub async fn store_branch(
    project: Project,
    repo: ProjectRepo,
    Valid(input): Valid<NewBranch>,
) -> laravel::Result<(StatusCode, Json<BranchRef>)> {
    live(project)?;
    let branch = BranchRef {
        name: input.name,
        sha: input.sha,
    };
    Ok((
        StatusCode::CREATED,
        Json(project_branches::create(&repo, branch).await?),
    ))
}

/// `POST /api/projects/{project}/repos/{project_repo}/first-commit`: the first commit of a repo
/// nobody pushed to.
pub async fn store_first_commit(
    project: Project,
    repo: ProjectRepo,
) -> laravel::Result<StatusCode> {
    live(project)?;
    project_branches::first_commit(&repo).await?;
    Ok(StatusCode::NO_CONTENT)
}
