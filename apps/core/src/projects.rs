//! Projects: each write and its `project.*` event commit together.

use ainkrad_protocol::api;
use ainkrad_protocol::ids::ProjectId;
use laravel::db;
use laravel::model::{create, update};
use laravel::validation::Sometimes;

use crate::http::handlers::project_repos::NewRepo;
use crate::http::handlers::projects::{EditProject, NewProject};
use crate::models::Project;
use crate::project_repos;
use crate::{event_log, github};

/// Creates a project with its repos: `repos`, or the one `repo_url` that clients from before
/// repos send (never both: validation refuses that). A branch on a github.com repo comes from
/// GitHub, or is checked there (E2-11).
pub async fn create(mut input: NewProject) -> laravel::Result<api::Project> {
    let checked = match input.repo_url.take() {
        Some(url) => {
            let repo = NewRepo {
                url,
                name: None,
                default_branch: input.default_branch.take(),
            };
            project_repos::check(vec![repo], &[], project_repos::on_repo_url).await?
        }
        None => {
            let repos = std::mem::take(&mut input.repos);
            project_repos::check(repos, &[], |index, field| format!("repos.{index}.{field}"))
                .await?
        }
    };
    db::transaction(async |_| {
        let mut project = create!(Project {
            id: String::from(ProjectId::generate()),
            ..input
        })
        .await?;
        project_repos::store(&mut project, 0, checked).await?;
        let shown = project.to_api();
        event_log::append("project.created", &project.id, &shown).await?;
        Ok(shown)
    })
    .await
}

/// Changes the fields the request sent. `repo_url` and `default_branch` edit the first repo, for
/// clients from before repos. A new repo, or a new branch, is checked on GitHub like at creation:
/// a new repo sent without a branch gets its default one.
pub async fn edit(project: &mut Project, mut input: EditProject) -> laravel::Result<api::Project> {
    project.load(Project::repos_in_order()).await?;
    let first = project.repos.first();
    let url = match &input.repo_url {
        Sometimes::Present(url) => url.clone(),
        Sometimes::Missing => first.map(|repo| repo.repo_url.clone()),
    };
    // The same URL sent again (a whole form saved) isn't a new repo: its branch stays.
    let new_repo = input
        .repo_url
        .present()
        .is_some_and(|url| url.as_ref() != first.map(|repo| &repo.repo_url));
    let branch = match &input.default_branch {
        Sometimes::Present(branch) => Some(branch.clone()),
        Sometimes::Missing if new_repo => Some(None),
        Sometimes::Missing => None,
    };
    if let (Some(url), Some(branch)) = (url, branch)
        && let Some(found) = github::branch_for(&url, branch.as_deref()).await?
    {
        input.default_branch = Sometimes::Present(Some(found));
    }
    let url = std::mem::replace(&mut input.repo_url, Sometimes::Missing);
    let branch = std::mem::replace(&mut input.default_branch, Sometimes::Missing);
    let first_changed = url.present().is_some() || branch.present().is_some();
    db::transaction(async |_| {
        update!(project { ..input }).await?;
        if first_changed {
            project_repos::edit_first(project, url, branch).await?;
        }
        project.load(Project::repos_in_order()).await?;
        let shown = project.to_api();
        event_log::append("project.updated", &project.id, &shown).await?;
        Ok(shown)
    })
    .await
}

/// Marks a project deleted; its sessions keep pointing at it.
pub async fn delete(project: &mut Project) -> laravel::Result<()> {
    db::transaction(async |_| {
        update!(project {
            deleted_at: Some(laravel::now().timestamp())
        })
        .await?;
        event_log::append(
            "project.deleted",
            &project.id,
            serde_json::json!({ "id": project.id }),
        )
        .await?;
        Ok(())
    })
    .await
}
