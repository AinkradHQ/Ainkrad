use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::models::SshKey;
use crate::ssh_keys;

#[laravel::input]
#[validate(authenticated)]
pub struct NewKey {
    /// It also becomes a generated key's comment, after the key in `authorized_keys`.
    #[validate(required.message("Give the key a name."), regex(r"\A[A-Za-z0-9._@][A-Za-z0-9._@-]{0,63}\z").message("Name a key with up to 64 letters, digits, ., _, - and @, not starting with -."), unique(SshKey::name).message("Another key has that name."))]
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
