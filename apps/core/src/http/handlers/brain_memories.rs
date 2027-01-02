//! The Brain's memories: what the person saved for their sessions, and what a session is told.

use ainkrad_protocol::api::{self, MemoryKind, MemoryVia};
use laravel::prelude::*;
use laravel::validation::Sometimes;

use crate::brain::memories::{self, Draft, Edit};
use crate::brain::{brief, recheck, undo as undoing};
use crate::http::errors::problem;
use crate::http::present;
use crate::models::{Project, Session};

#[laravel::input]
#[validate(authenticated)]
pub struct NewMemory {
    /// Checked in `memories::add`, which makes it one line first.
    #[validate(required.message("Write the memory first."))]
    body: String,
    /// rule (when left out), preference, procedure, decision or fact.
    kind: Option<String>,
    #[validate(exists(Project::id, filter = Project::deleted_at.is_null()).message("Pick a project that still exists."))]
    project_id: Option<String>,
    why: Option<String>,
    /// `cli` from the command line; an app otherwise.
    via: Option<String>,
    /// The session of the prompt it is saved from (a line found in the record), with `seq`.
    #[validate(exists(Session::id).message("That AI Session isn't there any more."))]
    session_id: Option<String>,
    /// That prompt's place in the session's history.
    seq: Option<u64>,
    /// Save it as the project's note, on as many lines as it has.
    note: Option<bool>,
}

#[laravel::input]
#[validate(authenticated)]
pub struct EditMemory {
    #[validate(required.message("Write the memory first."))]
    body: Sometimes<String>,
    kind: Sometimes<String>,
    /// Null (or "", which reaches a handler as null) applies it to every project.
    #[validate(exists(Project::id, filter = Project::deleted_at.is_null()).message("Pick a project that still exists."))]
    project_id: Sometimes<Option<String>>,
    /// Null or empty takes the reason away.
    why: Sometimes<Option<String>>,
}

#[laravel::query]
pub struct Told {
    /// The prefix the app would send with that session, trimmed, shown in the rules. One too long
    /// for a session is left out, as a query's bad value is.
    #[validate(max_length(40))]
    branch_prefix: Option<String>,
    /// The project a session would start in. Left out, or one Core doesn't know: the page for
    /// every project.
    project: Option<String>,
}

/// 422 for a kind the Brain doesn't have.
fn kind(name: &str) -> laravel::Result<MemoryKind> {
    MemoryKind::named(name).ok_or_else(|| {
        problem(
            422,
            "A memory is a rule, preference, procedure, decision or fact.",
        )
    })
}

/// `GET /api/brain/memories`.
pub async fn index() -> laravel::Result<Json<Vec<api::Memory>>> {
    Ok(Json(memories::list().await?))
}

/// `POST /api/brain/memories`.
pub async fn store(
    Valid(input): Valid<NewMemory>,
) -> laravel::Result<(StatusCode, Json<api::MemoryChanged>)> {
    // A session saves its own by what was typed in it, never through here: `via` is an app's or
    // the command line's, also for a line the person picked from a past session.
    let via = match input.via.as_deref() {
        None | Some("app") => MemoryVia::App,
        Some("cli") => MemoryVia::Cli,
        Some(_) => return Err(problem(422, "A memory is saved by an app or by the cli.")),
    };
    let source = match (input.session_id, input.seq) {
        (Some(session), Some(seq)) => Some((session, seq)),
        (None, None) => None,
        _ => {
            return Err(problem(
                422,
                "Name the AI Session and the prompt's place in it, or neither.",
            ));
        }
    };
    let saved = memories::add(Draft {
        body: input.body,
        kind: (input.kind.as_deref()).map_or(Ok(MemoryKind::Rule), kind)?,
        why: input.why,
        project_id: input.project_id,
        via,
        source,
        instead_of: None,
        note: input.note.unwrap_or(false),
    })
    .await?;
    Ok((StatusCode::CREATED, Json(saved)))
}

/// `PATCH /api/brain/memories/{id}`.
pub async fn update(
    Params(id): Params<String>,
    Valid(input): Valid<EditMemory>,
) -> laravel::Result<Json<api::MemoryChanged>> {
    let edit = Edit {
        body: present(input.body),
        kind: present(input.kind).as_deref().map(kind).transpose()?,
        why: present(input.why),
        project_id: present(input.project_id),
    };
    Ok(Json(memories::replace(&id, edit).await?))
}

/// `DELETE /api/brain/memories/{id}`.
pub async fn destroy(Params(id): Params<String>) -> laravel::Result<Json<api::MemoryChanged>> {
    Ok(Json(memories::delete(&id).await?))
}

/// `POST /api/brain/memories/{id}/confirm`.
pub async fn confirm(Params(id): Params<String>) -> laravel::Result<Json<api::Memory>> {
    Ok(Json(recheck::confirm(&id, true, true).await?))
}

/// `POST /api/brain/changes/{id}/undo`.
pub async fn undo(Params(change): Params<u64>) -> laravel::Result<Json<api::MemoryChanged>> {
    Ok(Json(undoing::undo(change).await?))
}

/// `GET /api/brain/brief?project&branch_prefix`.
pub async fn brief(Query(input): Query<Told>) -> laravel::Result<Json<api::Brief>> {
    let prefix = input.branch_prefix.as_deref().map(str::trim);
    Ok(Json(brief::brief(input.project.as_deref(), prefix).await?))
}
