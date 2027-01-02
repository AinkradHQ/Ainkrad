use ainkrad_protocol::api;
use laravel::model::{Eager, HasMany, Relation, model};
use laravel::time::Timestamp;

use super::ProjectRepo;

/// A project: its repos. Its sessions run on whichever machine Core picks. Deleting one only
/// marks it, so its sessions keep their history.
#[model]
pub struct Project {
    pub id: String,
    pub name: String,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
    #[serde(skip)]
    pub deleted_at: Option<Timestamp>,
    /// The tools its AI Sessions need, as the person set them (`[String]`); null while they
    /// follow the repos.
    pub needs: Option<serde_json::Value>,
    /// What its repos' languages say it needs (`[String]`), from the last read of its facts.
    pub needs_read: Option<serde_json::Value>,
    /// The base branch of every repo without its own (see [`ProjectRepo::starts_from`]).
    pub base_branch: Option<String>,
    /// Told to its AI Sessions to start new branch names with; `""` for nothing, null while the
    /// app that starts one sends its own.
    pub branch_prefix: Option<String>,
    /// Its pull requests open as drafts unless asked otherwise; null for the app's own choice.
    pub pr_draft: Option<bool>,

    /// Load with [`Project::repos_in_order`]: the relation itself has no order.
    #[has_many]
    pub repos: HasMany<ProjectRepo>,
}

impl Project {
    /// What its AI Sessions start new branch names with: its own prefix (an empty one says
    /// none), else `app`'s, the one the app that starts a session sends.
    pub fn prefix_or<'a>(&'a self, app: Option<&'a str>) -> Option<&'a str> {
        (self.branch_prefix.as_deref().or(app)).filter(|prefix| !prefix.is_empty())
    }

    /// Its repos, first to last: pass to `with` or `load`.
    pub fn repos_in_order() -> Eager<Self, ProjectRepo> {
        Self::repos.query(|repos| repos.order_by(ProjectRepo::position))
    }

    /// The project as the API shows it, with its repos (loaded) in order. `repo_url`,
    /// `default_branch` and `base` are the first repo's.
    pub fn to_api(&self) -> api::Project {
        let repos: Vec<api::ProjectRepo> = (self.repos.iter())
            .map(|repo| repo.to_api(self.base_branch.as_deref()))
            .collect();
        let first = repos.first();
        api::Project {
            id: self.id.clone().into(),
            name: self.name.clone(),
            repo_url: first.map(|repo| repo.repo_url.clone()),
            default_branch: first.and_then(|repo| repo.default_branch.clone()),
            base: first.and_then(|repo| repo.base.clone()),
            created_at: self.created_at,
            updated_at: self.updated_at,
            repos,
            needs: self.needed(),
            needs_read: list(self.needs_read.as_ref()),
            needs_own: self.needs.is_some(),
            base_branch: self.base_branch.clone(),
            branch_prefix: self.branch_prefix.clone(),
            pr_draft: self.pr_draft,
        }
    }

    /// The tools its AI Sessions need: the person's own list, else what its repos say.
    pub fn needed(&self) -> Vec<String> {
        list(self.needs.as_ref().or(self.needs_read.as_ref()))
    }
}

/// A stored list of tools; empty for none, or one in a shape this Core doesn't read.
fn list(stored: Option<&serde_json::Value>) -> Vec<String> {
    stored
        .and_then(|tools| serde_json::from_value(tools.clone()).ok())
        .unwrap_or_default()
}
