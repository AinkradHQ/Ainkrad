//! The images and files sent with a prompt: what one may carry, and a new session's own, kept
//! until its machine has started it.

use laravel::db;
use serde_json::Value;

use crate::http::errors::problem;

/// The most one prompt carries.
pub const MOST: usize = 4;
/// The most base64 text one may be: base64 grows by a third, so 5 MB is about 6.7 MB of text.
pub const LARGEST: usize = 7_000_000;
/// The largest body of a request that carries a prompt: every attachment at its largest, plus
/// room for the text and the JSON.
pub const MAX_BODY: usize = MOST * LARGEST + 2_000_000;

const IMAGES: [&str; 4] = ["image/png", "image/jpeg", "image/gif", "image/webp"];
const FILES: [&str; 5] = [
    "text/plain",
    "text/markdown",
    "text/csv",
    "application/json",
    "application/pdf",
];

/// 422 unless a prompt may carry these: at most [`MOST`], each up to 5 MB, and each an image
/// (PNG, JPEG, GIF or WebP) or a file an agent reads (text, Markdown, CSV, JSON or a PDF).
pub fn check(attachments: &[Value]) -> laravel::Result<()> {
    if attachments.len() > MOST {
        return Err(problem(422, "Send at most four images or files at a time."));
    }
    for item in attachments {
        let mime = item["mime_type"].as_str().unwrap_or_default();
        let known = match item["type"].as_str() {
            Some("image") => IMAGES.contains(&mime),
            Some("file") => FILES.contains(&mime),
            _ => false,
        };
        let data = item["data"].as_str().unwrap_or_default();
        if !known || data.is_empty() {
            return Err(problem(
                422,
                "Only PNG, JPEG, GIF and WebP images, and text, Markdown, CSV, JSON and PDF files can be sent.",
            ));
        }
        if data.len() > LARGEST {
            return Err(problem(422, "Each image or file can be at most 5 MB."));
        }
    }
    Ok(())
}

/// Keeps what a new session's first prompt carries: its start can go out later (its machine is
/// away, or the person owes a decision) and more than once. Call inside the session's
/// transaction.
pub async fn keep(session_id: &str, attachments: &[Value]) -> laravel::Result<()> {
    if attachments.is_empty() {
        return Ok(());
    }
    let items = Value::from(attachments).to_string();
    db::query!(
        "INSERT INTO session_attachments (session_id, items) VALUES ({session_id}, {items}::jsonb)"
    )
    .statement()
    .await?;
    Ok(())
}

#[derive(db::FromRow)]
struct Kept {
    items: String,
}

/// What [`keep`] holds for a session's start: nothing once it has started.
pub async fn kept(session_id: &str) -> laravel::Result<Vec<Value>> {
    let kept = db::query!(
        "SELECT items::text AS items FROM session_attachments WHERE session_id = {session_id}"
    )
    .select_as::<Kept>()
    .await?;
    Ok(kept
        .first()
        .and_then(|kept| serde_json::from_str(&kept.items).ok())
        .unwrap_or_default())
}

/// Drops what [`keep`] holds: a session past its start has no use for it.
pub async fn forget(session_id: &str) -> laravel::Result<()> {
    db::query!("DELETE FROM session_attachments WHERE session_id = {session_id}")
        .delete()
        .await?;
    Ok(())
}
