use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::decisions::trust;
use crate::models::Level;

#[laravel::input]
#[validate(authenticated)]
pub struct EditKind {
    level: Level,
}

/// `GET /api/decision-kinds`.
pub async fn index() -> laravel::Result<Json<Vec<api::DecisionKind>>> {
    Ok(Json(trust::kinds().await?))
}

/// `PATCH /api/decision-kinds/{id}`.
pub async fn update(
    Params(id): Params<String>,
    Valid(input): Valid<EditKind>,
) -> laravel::Result<Json<api::DecisionKind>> {
    Ok(Json(trust::set_level(&id, input.level).await?))
}
