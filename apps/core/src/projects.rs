//! Projects: each write and its `project.*` event commit together.

use ainkrad_protocol::ids::ProjectId;
use laravel::db;
use laravel::model::{create, update};

use crate::event_log;
use crate::http::handlers::projects::{EditProject, NewProject};
use crate::models::Project;

/// Creates a project.
pub async fn create(input: NewProject) -> laravel::Result<Project> {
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
pub async fn edit(project: &mut Project, input: EditProject) -> laravel::Result<()> {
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
