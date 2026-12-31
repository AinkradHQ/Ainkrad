//! Trying a decision model: one question with a known answer.

use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::decisions::deciders;

/// `POST /api/deciders/{id}/test`.
pub async fn store(Params(id): Params<String>) -> laravel::Result<Json<api::DeciderTest>> {
    Ok(Json(deciders::test(&id).await?))
}
