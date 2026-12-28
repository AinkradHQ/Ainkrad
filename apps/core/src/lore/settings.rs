//! Lore's settings kept in Core.

use ainkrad_protocol::api;

const AI_ACCESS: &str = "lore.ai_access";

/// The settings; a setting never changed has its default (AI access on: the owner chose it).
pub async fn get() -> laravel::Result<api::LoreSettings> {
    let value = crate::settings::get(AI_ACCESS).await?;
    Ok(api::LoreSettings {
        ai_access: value.and_then(|v| v.as_bool()).unwrap_or(true),
    })
}

/// Turns AI access on or off.
pub async fn set_ai_access(on: bool) -> laravel::Result<api::LoreSettings> {
    crate::settings::set(AI_ACCESS, serde_json::Value::Bool(on)).await?;
    get().await
}
