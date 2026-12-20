//! Lore's settings kept in Core.

use ainkrad_protocol::api;
use laravel::db;

const AI_ACCESS: &str = "lore.ai_access";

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
