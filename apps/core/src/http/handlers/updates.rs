use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::updates;

#[laravel::input]
#[validate(authenticated)]
pub struct EditUpdates {
    auto: bool,
}

/// `GET /api/updates`.
pub async fn index() -> laravel::Result<Json<api::Updates>> {
    Ok(Json(updates::state().await?))
}

/// `PATCH /api/updates`.
pub async fn update(Valid(input): Valid<EditUpdates>) -> laravel::Result<Json<api::Updates>> {
    Ok(Json(updates::set_auto(input.auto).await?))
}

/// `POST /api/updates`: the server's update service installs the newer release.
pub async fn store() -> laravel::Result<(StatusCode, Json<api::Updates>)> {
    Ok((StatusCode::ACCEPTED, Json(updates::install().await?)))
}

/// `POST /api/updates/check`.
pub async fn check() -> laravel::Result<Json<api::Updates>> {
    Ok(Json(updates::check().await?))
}
