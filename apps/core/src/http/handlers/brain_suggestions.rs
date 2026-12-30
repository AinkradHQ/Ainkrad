//! The Brain's suggestions: the lessons that wait for the person's answer, and the model that
//! words them.

use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::brain::{suggest, writer};

#[laravel::input]
#[validate(authenticated)]
pub struct EditWriter {
    /// Left out or empty: no writer, and its key is forgotten.
    #[validate(max_length(300))]
    address: Option<String>,
    #[validate(max_length(200))]
    model: Option<String>,
    /// Left out: the saved key stays, while the address does.
    #[validate(max_length(500))]
    key: Option<String>,
    #[validate(min_value(1), max_value(500))]
    daily: Option<u32>,
}

/// `GET /api/brain/suggestions`.
pub async fn index() -> laravel::Result<Json<Vec<api::Suggestion>>> {
    Ok(Json(suggest::list().await?))
}

/// `GET /api/brain/writer`.
pub async fn writer() -> laravel::Result<Json<api::BrainWriter>> {
    Ok(Json(writer::get().await?))
}

/// `PUT /api/brain/writer`. The turns that waited for a writer are looked at right away.
pub async fn set_writer(
    Valid(input): Valid<EditWriter>,
) -> laravel::Result<Json<api::BrainWriter>> {
    let set = writer::set(writer::Edit {
        address: input.address.unwrap_or_default(),
        model: input.model.unwrap_or_default(),
        key: input.key,
        daily: input.daily,
    })
    .await?;
    laravel::task::spawn(async {
        if let Err(error) = suggest::pass().await {
            tracing::warn!(%error, "couldn't look for lessons after the writer was set");
        }
    });
    Ok(Json(set))
}
