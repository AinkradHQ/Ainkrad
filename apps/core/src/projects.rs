//! Projects: each write and its `project.*` event commit together.

use ainkrad_protocol::api;
use ainkrad_protocol::ids::ProjectId;
use laravel::db;
use laravel::model::{create, update};
use laravel::validation::{Sometimes, invalid};

use crate::http::handlers::projects::{EditProject, NewProject, NewRepo};
use crate::models::Project;
use crate::project_repos::{self, name_problem};
use crate::{event_log, github};

/// Creates a project with its repos: `repos`, or the one `repo_url` that clients from before
/// repos send. A branch on a github.com repo comes from GitHub, or is checked there (E2-11).
pub async fn create(mut input: NewProject) -> laravel::Result<api::Project> {
    let repos = std::mem::take(&mut input.repos);
    let checked = match (repos.is_empty(), input.repo_url.take()) {
        (false, Some(_)) => {
            invalid!(repo_url => "Send the repos in repos, or one in repo_url, not both.")
        }
        (false, None) => {
            project_repos::check(repos, &[], |index, field| format!("repos.{index}.{field}"))
                .await?
        }
        (true, Some(url)) => {
            let repo = NewRepo {
                url,
                name: None,
                default_branch: input.default_branch.take(),
            };
            project_repos::check(vec![repo], &[], |_, field| match field {
                "default_branch" => field.to_owned(),
                _ => "repo_url".to_owned(),
            })
            .await?
        }
        (true, None) => Vec::new(),
    };
    db::transaction(async |_| {
        let mut project = create!(Project {
            id: String::from(ProjectId::generate()),
            ..input
        })
        .await?;
        let repos = project_repos::store(&mut project, checked).await?;
        let shown = project.to_api(&repos);
        event_log::append("project.created", &project.id, &shown).await?;
        Ok(shown)
    })
    .await
}

/// Changes the fields the request sent.
/// A new repo, or a new branch, is checked on GitHub like at creation: a new repo sent without a
/// branch gets its default one. `repo_url` and `default_branch` are the first repo's.
pub async fn edit(project: &mut Project, mut input: EditProject) -> laravel::Result<api::Project> {
    let url = match &input.repo_url {
        Sometimes::Present(url) => url.clone(),
        Sometimes::Missing => project.repo_url.clone(),
    };
    // The same URL sent again (a whole form saved) isn't a new repo: its branch stays.
    let new_repo = input
        .repo_url
        .present()
        .is_some_and(|url| *url != project.repo_url);
    let name = match (new_repo, &url) {
        (true, Some(url)) => Some(first_repo_name(project, url).await?),
        _ => None,
    };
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
    let first_changed =
        input.repo_url.present().is_some() || input.default_branch.present().is_some();
    db::transaction(async |_| {
        update!(project { ..input }).await?;
        let repos = if first_changed {
            project_repos::follow_row(project, name).await?
        } else {
            project_repos::of(project).await?
        };
        let shown = project.to_api(&repos);
        event_log::append("project.updated", &project.id, &shown).await?;
        Ok(shown)
    })
    .await
}

/// The name the first repo gets when a `PATCH` moves it to `url`: refused (422) when another
/// repo of the project has that URL or name.
async fn first_repo_name(project: &Project, url: &str) -> laravel::Result<String> {
    let others: Vec<_> = project_repos::of(project)
        .await?
        .into_iter()
        .skip(1)
        .collect();
    if others.iter().any(|repo| repo.repo_url == url) {
        invalid!(repo_url => "This repo is in the project already.");
    }
    let name = api::ProjectRepo::name_from_url(url);
    if let Some(message) = name_problem(name, others.iter().map(|repo| &repo.name)) {
        invalid!(repo_url => message);
    }
    Ok(name.to_owned())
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
