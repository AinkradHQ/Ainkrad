use laravel::model::model;
use laravel::time::Timestamp;

use super::device::Kind;

/// A one-time pairing code, stored as its hash.
#[model]
pub struct PairCode {
    #[key]
    pub code_hash: String,
    pub kind: Kind,
    pub expires_at: Timestamp,
    pub used_at: Option<Timestamp>,
    pub created_by: Option<String>,
}
