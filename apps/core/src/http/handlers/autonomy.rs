use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::decisions::trust;

#[laravel::input]
#[validate(authenticated)]
pub struct EditAutonomy {
    paused: bool,
}

/// `GET /api/autonomy`.
pub async fn show() -> Json<api::Autonomy> {
    Json(api::Autonomy {
        paused: trust::paused().await,
    })
}

/// `PATCH /api/autonomy`.
pub async fn update(Valid(input): Valid<EditAutonomy>) -> laravel::Result<Json<api::Autonomy>> {
    Ok(Json(trust::set_paused(input.paused).await?))
}
