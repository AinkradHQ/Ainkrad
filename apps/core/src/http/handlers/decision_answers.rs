use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::{decisions, sessions};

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
    let decision = decisions::answer(&id, &input.chosen).await?;
    sessions::decided(&decision).await?;
    Ok(Json(decision.to_api()))
}
