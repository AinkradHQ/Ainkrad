//! The prompts Core sent to a session, and what was pasted into each, kept apart from what the
//! person typed: only their own words can become a rule. The app marks the pasted parts of a
//! prompt it sends ([`keep`]); the record then stores them as a row of their own ([`split`]).

use std::collections::HashMap;

use laravel::db;
use sha2::{Digest, Sha256};

/// The pasted parts of prompts, by the prompt's hash: `[start, end)` in characters.
pub(super) type Marks = HashMap<String, Vec<[u64; 2]>>;

pub(super) fn hash(text: &str) -> String {
    hex::encode(Sha256::digest(text.as_bytes()))
}

/// Remembers a prompt on its way to `session_id`, which parts of it were pasted, as the app
/// marked them, and whether the app saw the rest `typed` by the person: only then may a lesson
/// from it be saved without asking them (`suggest`). A machine sends the prompt back word for
/// word, so Core keeps the marks itself, by the prompt's hash, and a machine needs to know
/// nothing of them. A prompt with nothing pasted is kept too: its hash is how Core knows a
/// `user` row a machine reports as one it sent itself (see [`claim`]). They stay with the
/// session: the same prompt sent again (a message tried again) may save its "remember: …"
/// again, and never counts as more the person's own than before: a later send without marks
/// keeps the ones there are, and one the app didn't see typed stays so. Failing to keep them is
/// logged and never fails the prompt: it then counts as typed, and saves no memory.
pub async fn keep(session_id: &str, text: &str, ranges: Option<&[Vec<u64>]>, typed: bool) {
    let given = ranges.unwrap_or_default();
    // Anything that isn't a `[start, end)` pair marks nothing, and its sender isn't taken at
    // its word for the rest.
    let ranges: Vec<[u64; 2]> = (given.iter())
        .filter_map(|range| range.as_slice().try_into().ok())
        .filter(|[start, end]: &[u64; 2]| start <= end)
        .collect();
    let typed = typed && ranges.len() == given.len();
    let (hash, ranges) = (hash(text), serde_json::json!(ranges).to_string());
    let kept = db::query!(
        "INSERT INTO brain_prompts (session_id, hash, ranges, typed)
         VALUES ({session_id}, {hash}, {ranges}::jsonb, {typed})
         ON CONFLICT (session_id, hash) DO UPDATE SET
             ranges = CASE WHEN EXCLUDED.ranges = '[]'::jsonb THEN brain_prompts.ranges ELSE EXCLUDED.ranges END,
             typed = brain_prompts.typed AND EXCLUDED.typed, remembered_at = NULL"
    )
    .statement()
    .await;
    if let Err(error) = kept {
        tracing::warn!(session = session_id, %error, "a prompt's pasted parts couldn't be kept");
    }
}

#[derive(db::FromRow)]
struct Mark {
    hash: String,
    ranges: String,
}

/// The marks kept for the prompts of `session_id`.
pub(super) async fn marks(session_id: &str) -> laravel::Result<Marks> {
    let marks = db::query!(
        "SELECT hash, ranges::text AS ranges FROM brain_prompts WHERE session_id = {session_id}"
    )
    .select_as::<Mark>()
    .await?;
    Ok(marks
        .into_iter()
        .filter_map(|mark| Some((mark.hash, serde_json::from_str(&mark.ranges).ok()?)))
        .collect())
}

/// Whether `text` is a prompt Core sent to `session_id` that hasn't saved a memory yet, and
/// marks it as having saved one: a machine can report a prompt's row again (after a dropped
/// link, or on purpose), and that must not bring back what the person deleted since.
pub(super) async fn claim(session_id: &str, text: &str) -> laravel::Result<bool> {
    let hash = hash(text);
    let claimed = db::query!(
        "UPDATE brain_prompts SET remembered_at = now()
         WHERE session_id = {session_id} AND hash = {hash} AND remembered_at IS NULL"
    )
    .update()
    .await?;
    Ok(claimed > 0)
}

/// `text` as what was typed and what `marks` say was pasted, each part's pieces joined by a
/// line break.
pub(super) fn split(text: &str, marks: &Marks) -> (String, String) {
    let pasted = marks.get(&hash(text)).map_or(&[][..], Vec::as_slice);
    let within =
        |at: usize| (pasted.iter()).any(|[start, end]| (*start..*end).contains(&(at as u64)));
    let (mut typed, mut said) = (String::new(), String::new());
    let mut last = None;
    for (at, c) in text.chars().enumerate() {
        let pasted = within(at);
        let part = if pasted { &mut said } else { &mut typed };
        // Where the other part was cut out, this part's pieces don't run into one another.
        if last == Some(!pasted) && !part.is_empty() {
            part.push('\n');
        }
        part.push(c);
        last = Some(pasted);
    }
    (typed, said)
}
