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

    /// Load with [`Project::repos_in_order`]: the relation itself has no order.
    #[has_many]
    pub repos: HasMany<ProjectRepo>,
}

impl Project {
    /// Its repos, first to last: pass to `with` or `load`.
    pub fn repos_in_order() -> Eager<Self, ProjectRepo> {
        Self::repos.query(|repos| repos.order_by(ProjectRepo::position))
    }

    /// The project as the API shows it, with its repos (loaded) in order. `repo_url` and
    /// `default_branch` are the first repo's, for clients from before repos.
    pub fn to_api(&self) -> api::Project {
        let first = self.repos.first();
        api::Project {
            id: self.id.clone().into(),
            name: self.name.clone(),
            repo_url: first.map(|repo| repo.repo_url.clone()),
            default_branch: first.and_then(|repo| repo.default_branch.clone()),
            created_at: self.created_at,
            updated_at: self.updated_at,
            repos: self.repos.iter().map(ProjectRepo::to_api).collect(),
            needs: self.needed(),
            needs_read: list(self.needs_read.as_ref()),
            needs_own: self.needs.is_some(),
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
