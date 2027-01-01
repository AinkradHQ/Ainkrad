//! The images and files sent with a prompt: what one may carry, and a new session's own, kept
//! until its machine has started it.

use base64::Engine;
use laravel::db;
use serde_json::Value;

use crate::http::errors::problem;

/// The most one prompt carries.
pub const MOST: usize = 4;
/// The most base64 text one may be: base64 grows by a third, so 5 MB is about 6.7 MB of text.
pub const LARGEST: usize = 7_000_000;
/// The most base64 text they may be together: 10 MB of images and files.
// ponytail: a prompt reaches its machine as one WebSocket frame, and a machine takes frames of
// up to 16 MiB. To carry more, raise the machine's frame limit first.
pub const TOGETHER: usize = 14_000_000;
/// The largest body of a request that carries a prompt: its attachments, plus room for the text
/// and the JSON. Under a machine's frame limit, with room for the rest of the frame.
pub const MAX_BODY: usize = TOGETHER + 2_000_000;
/// The longest name one may have.
const NAME: usize = 255;

const IMAGES: [&str; 4] = ["image/png", "image/jpeg", "image/gif", "image/webp"];
const FILES: [&str; 5] = [
    "text/plain",
    "text/markdown",
    "text/csv",
    "application/json",
    "application/pdf",
];

/// 422 unless a prompt may carry these: at most [`MOST`], each up to 5 MB and 10 MB together,
/// and each an image (PNG, JPEG, GIF or WebP) or a file an agent reads (text, Markdown, CSV, JSON
/// or a PDF), in base64, under a plain name if it has one.
pub fn check(attachments: &[Value]) -> laravel::Result<()> {
    if attachments.len() > MOST {
        return Err(problem(422, "Send at most four images or files at a time."));
    }
    let mut together = 0;
    for item in attachments {
        let mime = item["mime_type"].as_str().unwrap_or_default();
        let known = match item["type"].as_str() {
            Some("image") => IMAGES.contains(&mime),
            Some("file") => FILES.contains(&mime),
            _ => false,
        };
        if !known {
            return Err(problem(
                422,
                "Only PNG, JPEG, GIF and WebP images, and text, Markdown, CSV, JSON and PDF files can be sent.",
            ));
        }
        let data = item["data"].as_str().unwrap_or_default();
        if data.len() > LARGEST {
            return Err(problem(422, "Each image or file can be at most 5 MB."));
        }
        let base64 = base64::engine::general_purpose::STANDARD;
        if data.is_empty() || base64.decode(data).is_err() {
            return Err(problem(
                422,
                "An image or file can't be empty, and is sent as base64.",
            ));
        }
        // The name is shown in the thread and written into the prompt: one plain line.
        let named = match &item["name"] {
            Value::Null => true,
            Value::String(name) => {
                let breaks = |c: char| c.is_control() || matches!(c, '\u{2028}' | '\u{2029}');
                (1..=NAME).contains(&name.chars().count()) && !name.contains(breaks)
            }
            _ => false,
        };
        if !named {
            return Err(problem(
                422,
                "An image or file's name is one line of up to 255 characters.",
            ));
        }
        together += data.len();
    }
    if together > TOGETHER {
        return Err(problem(
            422,
            "The images and files of one message can be at most 10 MB together.",
        ));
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
