//! A session's history and its changes.

use laravel::prelude::*;
use serde_json::Value;

use crate::models::Session;
use crate::{session_machine, session_updates};

#[laravel::query]
pub struct Page {
    #[default = 0]
    #[validate(min_value(0))]
    after: i64,
    #[default = 500]
    #[validate(min_value(1), max_value(500))]
    limit: u32,
}

/// `GET /api/sessions/{session}/updates?after`: `{updates, next}`.
pub async fn index(session: Session, Query(page): Query<Page>) -> laravel::Result<Json<Value>> {
    let updates = session_updates::page(&session.id, page.after, page.limit).await?;
    Ok(Json(session_updates::page_body(updates, page.limit)))
}

/// `GET /api/sessions/{session}/files`: `{files: [path]}`, from the machine.
pub async fn files(session: Session) -> laravel::Result<Json<Value>> {
    Ok(Json(session_machine::files(&session).await?))
}

/// `GET /api/sessions/{session}/diff`: `{files: [{repo?, path, status, patch}]}`, from the
/// machine; `repo` names each file's repo across repos.
pub async fn diff(session: Session) -> laravel::Result<Json<Value>> {
    Ok(Json(session_machine::diff(&session).await?))
}
