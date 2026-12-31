//! The brief: what a session is told before its first prompt. The person's rules for every
//! project, then its project's memories, about one page of them.

use ainkrad_protocol::api;
use laravel::db;

use super::memories::{Row, applying, live};

/// About one page: the most words of memories a session is told.
const PAGE: u64 = 600;
/// What every brief starts with: whose notes these are, and that Ainkrad does the remembering.
const INTRO: &str = "Notes from Ainkrad, kept for the person you are working for. Follow them unless they tell you otherwise in this session. Ainkrad keeps what they ask to be remembered: a prompt that is only one line, \"remember: …\", is saved for them, so don't write it to a file or to a memory of your own.";

/// A memory as a session is told it: a line with its reason. One that needs a recheck comes
/// with what changed and when, not as a fact.
pub(super) fn line(row: &Row) -> String {
    let dated = (row.recheck_file.as_ref().zip(row.recheck_at)).map(|(file, at)| {
        let day = at.strftime("%Y-%m-%d");
        format!("({file} was changed on {day}, after this was noted. Check this still holds before you rely on it.) ")
    });
    let why = (row.why.as_ref()).map(|why| format!(" Why: {why}"));
    format!(
        "- {}{}{}",
        dated.unwrap_or_default(),
        row.body,
        why.unwrap_or_default()
    )
}

/// What a session in `project` (or in none) is told before its first prompt, and the memories
/// in it. The person's rules for every project come first, then the project's own, until the
/// page is full.
async fn page(project: Option<&str>) -> laravel::Result<(api::Brief, Vec<String>)> {
    let rows = live().await?;
    let (mut text, mut words, mut left_out) = (INTRO.to_owned(), 0, 0);
    let mut ids = Vec::new();
    let mut heading = None;
    for row in applying(&rows, project) {
        let line = line(row);
        let more = line.split_whitespace().count() as u64 - 1;
        if words + more > PAGE {
            left_out += 1;
            continue;
        }
        let under = match row.project_id {
            None => "How they want things done, in every project:",
            Some(_) => "About this project:",
        };
        if heading != Some(under) {
            text.push_str(&format!("\n\n{under}"));
            heading = Some(under);
        }
        text.push_str(&format!("\n{line}"));
        words += more;
        ids.push(row.id.clone());
    }
    let brief = api::Brief {
        text,
        memories: ids.len() as u64,
        left_out,
        words,
        page: PAGE,
    };
    Ok((brief, ids))
}

/// What a session in `project` is told before its first prompt.
pub async fn brief(project: Option<&str>) -> laravel::Result<api::Brief> {
    Ok(page(project).await?.0)
}

/// What a session that starts in `project` is told, and the memories in it for [`given`]. A
/// failure is logged and the session starts without: its start never waits on the Brain.
pub async fn told(project: &str) -> (Option<String>, Vec<String>) {
    match page(Some(project)).await {
        Ok((brief, ids)) => (Some(brief.text), ids),
        Err(error) => {
            tracing::warn!(%error, "couldn't read what a session is told");
            (None, Vec::new())
        }
    }
}

/// Counts the memories `ids` as told to one more session. A failure is logged: the session has
/// started either way.
pub async fn given(ids: &[String]) {
    let ids = ids.join(",");
    let counted = db::query!(
        "UPDATE memories SET given = given + 1, last_given_at = now() WHERE id = ANY(string_to_array({ids}, ','))"
    )
    .update()
    .await;
    if let Err(error) = counted {
        tracing::warn!(%error, "couldn't count the memories a session was told");
    }
}
