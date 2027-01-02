use ainkrad_protocol::api;
use laravel::model::model;
use laravel::time::Timestamp;

/// One repo of a project, in its place among the others.
#[model]
pub struct ProjectRepo {
    pub id: String,
    pub project_id: String,
    pub repo_url: String,
    pub name: String,
    pub default_branch: Option<String>,
    /// Set for this repo alone, over the project's.
    pub base_branch: Option<String>,
    pub position: i32,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

impl ProjectRepo {
    /// The branch new work starts from: the repo's own, else the project's (`project`), else
    /// the repo's default.
    pub fn starts_from<'a>(&'a self, project: Option<&'a str>) -> Option<&'a str> {
        (self.base_branch.as_deref())
            .or(project)
            .or(self.default_branch.as_deref())
    }

    /// The repo as the API shows it, in a project whose base branch is `project`.
    pub fn to_api(&self, project: Option<&str>) -> api::ProjectRepo {
        api::ProjectRepo {
            id: self.id.clone().into(),
            name: self.name.clone(),
            repo_url: self.repo_url.clone(),
            default_branch: self.default_branch.clone(),
            base: self.starts_from(project).map(str::to_owned),
            base_branch: self.base_branch.clone(),
            position: u32::try_from(self.position).unwrap_or_default(),
        }
    }
}
