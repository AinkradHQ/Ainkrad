//! Lore's settings kept in Core, and AI access: an AI Session's notes tools (`ainkrad mcp`) call
//! the `/runner/lore/*` routes with its machine's token and its session id. Each call is checked
//! here, and the versions it saves are named after the session.

use ainkrad_protocol::api;
use laravel::context;
use laravel::db;

use super::By;
use crate::http::errors::problem;
use crate::models::{Device, Project, Session};

const AI_ACCESS: &str = "lore.ai_access";
/// The context key that holds the AI Session's name for the rest of the request.
const AI_BY: &str = "lore.ai_by";
/// The longest name a version keeps for a session.
const NAME: usize = 120;

/// The settings; a setting never changed has its default (AI access on: the owner chose it).
pub async fn get() -> laravel::Result<api::LoreSettings> {
    let value = db::query!("SELECT value FROM settings WHERE key = {AI_ACCESS}")
        .scalar::<serde_json::Value>()
        .await?;
    Ok(api::LoreSettings {
        ai_access: value.and_then(|v| v.as_bool()).unwrap_or(true),
    })
}

/// Turns AI access on or off.
pub async fn set_ai_access(on: bool) -> laravel::Result<api::LoreSettings> {
    let (value, now) = (serde_json::Value::Bool(on), laravel::now().timestamp());
    db::query!(
        "INSERT INTO settings (key, value, created_at, updated_at) VALUES ({AI_ACCESS}, {value}, {now}, {now})
         ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = EXCLUDED.updated_at"
    )
    .insert()
    .await?;
    get().await
}

/// Lets a machine's call through for its session `id`, when the owner allows AI access: the
/// request's saves are named "AI Session · <project>" from here on. 403 otherwise.
pub async fn admit(machine: &Device, id: &str) -> laravel::Result<()> {
    if !get().await?.ai_access {
        return Err(problem(403, "The owner turned off notes for AI Sessions."));
    }
    let session = Session::query()
        .filter(
            Session::id.eq(id) & Session::runner_id.eq(&machine.id) & Session::deleted_at.is_null(),
        )
        .first()
        .await?
        .ok_or_else(|| problem(403, "Notes are only for this machine's AI Sessions."))?;
    let project = Project::find(session.project_id.as_str()).await?;
    let name = project.map_or(session.title, |p| p.name);
    let name: String = format!("AI Session · {}", name.trim())
        .chars()
        .take(NAME)
        .collect();
    context::add_hidden(AI_BY, name);
    Ok(())
}

impl By {
    /// Who saves in this request: the AI Session [`admit`] let in, on its machine; else `device`.
    pub fn of(device: &Device) -> Self {
        match context::get_hidden::<String>(AI_BY) {
            Some(name) => Self {
                name,
                id: Some(device.id.clone()),
            },
            None => Self::from(device),
        }
    }
}
