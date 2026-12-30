//! The Brain's record: search over what was said in AI Sessions, and how much it holds.

use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::brain::{record, search};
use crate::models::Session;

#[laravel::query]
pub struct Search {
    #[validate(required.message("Type something to search for."), max_length(200))]
    q: String,
    /// Only this project's sessions.
    project: Option<String>,
    #[default = 20]
    #[validate(min_value(1), max_value(50))]
    limit: u64,
}

#[laravel::query]
pub struct SessionSearch {
    #[validate(required.message("Type something to search for."), max_length(200))]
    q: String,
    /// Every project's sessions, not only the asking session's.
    #[default = false]
    everywhere: bool,
    #[default = 10]
    #[validate(min_value(1), max_value(50))]
    limit: u64,
}

#[laravel::query]
pub struct Status {
    #[default = 12]
    #[validate(min_value(1), max_value(104))]
    weeks: u32,
}

/// `GET /api/brain?weeks`.
pub async fn show(Query(input): Query<Status>) -> laravel::Result<Json<api::BrainStatus>> {
    Ok(Json(record::status(input.weeks).await?))
}

/// `GET /api/brain/record?q&project&limit`.
pub async fn search(Query(input): Query<Search>) -> laravel::Result<Json<Vec<api::RecordHit>>> {
    let hits = search::hits(&input.q, input.project.as_deref(), input.limit).await?;
    Ok(Json(hits))
}

/// `GET /api/runner/brain/record?q&everywhere&limit`: an AI Session's search, in its own project
/// unless it asks for everywhere.
pub async fn search_for_session(
    Query(input): Query<SessionSearch>,
    request: Request,
) -> laravel::Result<Json<Vec<api::RecordHit>>> {
    // The middleware (`ai_session`) let this session in.
    let id = request.header("x-ainkrad-session").unwrap_or_default();
    let Some(session) = Session::find(id).await? else {
        // Deleted since the middleware looked: nothing is its to search.
        return Ok(Json(Vec::new()));
    };
    let project = (!input.everywhere).then_some(session.project_id);
    let hits = search::hits(&input.q, project.as_deref(), input.limit).await?;
    Ok(Json(hits))
}
