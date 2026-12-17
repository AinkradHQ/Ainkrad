use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::hosts::connections;
use crate::models::Host;

#[laravel::query]
pub struct Page {
    #[default = 20]
    #[validate(min_value(1), max_value(50))]
    limit: u64,
}

/// `GET /api/hosts/{host}/connections?limit=`: its recent sessions, newest first.
pub async fn index(
    host: Host,
    Query(page): Query<Page>,
) -> laravel::Result<Json<Vec<api::HostConnection>>> {
    Ok(Json(connections::list(&host.id, page.limit).await?))
}
