use ainkrad_protocol::api;
use laravel::model::{Eager, HasMany, Relation, model};
use laravel::time::Timestamp;

use super::ProjectRepo;

/// A project: its repos and the machine its sessions run on. Deleting one only marks it, so its
/// sessions keep their history.
#[model]
pub struct Project {
    pub id: String,
    pub name: String,
    pub runner_id: Option<String>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
    #[serde(skip)]
    pub deleted_at: Option<Timestamp>,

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
            runner_id: self.runner_id.clone().map(Into::into),
            created_at: self.created_at,
            updated_at: self.updated_at,
            repos: self.repos.iter().map(ProjectRepo::to_api).collect(),
        }
    }
}
