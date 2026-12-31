use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::decisions::{self, model, trust};
use crate::http::errors::problem;
use crate::models::Level;

#[laravel::input]
#[validate(authenticated)]
pub struct EditKind {
    level: Option<Level>,
    /// The decider its question is put to; empty takes the kind's model away.
    #[validate(max_length(64))]
    decider: Option<String>,
    /// With `decider`: its answer decides. Left out: it is only recorded.
    live: Option<bool>,
}

/// `GET /api/decision-kinds`.
pub async fn index() -> laravel::Result<Json<Vec<api::DecisionKind>>> {
    Ok(Json(trust::kinds().await?))
}

/// `PATCH /api/decision-kinds/{id}`.
pub async fn update(
    Params(id): Params<String>,
    Valid(input): Valid<EditKind>,
) -> laravel::Result<Json<api::DecisionKind>> {
    let kind =
        decisions::kind(&id).ok_or_else(|| problem(404, "There is no such kind of decision."))?;
    if let Some(decider) = input.decider {
        let decider = Some(decider.as_str()).filter(|decider| !decider.is_empty());
        model::set(kind, decider, input.live.unwrap_or(false)).await?;
    }
    match input.level {
        Some(level) => Ok(Json(trust::set_level(kind, level).await?)),
        None => Ok(Json(trust::kind(kind).await?)),
    }
}
