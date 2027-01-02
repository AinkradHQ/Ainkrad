//! The brief: what a session is told before its first prompt. The person's rules for every
//! project, then its project's memories, about one page of them.

use ainkrad_protocol::api;
use ainkrad_protocol::link::{SessionStart, StartRepo, instructions};
use laravel::db;
use serde_json::json;

use super::memories::{Row, applying, live};
use crate::models::{Project, ProjectRepo};
use crate::{branch_names, event_log};

/// About one page: the most words of memories a session is told. The project's note is counted
/// apart, and held by its own length limit (see `memories`).
const PAGE: u64 = 600;
/// What every brief starts with: whose notes these are, and that Ainkrad does the remembering.
const INTRO: &str = "Notes from Ainkrad, kept for the person you are working for. Follow them unless they tell you otherwise in this session. Ainkrad keeps what they ask to be remembered: a prompt that is only one line, \"remember: …\", is saved for them, so don't write it to a file or to a memory of your own.";

/// A memory as a session is told it: a line with its reason. One that needs a recheck comes
/// with what changed and when, not as a fact.
pub(super) fn line(row: &Row) -> String {
    // Each of the note's lines is indented under its heading, so none can pass for a heading
    // of the brief or for another memory.
    if row.note {
        let lines = row.body.split(['\n', '\r', '\u{2028}', '\u{2029}']);
        let indented: String = lines.map(|line| format!("\n  {line}")).collect();
        return format!("- How this project works, in their words:{indented}");
    }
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
    let mut note_words = 0;
    let mut ids = Vec::new();
    let mut heading = None;
    for row in applying(&rows, project) {
        let line = line(row);
        // The note's own words, without the dash and heading it is told under.
        let more = match row.note {
            true => row.body.split_whitespace().count() as u64,
            false => line.split_whitespace().count() as u64 - 1,
        };
        // The note is always told: it is how the project works.
        if !row.note && words + more > PAGE {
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
        match row.note {
            true => note_words += more,
            false => words += more,
        }
        ids.push(row.id.clone());
    }
    let brief = api::Brief {
        text,
        memories: ids.len() as u64,
        left_out,
        words,
        page: PAGE,
        note_words,
        rules: String::new(),
    };
    Ok((brief, ids))
}

/// What a session in `project` is told before its first prompt, with Ainkrad's own rules, as an
/// app that sends `prefix` would start it.
pub async fn brief(project: Option<&str>, prefix: Option<&str>) -> laravel::Result<api::Brief> {
    let (mut brief, _) = page(project).await?;
    brief.rules = rules(project, prefix).await?;
    Ok(brief)
}

/// Ainkrad's own rules as the machine of a new session in `project` words them for its repos;
/// for every project, as for a project of one repo. The machine builds its text with the same
/// [`instructions`], so the page shows what an agent hears (2027-01-01 walk: it showed only the
/// notes).
async fn rules(project: Option<&str>, prefix: Option<&str>) -> laravel::Result<String> {
    let found = match project {
        Some(project) => Project::find(project).await?,
        None => None,
    };
    let base = found.as_ref().and_then(|p| p.base_branch.as_deref());
    // As `sessions::create` picks it: the project's own, else the app's.
    let prefix = (found.as_ref().and_then(|p| p.branch_prefix.as_deref()))
        .or(prefix)
        .filter(|prefix| !prefix.is_empty() && branch_names::prefix_ok(prefix));
    let repos: Vec<StartRepo> = match project {
        Some(project) => ProjectRepo::query()
            .filter(ProjectRepo::project_id.eq(project))
            .order_by(ProjectRepo::position)
            .get()
            .await?
            .into_iter()
            .map(|repo| StartRepo {
                base: repo.starts_from(base).map(str::to_owned),
                name: repo.name,
                url: repo.repo_url,
                start: None,
            })
            .collect(),
        None => vec![StartRepo {
            name: "repo".into(),
            url: String::new(),
            base: None,
            start: None,
        }],
    };
    // Only the repos, the base and the prefix shape the words; the rest of a start is left at
    // its defaults.
    let start: SessionStart = serde_json::from_value(json!({
        "session_id": "", "agent": "", "base": "HEAD", "prompt": "", "repos": repos,
        "branch_prefix": prefix,
    }))?;
    Ok(instructions(&start))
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

/// Counts the memories `ids` as told to `session`, one more session for each, and says so to
/// the apps. A failure is logged: the session has started either way.
pub async fn given(session: &str, ids: &[String]) {
    if ids.is_empty() {
        return;
    }
    let ids = ids.join(",");
    let counted = db::transaction(async |_| {
        db::query!(
            "UPDATE memories SET given = given + 1, last_given_at = now() WHERE id = ANY(string_to_array({ids}, ','))"
        )
        .update()
        .await?;
        used(session).await
    })
    .await;
    if let Err(error) = counted {
        tracing::warn!(%error, "couldn't count the memories a session was told");
    }
}

/// Tells the apps that `session` was told memories: their use counts changed. Without it a
/// memory read "Not given yet" until the list was loaded again (2027-01-01 walk).
pub(super) async fn used(session: &str) -> laravel::Result<()> {
    event_log::append(
        "memory.used",
        session,
        serde_json::json!({ "session_id": session }),
    )
    .await?;
    Ok(())
}
