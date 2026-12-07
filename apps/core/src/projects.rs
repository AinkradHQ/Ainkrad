//! Projects: each write and its `project.*` event commit together.

use ainkrad_protocol::ids::ProjectId;
use laravel::db;
use laravel::model::{create, update};

use laravel::validation::Sometimes;

use crate::http::handlers::projects::{EditProject, NewProject};
use crate::models::Project;
use crate::{event_log, github};

/// Creates a project.
/// A branch on a github.com repo comes from GitHub, or is checked there (E2-11).
pub async fn create(mut input: NewProject) -> laravel::Result<Project> {
    if let Some(url) = &input.repo_url
        && let Some(branch) = github::branch_for(url, input.default_branch.as_deref()).await?
    {
        input.default_branch = Some(branch);
    }
    db::transaction(async |_| {
        let project = create!(Project {
            id: String::from(ProjectId::generate()),
            ..input
        })
        .await?;
        event_log::append("project.created", &project.id, project.to_api()).await?;
        Ok(project)
    })
    .await
}

/// Changes the fields the request sent.
/// A new repo, or a new branch, is checked on GitHub like at creation: a new repo sent without a
/// branch gets its default one.
pub async fn edit(project: &mut Project, mut input: EditProject) -> laravel::Result<()> {
    let url = match &input.repo_url {
        Sometimes::Present(url) => url.clone(),
        Sometimes::Missing => project.repo_url.clone(),
    };
    // The same URL sent again (a whole form saved) isn't a new repo: its branch stays.
    let new_repo = input
        .repo_url
        .present()
        .is_some_and(|url| *url != project.repo_url);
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
    db::transaction(async |_| {
        update!(project { ..input }).await?;
        event_log::append("project.updated", &project.id, project.to_api()).await?;
        Ok(())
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
