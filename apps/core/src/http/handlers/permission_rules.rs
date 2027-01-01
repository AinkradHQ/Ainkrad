//! The kinds of command the person always allows.

use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::http::errors::problem;
use crate::permission_rules;

#[laravel::input]
#[validate(authenticated)]
pub struct NewRule {
    /// With `ask_id`: the session's open request, allowed once and from then on.
    session_id: Option<String>,
    ask_id: Option<String>,
    /// With `kind`: a removed rule to put back.
    project_id: Option<String>,
    #[validate(max_length(200))]
    kind: Option<String>,
}

/// `GET /api/permission-rules`.
pub async fn index() -> laravel::Result<Json<Vec<api::PermissionRule>>> {
    Ok(Json(permission_rules::list().await?))
}

/// `POST /api/permission-rules`.
pub async fn store(
    Valid(input): Valid<NewRule>,
) -> laravel::Result<(StatusCode, Json<api::PermissionRule>)> {
    let rule = match (input.session_id, input.ask_id, input.project_id, input.kind) {
        (Some(session), Some(ask), None, None) => permission_rules::keep(&session, &ask).await?,
        (None, None, Some(project), Some(kind)) => {
            permission_rules::restore(&project, &kind).await?
        }
        _ => {
            return Err(problem(
                422,
                "Name a session's request (session_id, ask_id) or a rule to put back (project_id, kind).",
            ));
        }
    };
    Ok((StatusCode::CREATED, Json(rule)))
}

/// `DELETE /api/permission-rules/{id}`.
pub async fn destroy(Params(id): Params<String>) -> laravel::Result<StatusCode> {
    permission_rules::remove(&id).await?;
    Ok(StatusCode::NO_CONTENT)
}
