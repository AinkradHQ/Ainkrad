//! A project's repos (M2 E3-5): up to [`MAX_REPOS`], each with a short name unique in the
//! project. The first is also kept on the project's own row, for sessions, which use one repo
//! until they span every repo of their project (P3). Every write locks the project's row first,
//! so concurrent adds and removes keep positions 0, 1, 2… and the limit.

use std::collections::HashMap;
use std::slice;

use ainkrad_protocol::api;
use ainkrad_protocol::ids::ProjectRepoId;
use laravel::db::{self, col};
use laravel::model::{create, update};
use laravel::validation::InvalidInput;

use crate::http::errors::problem;
use crate::http::handlers::project_repos::NewRepo;
use crate::models::{Project, ProjectRepo, Session, State};
use crate::{event_log, github};

/// The most repos one project holds.
pub const MAX_REPOS: usize = 10;
/// A session in one of these may be using a repo's worktree on its machine.
const BUSY: [State; 3] = [State::Starting, State::Working, State::Asking];
/// The longest repo name: it becomes a folder name in a session.
const MAX_NAME: usize = 100;
const BAD_NAME: &str =
    "Give the repo a short name: letters, digits, ., _ and -, starting with a letter or digit.";
const NAME_TAKEN: &str = "Another repo of this project has that name. Give this one another name.";
const URL_TAKEN: &str = "This repo is in the project already.";

/// A repo ready to store: named, and (after [`check`]) its branch checked on GitHub.
pub struct Checked {
    url: String,
    name: String,
    default_branch: Option<String>,
}

impl From<NewRepo> for Checked {
    /// Named as sent, else after its URL.
    fn from(repo: NewRepo) -> Self {
        Self {
            name: repo
                .name
                .unwrap_or_else(|| api::ProjectRepo::name_from_url(&repo.url).to_owned()),
            url: repo.url,
            default_branch: repo.default_branch,
        }
    }
}

/// Names each repo, refuses what the project can't take (see [`refuse`]), and asks GitHub for
/// each branch, as a one-repo project always did. `field(index, name)` is where an error shows,
/// like `repos.2.url`.
pub async fn check(
    repos: Vec<NewRepo>,
    taken: &[ProjectRepo],
    field: impl Fn(usize, &str) -> String,
) -> laravel::Result<Vec<Checked>> {
    let mut checked: Vec<Checked> = repos.into_iter().map(Checked::from).collect();
    refuse(&checked, taken, field)?;
    for repo in &mut checked {
        if let Some(branch) = github::branch_for(&repo.url, repo.default_branch.as_deref()).await? {
            repo.default_branch = Some(branch);
        }
    }
    Ok(checked)
}

/// Where an error shows for the one repo a client from before repos sends in `repo_url`.
pub fn on_repo_url(_index: usize, _field: &str) -> String {
    "repo_url".to_owned()
}

/// 422 when the project would hold more than [`MAX_REPOS`], or a repo's name is bad or taken,
/// or its URL is in the project (or earlier in `repos`) already.
fn refuse(
    repos: &[Checked],
    taken: &[ProjectRepo],
    field: impl Fn(usize, &str) -> String,
) -> laravel::Result<()> {
    let mut errors = InvalidInput::new();
    if taken.len() + repos.len() > MAX_REPOS {
        errors.add(
            field(0, "url"),
            format!("A project holds at most {MAX_REPOS} repos."),
        );
    }
    for (index, repo) in repos.iter().enumerate() {
        let earlier = &repos[..index];
        let mut urls = taken
            .iter()
            .map(|t| &t.repo_url)
            .chain(earlier.iter().map(|c| &c.url));
        if urls.any(|url| *url == repo.url) {
            errors.add(field(index, "url"), URL_TAKEN);
        }
        let names = taken
            .iter()
            .map(|t| &t.name)
            .chain(earlier.iter().map(|c| &c.name));
        if let Some(message) = name_problem(&repo.name, names) {
            errors.add(field(index, "name"), message);
        }
    }
    if errors.is_empty() {
        Ok(())
    } else {
        Err(errors.into())
    }
}

/// Why `name` can't name a repo beside `others`, if it can't. Names are compared ignoring case,
/// since they become folders side by side on a Mac.
fn name_problem<'a>(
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

/// Stores checked repos after `repos` (the project's own), keeps its row on the first, and
/// returns them all. Runs inside the caller's transaction.
pub async fn store(
    project: &mut Project,
    mut repos: Vec<ProjectRepo>,
    new: Vec<Checked>,
) -> laravel::Result<Vec<ProjectRepo>> {
    for repo in new {
        let stored = create!(ProjectRepo {
            id: String::from(ProjectRepoId::generate()),
            project_id: project.id.clone(),
            repo_url: repo.url,
            name: repo.name,
            default_branch: repo.default_branch,
            position: position(repos.len()),
        })
        .await?;
        repos.push(stored);
    }
    follow_first(project, &repos).await?;
    Ok(repos)
}

/// Adds one repo at the end (`POST /projects/{project}/repos`).
pub async fn add(project: &mut Project, input: NewRepo) -> laravel::Result<api::ProjectRepo> {
    let field = |_: usize, name: &str| name.to_owned();
    // Refused before GitHub is asked; checked again under the lock, as another add may have
    // landed while GitHub answered.
    let checked = check(vec![input], &of(project).await?, field).await?;
    db::transaction(async |_| {
        lock(project).await?;
        let taken = of(project).await?;
        refuse(&checked, &taken, field)?;
        let added = taken.len();
        let repos = store(project, taken, checked).await?;
        event_log::append("project.updated", &project.id, project.to_api(&repos)).await?;
        Ok(repos[added].to_api())
    })
    .await
}

/// Removes a repo (`DELETE /projects/{project}/repos/{repo}`); those after it move up. Refused
/// while a session of the project may be using it.
pub async fn remove(project: &mut Project, repo_id: &str) -> laravel::Result<()> {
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
        lock(project).await?;
        // Read under the lock: a second remove of the same repo finds it gone, rather than
        // moving the others up twice.
        let repo = ProjectRepo::find(repo_id)
            .await?
            .ok_or_else(|| problem(404, "Repo not found."))?;
        let repos = drop_repo(project, repo).await?;
        event_log::append("project.updated", &project.id, project.to_api(&repos)).await?;
        Ok(())
    })
    .await
}

/// Makes the first repo say what a `PATCH` left in the project's `repo_url` and
/// `default_branch`, so clients from before repos keep working: a URL edits it (or adds it to a
/// project with none), `null` removes it. Runs inside the caller's transaction, after the
/// project's row changed.
pub async fn follow_row(project: &mut Project) -> laravel::Result<Vec<ProjectRepo>> {
    lock(project).await?;
    let mut repos = of(project).await?;
    let first = (!repos.is_empty()).then(|| repos.remove(0));
    let Some(url) = project.repo_url.clone() else {
        return match first {
            Some(first) => drop_repo(project, first).await,
            None => Ok(repos),
        };
    };
    let new = Checked::from(NewRepo {
        url,
        name: None,
        default_branch: project.default_branch.clone(),
    });
    // A new URL renames the repo after itself: a name the others mustn't have.
    let renamed = first.as_ref().is_none_or(|first| first.repo_url != new.url);
    if renamed {
        refuse(slice::from_ref(&new), &repos, on_repo_url)?;
    }
    let Some(mut first) = first else {
        return store(project, repos, vec![new]).await;
    };
    let name = if renamed {
        new.name
    } else {
        first.name.clone()
    };
    update!(first {
        name,
        repo_url: new.url,
        default_branch: new.default_branch,
    })
    .await?;
    repos.insert(0, first);
    Ok(repos)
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
    let repos = of(project).await?;
    follow_first(project, &repos).await?;
    Ok(repos)
}

/// Copies the first repo to the project's row, or clears it when none is left.
async fn follow_first(project: &mut Project, repos: &[ProjectRepo]) -> laravel::Result<()> {
    let first = repos.first();
    update!(project {
        repo_url: first.map(|repo| repo.repo_url.clone()),
        default_branch: first.and_then(|repo| repo.default_branch.clone()),
    })
    .await
}

/// Locks the project's row until the transaction ends, so two writes to its repos never
/// interleave. Call inside a transaction.
async fn lock(project: &Project) -> laravel::Result<()> {
    let _: Option<String> = db::table("projects")
        .filter(col("id").eq(project.id.as_str()))
        .lock_for_update()
        .value("id")
        .await?;
    Ok(())
}

/// A place in the list as the column stores it; never past [`MAX_REPOS`].
fn position(index: usize) -> i32 {
    i32::try_from(index).unwrap_or(i32::MAX)
}
