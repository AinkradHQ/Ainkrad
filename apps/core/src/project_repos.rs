//! A project's repos (M2 E3-5): up to [`MAX_REPOS`], each with a short name unique in the
//! project. Every write locks the project's row first, so concurrent adds and removes keep
//! positions 0, 1, 2… and the limit.

use std::slice;

use ainkrad_protocol::api;
use ainkrad_protocol::ids::ProjectRepoId;
use laravel::db::{self, col};
use laravel::model::{create, update};
use laravel::validation::{InvalidInput, Sometimes};

use crate::http::errors::problem;
use crate::http::handlers::project_repos::NewRepo;
use crate::models::{Project, ProjectRepo, Session, State};
use crate::{event_log, github};

/// The most repos one project holds.
pub const MAX_REPOS: usize = 10;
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
    base_branch: Option<String>,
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
            base_branch: repo.base_branch,
        }
    }
}

/// Names each repo, refuses what the project can't take (see [`refuse`]), and asks GitHub for
/// each branch, as a one-repo project always did. `field(index, name)` is where an error shows,
/// like `repos.2.url`.
pub async fn check(
    repos: Vec<NewRepo>,
    taken: &[ProjectRepo],
    project_base: Option<&str>,
    field: impl Fn(usize, &str) -> String,
) -> laravel::Result<Vec<Checked>> {
    let mut checked: Vec<Checked> = repos.into_iter().map(Checked::from).collect();
    refuse(&checked, taken, field)?;
    for repo in &mut checked {
        if let Some(branch) = github::branch_for(&repo.url, repo.default_branch.as_deref()).await? {
            repo.default_branch = Some(branch);
        }
        if let Some(base) = repo.base_branch.as_deref().or(project_base) {
            has_base(&repo.url, base).await?;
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

/// Stores checked repos after the project's first `start`, and loads them all into the
/// project. Runs inside the caller's transaction.
pub async fn store(project: &mut Project, start: usize, new: Vec<Checked>) -> laravel::Result<()> {
    for (index, repo) in (start..).zip(new) {
        create!(ProjectRepo {
            id: String::from(ProjectRepoId::generate()),
            project_id: project.id.clone(),
            repo_url: repo.url,
            name: repo.name,
            default_branch: repo.default_branch,
            base_branch: repo.base_branch,
            position: position(index),
        })
        .await?;
    }
    project.load(Project::repos_in_order()).await
}

/// Adds one repo at the end (`POST /projects/{project}/repos`).
pub async fn add(project: &mut Project, input: NewRepo) -> laravel::Result<api::ProjectRepo> {
    let field = |_: usize, name: &str| name.to_owned();
    project.load(Project::repos_in_order()).await?;
    // Refused before GitHub is asked; checked again under the lock, as another add may have
    // landed while GitHub answered.
    let base = project.base_branch.as_deref();
    let checked = check(vec![input], &project.repos, base, field).await?;
    db::transaction(async |_| {
        lock(project).await?;
        project.load(Project::repos_in_order()).await?;
        refuse(&checked, &project.repos, field)?;
        let added = project.repos.len();
        store(project, added, checked).await?;
        event_log::append("project.updated", &project.id, project.to_api()).await?;
        Ok(project.repos[added].to_api(project.base_branch.as_deref()))
    })
    .await
}

/// 422, naming the repo, unless the repo at `url` has the base branch it is to work from (as
/// far as GitHub says: see [`github::branch_for`]).
pub async fn has_base(url: &str, base: &str) -> laravel::Result<()> {
    github::branch_for(url, Some(base)).await.map(drop)
}

/// Sets a repo's own base branch; `None` follows the project's again. Either way the repo is
/// checked for the branch it then works from.
pub async fn set_base(
    project: &mut Project,
    mut repo: ProjectRepo,
    base_branch: Option<String>,
) -> laravel::Result<api::Project> {
    if let Some(branch) = base_branch.as_deref().or(project.base_branch.as_deref()) {
        has_base(&repo.repo_url, branch).await?;
    }
    db::transaction(async |_| {
        lock(project).await?;
        update!(repo { base_branch }).await?;
        project.load(Project::repos_in_order()).await?;
        let shown = project.to_api();
        event_log::append("project.updated", &project.id, &shown).await?;
        Ok(shown)
    })
    .await
}

/// Removes a repo (`DELETE /projects/{project}/repos/{repo}`); those after it move up. Refused
/// while a session of the project may be using it: checked under the lock that
/// `sessions::create` takes too, so a session can't start on the repo while it goes.
pub async fn remove(project: &mut Project, repo_id: &str) -> laravel::Result<()> {
    db::transaction(async |_| {
        lock(project).await?;
        let busy = Session::query()
            .filter(Session::project_id.eq(&project.id) & Session::state.is_in(State::BUSY))
            .exists()
            .await?;
        if busy {
            return Err(problem(
                409,
                "A session of this project is working; try again when it stops.",
            ));
        }
        // Read under the lock: a second remove of the same repo finds it gone, rather than
        // moving the others up twice.
        let repo = ProjectRepo::find(repo_id)
            .await?
            .ok_or_else(|| problem(404, "Repo not found."))?;
        drop_repo(project, repo).await?;
        project.load(Project::repos_in_order()).await?;
        event_log::append("project.updated", &project.id, project.to_api()).await?;
        Ok(())
    })
    .await
}

/// Edits the first repo as a client from before repos asks, through `repo_url` and
/// `default_branch`: a URL edits it (or adds it to a project with none), `null` removes it, and
/// a field left out keeps what the repo has. Runs inside the caller's transaction.
pub async fn edit_first(
    project: &mut Project,
    url: Sometimes<Option<String>>,
    branch: Sometimes<Option<String>>,
) -> laravel::Result<()> {
    lock(project).await?;
    project.load(Project::repos_in_order()).await?;
    let (first, others) = match project.repos.split_first() {
        Some((first, others)) => (Some(first.clone()), others.to_vec()),
        None => (None, Vec::new()),
    };
    let url = match url {
        Sometimes::Present(url) => url,
        Sometimes::Missing => first.as_ref().map(|first| first.repo_url.clone()),
    };
    let Some(url) = url else {
        return match first {
            Some(first) => drop_repo(project, first).await,
            None => Ok(()),
        };
    };
    let default_branch = match branch {
        Sometimes::Present(branch) => branch,
        Sometimes::Missing => first
            .as_ref()
            .and_then(|first| first.default_branch.clone()),
    };
    let new = Checked::from(NewRepo {
        url,
        name: None,
        default_branch,
        base_branch: None,
    });
    // A new URL renames the repo after itself: a name the others mustn't have.
    let renamed = first.as_ref().is_none_or(|first| first.repo_url != new.url);
    if renamed {
        refuse(slice::from_ref(&new), &others, on_repo_url)?;
    }
    let Some(mut first) = first else {
        return store(project, 0, vec![new]).await;
    };
    // A base set for the repo at the old address says nothing of the one at the new.
    let base_branch = first.base_branch.clone().filter(|_| !renamed);
    let name = if renamed {
        new.name
    } else {
        first.name.clone()
    };
    update!(first {
        name,
        repo_url: new.url,
        default_branch: new.default_branch,
        base_branch,
    })
    .await
}

/// Puts a project's first repo on a project with none, and does nothing to one that has them:
/// projects from before repos. Only the migration that made repos runs it, while projects still
/// had their own `repo_url`.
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

/// Deletes one repo and moves those after it up.
async fn drop_repo(project: &Project, repo: ProjectRepo) -> laravel::Result<()> {
    let after = repo.position;
    repo.delete().await?;
    update!(ProjectRepo::query()
        .filter(ProjectRepo::project_id.eq(&project.id) & ProjectRepo::position.gt(after))
    {
        position -= 1,
    })
    .await?;
    Ok(())
}

/// Locks the project's row until the transaction ends, so two writes to its repos (or a write
/// and a session start) never interleave. Call inside a transaction.
pub(crate) async fn lock(project: &Project) -> laravel::Result<()> {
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
