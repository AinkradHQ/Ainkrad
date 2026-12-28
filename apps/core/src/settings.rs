//! The owner's settings kept in Core's `settings` table, by key. A key with no row has its default.

use laravel::db;
use serde_json::Value;

/// The value under `key`, if it was ever set.
pub async fn get(key: &str) -> laravel::Result<Option<Value>> {
    db::query!("SELECT value FROM settings WHERE key = {key}")
        .scalar::<Value>()
        .await
}

/// Sets `key` to `value`.
pub async fn set(key: &str, value: Value) -> laravel::Result<()> {
    let now = laravel::now().timestamp();
    db::query!(
        "INSERT INTO settings (key, value, created_at, updated_at) VALUES ({key}, {value}, {now}, {now})
         ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = EXCLUDED.updated_at"
    )
    .insert()
    .await?;
    Ok(())
}
