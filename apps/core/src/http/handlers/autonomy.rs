use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::decisions::{away, deciders, trust};
use crate::event_log;
use crate::http::errors::problem;

#[laravel::input]
#[validate(authenticated)]
pub struct EditAutonomy {
    paused: Option<bool>,
    #[validate(max_value(100000))]
    daily: Option<u32>,
    #[validate(min_value(0.0), max_value(1000.0))]
    budget_usd: Option<f64>,
    away: Option<bool>,
    away_by: Option<String>,
    #[validate(max_value(1440))]
    away_after: Option<u32>,
    away_edits: Option<bool>,
    #[validate(min_value(1), max_value(20))]
    away_stop: Option<u32>,
    #[validate(min_value(80), max_value(95))]
    target: Option<u32>,
}

/// `GET /api/autonomy`.
pub async fn show() -> laravel::Result<Json<api::Autonomy>> {
    Ok(Json(deciders::autonomy().await?))
}

/// `PATCH /api/autonomy`.
pub async fn update(Valid(input): Valid<EditAutonomy>) -> laravel::Result<Json<api::Autonomy>> {
    // Read first: a request that can't be read changes nothing.
    let by = (input.away_by)
        .map(|by| serde_json::from_value(by.into()))
        .transpose()
        .map_err(|_| problem(422, "Away is turned on by `you` or by `idle`."))?;
    if let Some(target) = input.target {
        trust::set_target(u8::try_from(target).unwrap_or_default()).await?;
    }
    if let Some(paused) = input.paused {
        trust::set_paused(paused).await?;
    }
    deciders::set_limits(input.daily, input.budget_usd).await?;
    away::change(away::Edit {
        on: input.away,
        by,
        after: input.away_after,
        edits: input.away_edits,
        stop: input.away_stop,
    })
    .await?;
    let autonomy = deciders::autonomy().await?;
    event_log::append("autonomy.changed", "autonomy", autonomy).await?;
    Ok(Json(autonomy))
}
