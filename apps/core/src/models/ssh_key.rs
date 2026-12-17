use ainkrad_protocol::api;
use ainkrad_protocol::ids::HostId;
use laravel::crypt::Encrypted;
use laravel::model::model;
use laravel::time::Timestamp;

/// An SSH key for hosts. `private_key` is the OpenSSH private key, encrypted with APP_KEY:
/// never serialized, never in an event or a log.
#[model]
pub struct SshKey {
    pub id: String,
    pub name: String,
    /// ssh's name for its type, like `ssh-ed25519`.
    pub kind: String,
    pub public_key: String,
    pub fingerprint: String,
    /// It has a passphrase (ssh asks for it in the terminal; Core never sees it).
    pub encrypted: bool,
    #[serde(skip)]
    pub private_key: Encrypted<String>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

impl SshKey {
    /// As the API shows it, with the hosts that use it.
    pub fn to_api(&self, used_by: Vec<HostId>) -> api::SshKey {
        api::SshKey {
            id: self.id.clone().into(),
            name: self.name.clone(),
            kind: self.kind.clone(),
            public_key: self.public_key.clone(),
            fingerprint: self.fingerprint.clone(),
            encrypted: self.encrypted,
            created_at: self.created_at,
            used_by,
        }
    }
}
