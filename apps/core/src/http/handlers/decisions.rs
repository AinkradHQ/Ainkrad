use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::decisions;

#[laravel::query]
pub struct Page {
    kind: Option<String>,
    #[default = 100]
    #[validate(min_value(1), max_value(500))]
    limit: u32,
}

/// `GET /api/decisions?kind&limit`.
pub async fn index(Query(page): Query<Page>) -> laravel::Result<Json<Vec<api::Decision>>> {
    let decisions = decisions::list(page.kind.as_deref(), page.limit).await?;
    Ok(Json(
        decisions
            .iter()
            .map(crate::models::Decision::to_api)
            .collect(),
    ))
}
