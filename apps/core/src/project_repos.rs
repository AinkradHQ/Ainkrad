//! A project's repos (M2 E3-5): up to [`MAX_REPOS`], each with a short name unique in the
//! project. The first is also kept on the project's own row, for sessions, which use one repo
//! until they span every repo of their project (P3).

use std::collections::HashMap;

use ainkrad_protocol::api;
use ainkrad_protocol::ids::ProjectRepoId;
use laravel::db;
use laravel::model::{create, update};
use laravel::validation::InvalidInput;

use crate::http::errors::problem;
use crate::http::handlers::projects::NewRepo;
use crate::models::{Project, ProjectRepo, Session, State};
use crate::{event_log, github};

/// The most repos one project holds.
pub const MAX_REPOS: usize = 10;
/// A session in one of these may be using a repo's worktree on its machine.
const BUSY: [State; 3] = [State::Starting, State::Working, State::Asking];
/// The longest repo name: it becomes a folder name in a session.
const MAX_NAME: usize = 100;
const TOO_MANY: &str = "A project holds at most 10 repos.";
const BAD_NAME: &str =
    "Give the repo a short name: letters, digits, ., _ and -, starting with a letter or digit.";
const NAME_TAKEN: &str = "Another repo of this project has that name. Give this one another name.";
const URL_TAKEN: &str = "This repo is in the project already.";

/// A repo ready to store: named, and its branch checked on GitHub.
pub struct Checked {
    url: String,
    name: String,
    default_branch: Option<String>,
}

/// Names each repo after its URL unless a name was sent, refuses names and URLs the project (or
/// the list) already has, and asks GitHub for each branch, as a one-repo project always did.
/// `field(index, name)` is where an error shows, like `repos.2.url`.
pub async fn check(
    repos: Vec<NewRepo>,
    taken: &[ProjectRepo],
    field: impl Fn(usize, &str) -> String,
) -> laravel::Result<Vec<Checked>> {
    let mut errors = InvalidInput::new();
    if taken.len() + repos.len() > MAX_REPOS {
        errors.add(field(0, "url"), TOO_MANY);
    }
    let mut checked: Vec<Checked> = Vec::with_capacity(repos.len());
    for (index, repo) in repos.into_iter().enumerate() {
        let name = repo
            .name
            .unwrap_or_else(|| api::ProjectRepo::name_from_url(&repo.url).to_owned());
        let names = taken
            .iter()
            .map(|t| &t.name)
            .chain(checked.iter().map(|c| &c.name));
        if let Some(message) = name_problem(&name, names) {
            errors.add(field(index, "name"), message);
        }
        let mut urls = taken
            .iter()
            .map(|t| &t.repo_url)
            .chain(checked.iter().map(|c| &c.url));
        if urls.any(|url| *url == repo.url) {
            errors.add(field(index, "url"), URL_TAKEN);
        }
        checked.push(Checked {
            url: repo.url,
            name,
            default_branch: repo.default_branch,
        });
    }
    if !errors.is_empty() {
        return Err(errors.into());
    }
    for repo in &mut checked {
        if let Some(branch) = github::branch_for(&repo.url, repo.default_branch.as_deref()).await? {
            repo.default_branch = Some(branch);
        }
    }
    Ok(checked)
}

/// Why `name` can't name a repo beside `others`, if it can't. Names are compared ignoring case,
/// since they become folders side by side on a Mac.
pub fn name_problem<'a>(
    name: &str,
    mut others: impl Iterator<Item = &'a String>,
) -> Option<&'static str> {
    let plain = name.len() <= MAX_NAME
        && name.starts_with(|c: char| c.is_ascii_alphanumeric())
        && name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "._-".contains(c));
    if !plain {
        Some(BAD_NAME)
    } else if others.any(|other| other.eq_ignore_ascii_case(name)) {
        Some(NAME_TAKEN)
    } else {
        None
    }
}

/// The project's repos, first to last.
pub async fn of(project: &Project) -> laravel::Result<Vec<ProjectRepo>> {
    ProjectRepo::query()
        .filter(ProjectRepo::project_id.eq(&project.id))
        .order_by(ProjectRepo::position)
        .get()
        .await
}

/// The repos of every project listed, by project id, each first to last.
pub async fn of_all(projects: &[Project]) -> laravel::Result<HashMap<String, Vec<ProjectRepo>>> {
    let ids: Vec<&str> = projects.iter().map(|p| p.id.as_str()).collect();
    let mut found: HashMap<String, Vec<ProjectRepo>> = HashMap::new();
    for repo in ProjectRepo::query()
        .filter(ProjectRepo::project_id.is_in(ids))
        .order_by(ProjectRepo::position)
        .get()
        .await?
    {
        found.entry(repo.project_id.clone()).or_default().push(repo);
    }
    Ok(found)
}

/// Stores checked repos after those the project has, keeps its row on the first, and returns
/// them all. Runs inside the caller's transaction.
pub async fn store(
    project: &mut Project,
    repos: Vec<Checked>,
) -> laravel::Result<Vec<ProjectRepo>> {
    let start = of(project).await?.len();
    for (index, repo) in repos.into_iter().enumerate() {
        create!(ProjectRepo {
            id: String::from(ProjectRepoId::generate()),
            project_id: project.id.clone(),
            repo_url: repo.url,
            name: repo.name,
            default_branch: repo.default_branch,
            position: position(start + index),
        })
        .await?;
    }
    follow_first(project).await
}

/// Adds one repo at the end (`POST /projects/{project}/repos`).
pub async fn add(project: &mut Project, input: NewRepo) -> laravel::Result<api::ProjectRepo> {
    let taken = of(project).await?;
    let checked = check(vec![input], &taken, |_, field| field.to_owned()).await?;
    db::transaction(async |_| {
        let repos = store(project, checked).await?;
        event_log::append("project.updated", &project.id, project.to_api(&repos)).await?;
        repos
            .last()
            .map(ProjectRepo::to_api)
            .ok_or_else(|| problem(500, "The repo wasn't stored."))
    })
    .await
}

/// Removes a repo (`DELETE /projects/{project}/repos/{repo}`); those after it move up. Refused
/// while a session of the project may be using it.
pub async fn remove(project: &mut Project, repo: ProjectRepo) -> laravel::Result<()> {
    let busy = Session::query()
        .filter(Session::project_id.eq(&project.id) & Session::state.is_in(BUSY))
        .exists()
        .await?;
    if busy {
        return Err(problem(
            409,
            "A session of this project is working; try again when it stops.",
        ));
    }
    db::transaction(async |_| {
        let repos = drop_repo(project, repo).await?;
        event_log::append("project.updated", &project.id, project.to_api(&repos)).await?;
        Ok(())
    })
    .await
}

/// Makes the first repo say what a `PATCH` sent in `repo_url` and `default_branch`, so clients
/// from before repos keep working: a URL edits it (or adds it to a project with none), `null`
/// removes it. Runs inside the caller's transaction, after the project's row changed.
pub async fn follow_row(
    project: &mut Project,
    name: Option<String>,
) -> laravel::Result<Vec<ProjectRepo>> {
    let repos = of(project).await?;
    match (project.repo_url.clone(), repos.into_iter().next()) {
        (Some(url), Some(mut first)) => {
            update!(first {
                name: name.unwrap_or_else(|| first.name.clone()),
                repo_url: url,
                default_branch: project.default_branch.clone(),
            })
            .await?;
            of(project).await
        }
        (Some(url), None) => {
            let checked = Checked {
                name: name.unwrap_or_else(|| api::ProjectRepo::name_from_url(&url).to_owned()),
                url,
                default_branch: project.default_branch.clone(),
            };
            store(project, vec![checked]).await
        }
        (None, Some(first)) => drop_repo(project, first).await,
        (None, None) => Ok(Vec::new()),
    }
}

/// Puts a project's first repo on a project with none, and does nothing to one that has them:
/// projects from before repos (the migration), or rows written by hand.
pub async fn backfill() -> laravel::Result<()> {
    let rows = db::query!(
        "SELECT id, repo_url, default_branch FROM projects WHERE repo_url IS NOT NULL \
         AND NOT EXISTS (SELECT 1 FROM project_repos WHERE project_id = projects.id)"
    )
    .select()
    .await?;
    for row in rows {
        let project_id: String = row.try_get("id")?;
        let url: String = row.try_get("repo_url")?;
        let default_branch: Option<String> = row.try_get("default_branch")?;
        let id = String::from(ProjectRepoId::generate());
        let name = api::ProjectRepo::name_from_url(&url).to_owned();
        db::query!(
            "INSERT INTO project_repos \
             (id, project_id, repo_url, name, default_branch, position, created_at, updated_at) \
             VALUES ({id}, {project_id}, {url}, {name}, {default_branch}, 0, NOW(), NOW())"
        )
        .insert()
        .await?;
    }
    Ok(())
}

/// Deletes one repo, moves those after it up, and keeps the project's row on the first.
async fn drop_repo(project: &mut Project, repo: ProjectRepo) -> laravel::Result<Vec<ProjectRepo>> {
    let after = repo.position;
    repo.delete().await?;
    update!(ProjectRepo::query()
        .filter(ProjectRepo::project_id.eq(&project.id) & ProjectRepo::position.gt(after))
    {
        position -= 1,
    })
    .await?;
    follow_first(project).await
}

/// Copies the first repo to the project's row, or clears it when none is left.
async fn follow_first(project: &mut Project) -> laravel::Result<Vec<ProjectRepo>> {
    let repos = of(project).await?;
    let first = repos.first();
    update!(project {
        repo_url: first.map(|repo| repo.repo_url.clone()),
        default_branch: first.and_then(|repo| repo.default_branch.clone()),
    })
    .await?;
    Ok(repos)
}

/// A place in the list as the column stores it; never past [`MAX_REPOS`].
fn position(index: usize) -> i32 {
    i32::try_from(index).unwrap_or(i32::MAX)
}
