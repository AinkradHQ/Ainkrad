use ainkrad_protocol::api;
use laravel::model::model;
use laravel::time::Timestamp;

/// A kind of command the person always allows in a project.
#[model]
pub struct PermissionRule {
    #[key]
    pub id: String,
    pub project_id: String,
    /// The command's kind, as [`crate::decisions::permission::kind`] gives it.
    pub kind: String,
    /// The session whose request it was made from.
    pub session_id: Option<String>,
    /// How many requests it has answered.
    pub used: i32,
    pub used_at: Option<Timestamp>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

impl PermissionRule {
    pub fn to_api(&self) -> api::PermissionRule {
        api::PermissionRule {
            id: self.id.clone().into(),
            project_id: self.project_id.clone().into(),
            kind: self.kind.clone(),
            session_id: self.session_id.clone().map(Into::into),
            used: u32::try_from(self.used).unwrap_or_default(),
            used_at: self.used_at,
            created_at: self.created_at,
        }
    }
}
