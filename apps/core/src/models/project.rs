use ainkrad_protocol::api;
use laravel::model::model;
use laravel::time::Timestamp;

/// A project: one repo (v1) and the machine its sessions run on. Deleting one only marks it, so
/// its sessions keep their history.
#[model]
pub struct Project {
    pub id: String,
    pub name: String,
    pub repo_url: Option<String>,
    pub default_branch: Option<String>,
    pub runner_id: Option<String>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
    #[serde(skip)]
    pub deleted_at: Option<Timestamp>,
}

impl Project {
    /// The project as the API shows it.
    pub fn to_api(&self) -> api::Project {
        api::Project {
            id: self.id.clone().into(),
            name: self.name.clone(),
            repo_url: self.repo_url.clone(),
            default_branch: self.default_branch.clone(),
            runner_id: self.runner_id.clone().map(Into::into),
            created_at: self.created_at,
            updated_at: self.updated_at,
        }
    }
}
