use ainkrad_protocol::api;
use laravel::model::model;
use laravel::time::Timestamp;

use super::ProjectRepo;

/// A project: its repos and the machine its sessions run on. Deleting one only marks it, so its
/// sessions keep their history.
#[model]
pub struct Project {
    pub id: String,
    pub name: String,
    /// The first repo (`ProjectRepo` at position 0), kept here for sessions until they span
    /// every repo of their project (M2 E3-5 P3).
    pub repo_url: Option<String>,
    /// The first repo's branch, kept like `repo_url`.
    pub default_branch: Option<String>,
    pub runner_id: Option<String>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
    #[serde(skip)]
    pub deleted_at: Option<Timestamp>,
}

impl Project {
    /// The project as the API shows it, with its repos in order.
    pub fn to_api(&self, repos: &[ProjectRepo]) -> api::Project {
        api::Project {
            id: self.id.clone().into(),
            name: self.name.clone(),
            repo_url: self.repo_url.clone(),
            default_branch: self.default_branch.clone(),
            runner_id: self.runner_id.clone().map(Into::into),
            created_at: self.created_at,
            updated_at: self.updated_at,
            repos: repos.iter().map(ProjectRepo::to_api).collect(),
        }
    }
}
