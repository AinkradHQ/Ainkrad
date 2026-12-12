use ainkrad_protocol::api;
use laravel::model::model;
use laravel::time::Timestamp;

/// One repo of a project, in its place among the others. The first is also kept on the
/// project's own row.
#[model]
pub struct ProjectRepo {
    pub id: String,
    pub project_id: String,
    pub repo_url: String,
    pub name: String,
    pub default_branch: Option<String>,
    pub position: i32,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

impl ProjectRepo {
    /// The repo as the API shows it.
    pub fn to_api(&self) -> api::ProjectRepo {
        api::ProjectRepo {
            id: self.id.clone().into(),
            name: self.name.clone(),
            repo_url: self.repo_url.clone(),
            default_branch: self.default_branch.clone(),
            position: u32::try_from(self.position).unwrap_or_default(),
        }
    }
}
