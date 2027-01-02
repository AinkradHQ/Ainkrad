use ainkrad_protocol::api;
use laravel::prelude::*;
use laravel::validation::{Rule, Rules, Sometimes, ValidatesRequest};

use crate::branch_names::BranchName;
use crate::http::errors::problem;
use crate::http::handlers::project_repos::NewRepo;
use crate::models::{Project, Session};
use crate::project_repos::MAX_REPOS;
use crate::projects;

#[laravel::input(fills = Project)]
pub struct NewProject {
    #[validate(required, max_length(100))]
    pub name: String,
    /// A repo machines can clone: `https://`, `ssh://` or `git@host:path`. Never a local path or
    /// an option, since it reaches `git clone` on a machine; a branch never starts with `-`.
    /// Clients from before repos send their one repo here instead of in `repos`.
    #[fill(skip)]
    #[validate(max_length(2000), regex(r"\A(https?://|ssh://|git@)[^\s-][^\s]*\z").message("Use a repo address that starts with https://, ssh:// or git@."), prohibits(repos).message("Send the repos in repos, or one in repo_url, not both."))]
    pub repo_url: Option<String>,
    #[fill(skip)]
    #[validate(BranchName)]
    pub default_branch: Option<String>,
    /// Its repos, first to last; at most [`MAX_REPOS`] (see `rules`).
    #[fill(skip)]
    #[serde(default)]
    pub repos: Vec<NewRepo>,
}

/// Any paired app may create a project. The repo limit is added here, not in `#[validate]`,
/// because that attribute only takes a number literal and [`MAX_REPOS`] is the one source.
impl ValidatesRequest for NewProject {
    async fn authorize(request: &Request) -> laravel::Result<bool> {
        request.authenticated().await
    }

    async fn rules(&self, _request: &Request, rules: Rules) -> laravel::Result<Rules> {
        Ok(rules.field(
            "repos",
            [Rule::max_items(MAX_REPOS).message("A project holds at most :max repos.")],
        ))
    }
}

#[laravel::input(fills = Project)]
#[validate(authenticated)]
pub struct EditProject {
    #[validate(required, max_length(100))]
    pub name: Sometimes<String>,
    /// The first repo's, for clients from before repos (see `projects::edit`).
    #[fill(skip)]
    #[validate(max_length(2000), regex(r"\A(https?://|ssh://|git@)[^\s-][^\s]*\z").message("Use a repo address that starts with https://, ssh:// or git@."))]
    pub repo_url: Sometimes<Option<String>>,
    #[fill(skip)]
    #[validate(BranchName)]
    pub default_branch: Sometimes<Option<String>>,
    /// The tools its AI Sessions need; `null` follows the repos again (see `projects::edit`).
    #[fill(skip)]
    pub needs: Sometimes<Option<Vec<String>>>,
    /// `false` is `needs: null`, for a client whose JSON leaves a null out.
    #[fill(skip)]
    pub needs_own: Sometimes<bool>,
    /// Of every repo without its own; `""` or `null` goes back to each repo's default.
    #[fill(skip)]
    #[validate(BranchName)]
    pub base_branch: Sometimes<Option<String>>,
    /// `""` or `null`: no prefix (see `projects::edit`).
    #[fill(skip)]
    #[validate(max_length(40))]
    pub branch_prefix: Sometimes<Option<String>>,
    /// `false` takes the app's own prefix again.
    #[fill(skip)]
    pub branch_prefix_own: Sometimes<bool>,
    #[fill(skip)]
    pub pr_draft: Sometimes<bool>,
    /// `false` takes the app's own draft choice again.
    #[fill(skip)]
    pub pr_draft_own: Sometimes<bool>,
}

/// `GET /api/projects`: oldest first.
pub async fn index() -> laravel::Result<Json<Vec<api::Project>>> {
    let projects = Project::query()
        .with(Project::repos_in_order())
        .filter(Project::deleted_at.is_null())
        .oldest(Project::created_at)
        .get()
        .await?;
    Ok(Json(projects.iter().map(Project::to_api).collect()))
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
    let mut project = live(project)?;
    project.load(Project::repos_in_order()).await?;
    let sessions = Session::query()
        .filter(Session::project_id.eq(&project.id))
        .latest(Session::created_at)
        .limit(20)
        .get()
        .await?;
    Ok(Json(WithSessions {
        project: project.to_api(),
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
