use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::models::SshKey;
use crate::ssh_keys;

#[laravel::input]
#[validate(authenticated)]
pub struct NewKey {
    #[validate(required, max_length(100), unique(SshKey::name).message("Another key has that name."), not_regex(r"[\x00-\x1f\x7f]").message("A name can't hold control characters."))]
    name: String,
    /// An OpenSSH private key to import; one is generated when left out.
    #[validate(max_length(16384))]
    private_key: Option<String>,
}

/// `GET /api/ssh-keys`.
pub async fn index() -> laravel::Result<Json<Vec<api::SshKey>>> {
    Ok(Json(ssh_keys::list().await?))
}

/// `POST /api/ssh-keys`: generates an ed25519 key, or imports one.
pub async fn store(
    Valid(input): Valid<NewKey>,
) -> laravel::Result<(StatusCode, Json<api::SshKey>)> {
    let key = ssh_keys::create(input.name, input.private_key).await?;
    Ok((StatusCode::CREATED, Json(key)))
}

/// `DELETE /api/ssh-keys/{id}`.
pub async fn destroy(Params(id): Params<String>) -> laravel::Result<StatusCode> {
    ssh_keys::delete(&id).await?;
    Ok(StatusCode::NO_CONTENT)
}
