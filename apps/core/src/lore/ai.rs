//! AI access: an AI Session's notes tools (`ainkrad mcp`) call the `/runner/lore/*` routes with
//! its machine's token and its session id. Each call is checked here, and the versions it saves
//! are named after the session. The session id names who saves; the boundary is the machine
//! token's route group and the owner's switch.
//!
//! ponytail: the notes tools carry the machine's own token, which also reaches `/runner/link`
//! and `/runner/logins`, and an agent on the machine can read it. Once sessions run sandboxed,
//! Core issues a per-session token that reaches `/runner/lore/*` only, and the machine hands
//! that one to `ainkrad mcp` instead.

use laravel::context;

use super::{By, settings};
use crate::http::errors::problem;
use crate::models::{Device, Project, Session, State};

/// The context key that holds the AI Session's name for the rest of the request.
const AI_BY: &str = "lore.ai_by";
/// The context key that holds its id.
const AI_SESSION: &str = "lore.ai_session";
/// The longest name a version keeps for a session.
const NAME: usize = 120;

/// Lets a machine's call through for its session `id`, when the owner allows AI access: the
/// request's saves are named "AI Session · <project>" from here on. 403 otherwise.
pub async fn admit(machine: &Device, id: &str) -> laravel::Result<()> {
    if !settings::get().await?.ai_access {
        return Err(problem(
            403,
            "The owner turned off notes and past sessions for AI Sessions.",
        ));
    }
    let session = Session::query()
        .filter(
            Session::id.eq(id)
                & Session::runner_id.eq(&machine.id)
                & Session::deleted_at.is_null()
                // A session that ended or failed has no agent left; resuming makes it working again.
                & Session::state.is_not_in([State::Ended, State::Failed]),
        )
        .first()
        .await?
        .ok_or_else(|| {
            problem(
                403,
                "Notes are only for this machine's running AI Sessions.",
            )
        })?;
    let project = Project::find(session.project_id.as_str()).await?;
    let name = project.map_or(session.title, |p| p.name);
    let name: String = format!("AI Session · {}", name.trim())
        .chars()
        .take(NAME)
        .collect();
    context::add_hidden(AI_BY, name);
    context::add_hidden(AI_SESSION, id.to_owned());
    Ok(())
}

impl By {
    /// Who saves in this request: the AI Session [`admit`] let in, on its machine; else `device`.
    pub fn of(device: &Device) -> Self {
        match context::get_hidden::<String>(AI_BY) {
            Some(name) => Self {
                name,
                id: Some(device.id.clone()),
                session_id: context::get_hidden::<String>(AI_SESSION),
            },
            None => Self::from(device),
        }
    }
}
