use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::decisions::{deciders, trust};
use crate::event_log;

#[laravel::input]
#[validate(authenticated)]
pub struct EditAutonomy {
    paused: Option<bool>,
    #[validate(max_value(100000))]
    daily: Option<u32>,
    #[validate(min_value(0.0), max_value(1000.0))]
    budget_usd: Option<f64>,
}

/// `GET /api/autonomy`.
pub async fn show() -> laravel::Result<Json<api::Autonomy>> {
    Ok(Json(deciders::autonomy().await?))
}

/// `PATCH /api/autonomy`.
pub async fn update(Valid(input): Valid<EditAutonomy>) -> laravel::Result<Json<api::Autonomy>> {
    if let Some(paused) = input.paused {
        trust::set_paused(paused).await?;
    }
    deciders::set_limits(input.daily, input.budget_usd).await?;
    let autonomy = deciders::autonomy().await?;
    event_log::append("autonomy.changed", "autonomy", autonomy).await?;
    Ok(Json(autonomy))
}
