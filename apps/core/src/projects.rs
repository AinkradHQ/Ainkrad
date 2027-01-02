//! Projects: each write and its `project.*` event commit together.

use ainkrad_protocol::api;
use ainkrad_protocol::api::tools::{self, TOOLS};
use ainkrad_protocol::ids::ProjectId;
use laravel::db;
use laravel::model::{create, update};
use laravel::validation::{Sometimes, invalid};

use crate::http::errors::problem;
use crate::http::handlers::project_repos::NewRepo;
use crate::http::handlers::projects::{EditProject, NewProject};
use crate::http::present;
use crate::models::Project;
use crate::project_repos;
use crate::{branch_names, event_log, github};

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
                base_branch: None,
            };
            project_repos::check(vec![repo], &[], None, project_repos::on_repo_url).await?
        }
        None => {
            let repos = std::mem::take(&mut input.repos);
            project_repos::check(repos, &[], None, |index, field| {
                format!("repos.{index}.{field}")
            })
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
    let address = (input.repo_url.present().cloned().flatten()).filter(|_| new_repo);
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
    // The person's own list of tools, or null to follow the repos again.
    let mut needs = std::mem::replace(&mut input.needs, Sometimes::Missing);
    if matches!(input.needs_own, Sometimes::Present(false)) {
        needs = Sometimes::Present(None);
    }
    if let Some(unknown) = (needs.present().iter().copied().flatten().flatten())
        .find(|tool| !TOOLS.contains(&tool.as_str()))
    {
        return Err(problem(
            422,
            format!("Ainkrad doesn't look for `{unknown}` yet."),
        ));
    }
    // The project's own base, prefix and draft choice. `""` arrives as null.
    let base = std::mem::replace(&mut input.base_branch, Sometimes::Missing);
    let prefix = std::mem::replace(&mut input.branch_prefix, Sometimes::Missing);
    let prefix = present(prefix).map(|prefix| prefix.unwrap_or_default().trim().to_owned());
    let prefix = own(&input.branch_prefix_own, prefix);
    if let Some(Some(prefix)) = &prefix
        && !prefix.is_empty()
        && !branch_names::prefix_ok(prefix)
    {
        invalid!("branch_prefix" => branch_names::BAD_PREFIX);
    }
    let draft = std::mem::replace(&mut input.pr_draft, Sometimes::Missing);
    let draft = own(&input.pr_draft_own, present(draft));
    // Every repo that follows the project's base must have it: all of them when the base is
    // sent, and the first when its address changes (which gives up its own).
    let follows = match &base {
        Sometimes::Present(branch) => branch.as_deref(),
        Sometimes::Missing => project.base_branch.as_deref(),
    };
    if let Some(branch) = follows {
        if let Some(address) = &address {
            project_repos::has_base(address, branch).await?;
        }
        if base.present().is_some() {
            let others = project.repos.iter().skip(usize::from(new_repo));
            for repo in others.filter(|repo| repo.base_branch.is_none()) {
                project_repos::has_base(&repo.repo_url, branch).await?;
            }
        }
    }
    let url = std::mem::replace(&mut input.repo_url, Sometimes::Missing);
    let branch = std::mem::replace(&mut input.default_branch, Sometimes::Missing);
    let first_changed = url.present().is_some() || branch.present().is_some();
    db::transaction(async |_| {
        update!(project { ..input }).await?;
        if let Sometimes::Present(needs) = needs {
            let needs = needs.map(|needs| serde_json::json!(needs));
            update!(project { needs }).await?;
        }
        if let Sometimes::Present(base_branch) = base {
            update!(project { base_branch }).await?;
        }
        if let Some(branch_prefix) = prefix {
            update!(project { branch_prefix }).await?;
        }
        if let Some(pr_draft) = draft {
            update!(project { pr_draft }).await?;
        }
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

/// What to store of a setting the project may keep as its own: nothing to change, the value
/// sent, or null (`own: false`) to take the app's again.
fn own<T>(own: &Sometimes<bool>, sent: Option<T>) -> Option<Option<T>> {
    match own {
        Sometimes::Present(false) => Some(None),
        _ => sent.map(Some),
    }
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

/// Keeps what the repos of `project` say it needs, from their `languages` on GitHub, and tells
/// the apps when that changed. Nothing changes while no repo could be read.
// ponytail: one repo of several that GitHub refuses for a moment takes its tools off the list
// until the next read; keep each repo's own list if that ever shows.
pub async fn read_needs(project: &mut Project, facts: &api::ProjectFacts) -> laravel::Result<()> {
    let mut repos = (facts.repos.iter()).filter(|repo| repo.fetch_state == api::FetchState::Ok);
    let Some(first) = repos.next() else {
        return Ok(());
    };
    let said: Vec<&str> = (std::iter::once(first).chain(repos))
        .flat_map(|repo| &repo.languages)
        .filter_map(|language| tools::for_language(&language.name))
        .collect();
    let needs: Vec<&str> = (TOOLS.into_iter())
        .filter(|tool| said.contains(tool))
        .collect();
    let read = serde_json::json!(needs);
    if project.needs_read.as_ref() == Some(&read) {
        return Ok(());
    }
    db::transaction(async |_| {
        update!(project { needs_read: read }).await?;
        // Read again: a change saved while GitHub was asked must not go back to the apps.
        if let Some(mut stored) = Project::find(&project.id).await?
            && stored.deleted_at.is_none()
        {
            stored.load(Project::repos_in_order()).await?;
            event_log::append("project.updated", &stored.id, &stored.to_api()).await?;
        }
        Ok(())
    })
    .await
}
