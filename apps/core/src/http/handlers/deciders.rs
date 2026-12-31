//! The catalog of decision models.

use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::decisions::deciders::{self, Edit};
use crate::models::Shape;

#[laravel::input]
#[validate(authenticated)]
pub struct EditDecider {
    #[validate(max_length(80))]
    name: String,
    shape: Shape,
    #[validate(max_length(300))]
    address: String,
    #[validate(max_length(200))]
    model: String,
    /// Left out or empty: the saved key stays, while the address does.
    #[validate(max_length(500))]
    key: Option<String>,
}

impl From<EditDecider> for Edit {
    fn from(input: EditDecider) -> Self {
        Self {
            name: input.name,
            shape: input.shape,
            address: input.address,
            model: input.model,
            key: input.key,
        }
    }
}

/// `GET /api/deciders`.
pub async fn index() -> laravel::Result<Json<Vec<api::Decider>>> {
    let deciders = deciders::list().await?;
    Ok(Json(
        deciders.iter().map(|decider| decider.to_api()).collect(),
    ))
}

/// `POST /api/deciders`.
pub async fn store(Valid(input): Valid<EditDecider>) -> laravel::Result<Json<api::Decider>> {
    Ok(Json(deciders::add(input.into()).await?.to_api()))
}

/// `PUT /api/deciders/{id}`.
pub async fn update(
    Params(id): Params<String>,
    Valid(input): Valid<EditDecider>,
) -> laravel::Result<Json<api::Decider>> {
    Ok(Json(deciders::change(&id, input.into()).await?.to_api()))
}

/// `DELETE /api/deciders/{id}`.
pub async fn destroy(Params(id): Params<String>) -> laravel::Result<StatusCode> {
    deciders::remove(&id).await?;
    Ok(StatusCode::NO_CONTENT)
}
