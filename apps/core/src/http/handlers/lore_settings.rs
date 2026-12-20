use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::lore::settings;

#[laravel::input]
#[validate(authenticated)]
pub struct EditSettings {
    ai_access: Option<bool>,
}

/// `GET /api/lore/settings`.
pub async fn show() -> laravel::Result<Json<api::LoreSettings>> {
    Ok(Json(settings::get().await?))
}

/// `PATCH /api/lore/settings`.
pub async fn update(Valid(input): Valid<EditSettings>) -> laravel::Result<Json<api::LoreSettings>> {
    Ok(Json(match input.ai_access {
        Some(on) => settings::set_ai_access(on).await?,
        None => settings::get().await?,
    }))
}
