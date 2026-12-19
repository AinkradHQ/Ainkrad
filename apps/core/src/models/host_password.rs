use laravel::crypt::Encrypted;
use laravel::model::model;
use laravel::time::Timestamp;

/// A host's stored password: never serialized, never in an event or a log.
#[model]
pub struct HostPassword {
    #[key]
    pub host_id: String,
    #[serde(skip)]
    pub password: Encrypted<String>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}
