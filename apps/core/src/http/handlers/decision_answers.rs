use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::session_decisions;

#[laravel::input]
#[validate(authenticated)]
pub struct Answer {
    #[validate(max_length(64))]
    chosen: String,
}

/// `POST /api/decisions/{id}/answer`.
pub async fn store(
    Params(id): Params<String>,
    Valid(input): Valid<Answer>,
) -> laravel::Result<Json<api::Decision>> {
    let decision = session_decisions::answer(&id, &input.chosen).await?;
    crate::brain::suggest::answered(&decision).await;
    Ok(Json(decision.to_api()))
}
