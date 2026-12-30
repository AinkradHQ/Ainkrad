//! Keeping the Brain's memories correct. A fact or a decision describes the code as it was, so
//! it can go stale: when an AI Session changes a file its words name, it needs a recheck until
//! the person looks at it again, and sessions are told it with its date
//! ([`super::memories`]). A rule, a preference or a procedure is the person's instruction and
//! never goes stale. Each time they stand by a memory is counted.

use std::collections::{BTreeSet, HashMap};

use ainkrad_protocol::api::{self, SessionUpdateRow, Update};
use laravel::db;

use super::memories::told_apps;
use crate::http::errors::problem;

/// The `change` of a `memory.changed` event that is nothing to undo: a memory marked for a
/// recheck, or one the person stands by.
const NO_CHANGE: i64 = 0;

/// The files the agent changed in `rows`, as the paths its tool calls named: of the calls that
/// edit, delete or move, or that showed a diff, once they completed.
fn changed(rows: &[SessionUpdateRow]) -> BTreeSet<String> {
    #[derive(Default)]
    struct Call<'a> {
        paths: Vec<&'a str>,
        changes: bool,
        completed: bool,
    }
    let mut calls: HashMap<&str, Call> = HashMap::new();
    for row in rows {
        let Update::Acp(acp) = &row.update else {
            continue;
        };
        let update = acp["sessionUpdate"].as_str();
        let (true, Some(id)) = (
            matches!(update, Some("tool_call" | "tool_call_update")),
            acp["toolCallId"].as_str(),
        ) else {
            continue;
        };
        let call = calls.entry(id).or_default();
        let parts = |of: &str| acp[of].as_array().into_iter().flatten();
        let diffs = parts("content").filter(|part| part["type"] == "diff");
        call.changes |= matches!(acp["kind"].as_str(), Some("edit" | "delete" | "move"))
            || diffs.clone().next().is_some();
        call.completed |= acp["status"] == "completed";
        call.paths.extend(
            parts("locations")
                .chain(diffs)
                .filter_map(|part| part["path"].as_str()),
        );
    }
    (calls.into_values())
        .filter(|call| call.changes && call.completed)
        .flat_map(|call| call.paths)
        .map(str::to_owned)
        .collect()
}

/// The files `text` names: its words with a `/` or a `.` in them, without the punctuation
/// around them. Other words with a dot ("e.g.", "Node.js") come out too, and match no file.
fn files(text: &str) -> impl Iterator<Item = &str> {
    let ends = |c: char| c.is_alphanumeric() || matches!(c, '_' | '-');
    text.split_whitespace().filter_map(move |word| {
        // A name may start with a dot (`.env`), and ends before the sentence's own.
        let name = word.trim_start_matches(|c| !ends(c) && !matches!(c, '.' | '/'));
        let name = name.strip_prefix("./").unwrap_or(name);
        let name = name.trim_end_matches(|c| !ends(c));
        name.contains(['.', '/']).then_some(name)
    })
}

/// Marks the facts and decisions of the session's project that name a file its agent changed
/// in `rows` as needing a recheck. One that waits for a recheck already keeps the file it waits
/// for.
// ponytail: sees only what an agent changes with its own edit tools in an AI Session. A file
// changed by a shell command or outside Ainkrad isn't seen: ask the machine at session start
// (does the file exist, has its blob changed) if those are missed in practice.
pub(super) async fn stale(session: &str, rows: &[SessionUpdateRow]) -> laravel::Result<()> {
    let changed = changed(rows);
    if changed.is_empty() {
        return Ok(());
    }
    #[derive(db::FromRow)]
    struct Names {
        id: String,
        body: String,
        why: Option<String>,
    }
    let about_code = db::query!(
        "SELECT m.id, m.body, m.why FROM memories m JOIN sessions s ON s.project_id = m.project_id
         WHERE s.id = {session} AND m.kind IN ('fact', 'decision') AND m.deleted_at IS NULL AND m.recheck_at IS NULL"
    )
    .select_as::<Names>()
    .await?;
    for memory in about_code {
        let text = format!("{} {}", memory.body, memory.why.unwrap_or_default());
        let is = |path: &String, name: &str| {
            path.strip_suffix(name)
                .is_some_and(|before| before.is_empty() || before.ends_with('/'))
        };
        let Some(file) = files(&text).find(|name| changed.iter().any(|path| is(path, name))) else {
            continue;
        };
        let id = memory.id.as_str();
        db::query!("UPDATE memories SET recheck_file = {file}, recheck_at = now() WHERE id = {id}")
            .update()
            .await?;
        told_apps(id, NO_CHANGE).await?;
    }
    Ok(())
}

/// Counts that the person stands by the memory `id`. `looked`: they said so of this memory
/// itself, which ends its recheck; saying its sentence again in a session doesn't. 404 for one
/// that is gone.
pub async fn confirm(id: &str, looked: bool) -> laravel::Result<api::Memory> {
    db::transaction(async |_| {
        db::query!(
            "UPDATE memories SET confirmed = confirmed + 1,
                    recheck_file = CASE WHEN {looked} THEN NULL ELSE recheck_file END,
                    recheck_at = CASE WHEN {looked} THEN NULL ELSE recheck_at END
             WHERE id = {id} AND deleted_at IS NULL"
        )
        .update()
        .await?;
        let told = told_apps(id, NO_CHANGE).await?;
        told.memory
            .ok_or_else(|| problem(404, "That memory isn't there any more."))
    })
    .await
}

#[cfg(test)]
mod tests {
    use super::files;

    #[test]
    fn the_files_a_sentence_names_come_without_its_punctuation() {
        let named = |text| files(text).collect::<Vec<_>>();
        assert_eq!(
            named("The lockfile is `pnpm-lock.yaml`. Ports: (./apps/api/config.toml), and .env!"),
            ["pnpm-lock.yaml", "apps/api/config.toml", ".env"]
        );
        assert!(named("Use tabs. Never spaces, and... nothing else").is_empty());
    }
}
