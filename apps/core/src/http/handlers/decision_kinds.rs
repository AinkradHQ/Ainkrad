use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::decisions;
use crate::models::Mode;

#[laravel::input]
#[validate(authenticated)]
pub struct EditKind {
    mode: Mode,
}

/// `GET /api/decision-kinds`.
pub async fn index() -> Json<Vec<api::DecisionKind>> {
    Json(decisions::kinds().await)
}

/// `PATCH /api/decision-kinds/{id}`.
pub async fn update(
    Params(id): Params<String>,
    Valid(input): Valid<EditKind>,
) -> laravel::Result<Json<api::DecisionKind>> {
    Ok(Json(decisions::set_mode(&id, input.mode).await?))
}
