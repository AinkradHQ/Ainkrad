//! The Brain's suggestions: the lessons that wait for the person's answer.

use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::brain::suggest;

/// `GET /api/brain/suggestions`.
pub async fn index() -> laravel::Result<Json<Vec<api::Suggestion>>> {
    Ok(Json(suggest::list().await?))
}
