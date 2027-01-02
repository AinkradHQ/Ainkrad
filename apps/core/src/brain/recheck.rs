//! Keeping the Brain's memories correct. A fact or a decision describes the code as it was, so
//! it can go stale: when an AI Session changes a file its words name, it needs a recheck until
//! the person looks at it again, and sessions are told it with its date
//! ([`super::memories`]). A rule, a preference or a procedure is the person's instruction and
//! never goes stale. Each time they stand by a memory is counted.

use std::collections::{BTreeMap, HashMap};

use ainkrad_protocol::api::{self, SessionUpdateRow, Update};
use laravel::db;
use laravel::time::Timestamp;

use super::memories::told_apps;
use crate::http::errors::problem;

/// The `change` of a `memory.changed` event that is nothing to undo: a memory marked for a
/// recheck, or one the person stands by.
const NO_CHANGE: i64 = 0;

/// The files the agent changed in `rows`, as the paths its tool calls named, each with the row
/// that last changed it and when: of the calls that edit, delete or move, or that showed a
/// diff, once they completed.
fn changed(rows: &[SessionUpdateRow]) -> BTreeMap<String, (u64, Timestamp)> {
    #[derive(Default)]
    struct Call<'a> {
        paths: Vec<&'a str>,
        changes: bool,
        completed: Option<(u64, Timestamp)>,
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
        if acp["status"] == "completed" {
            call.completed = Some((row.seq, row.at));
        }
        call.paths.extend(
            parts("locations")
                .chain(diffs)
                .filter_map(|part| part["path"].as_str()),
        );
    }
    let mut changed = BTreeMap::new();
    for call in calls.into_values().filter(|call| call.changes) {
        let Some(done) = call.completed else { continue };
        for path in call.paths {
            let last = changed.entry(path.to_owned()).or_insert(done);
            *last = done.max(*last);
        }
    }
    changed
}

/// The files `text` may name: its words with a `/` or a `.` in them, and those that start with
/// a capital (`Makefile`), without the punctuation, the line number or the `'s` around them.
/// Other words come out too ("e.g.", "Node.js", "Postgres"), and match no file.
fn files(text: &str) -> impl Iterator<Item = &str> {
    let ends = |c: char| c.is_alphanumeric() || matches!(c, '_' | '-');
    text.split_whitespace().filter_map(move |word| {
        // A name may start with a dot (`.env`), and ends before the sentence's own.
        let name = word.trim_start_matches(|c| !ends(c) && !matches!(c, '.' | '/'));
        let name = name.strip_prefix("./").unwrap_or(name);
        // From the repo's root (`/apps/api`) is as from anywhere in it.
        let name = name.trim_start_matches('/');
        let name = name.split([':', '\'', '’']).next().unwrap_or(name);
        let name = name.trim_end_matches(|c| !ends(c));
        (name.contains(['.', '/']) || name.starts_with(char::is_uppercase)).then_some(name)
    })
}

/// Marks the facts and decisions of the session's project that name a file its agent changed
/// in `rows` as needing a recheck, when Core got the change after the person last looked at the
/// memory (`updated_at`; the database's wall clock for both, as a machine's can't say which
/// came first). One that waits for a recheck already keeps the file it waits for.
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
         WHERE s.id = {session} AND m.kind IN ('fact', 'decision') AND NOT m.note AND m.deleted_at IS NULL AND m.recheck_at IS NULL
         ORDER BY m.id"
    )
    .select_as::<Names>()
    .await?;
    let mut marked = Vec::new();
    for memory in about_code {
        let text = format!("{} {}", memory.body, memory.why.unwrap_or_default());
        let is = |path: &str, name: &str| {
            path.strip_suffix(name)
                .is_some_and(|before| before.is_empty() || before.ends_with('/'))
        };
        let last = |name: &str| {
            let of = changed.iter().filter(|(path, _)| is(path, name));
            of.map(|(_, done)| *done).max()
        };
        // The last change of any file it names.
        let Some(((seq, at), file)) = files(&text)
            .filter_map(|name| Some((last(name)?, name)))
            .max()
        else {
            continue;
        };
        let (id, seq) = (memory.id.as_str(), seq as i64);
        let newly = db::query!(
            "UPDATE memories SET recheck_file = {file}, recheck_at = {at}
             WHERE id = {id} AND updated_at < (SELECT COALESCE(received_at, clock_timestamp()) FROM session_updates
                                               WHERE session_id = {session} AND seq = {seq})
             RETURNING id"
        )
        .scalar::<String>()
        .await?;
        marked.extend(newly);
    }
    // After every mark, in the memories' order: an event waits for the events' lock, and a
    // change of one memory elsewhere holds that memory while it waits for the same.
    for id in &marked {
        told_apps(id, NO_CHANGE).await?;
    }
    Ok(())
}

/// Counts that the person stands by the memory `id`. `looked`: they said so of this memory
/// itself, which ends its recheck and dates it now; saying its sentence again in a session
/// doesn't. `back`: it is their own doing, which brings an archived one back. 404 for one that
/// is gone.
pub async fn confirm(id: &str, looked: bool, back: bool) -> laravel::Result<api::Memory> {
    db::transaction(async |_| {
        db::query!(
            "UPDATE memories SET confirmed = confirmed + 1,
                    archived_at = CASE WHEN {back} THEN NULL ELSE archived_at END,
                    recheck_file = CASE WHEN {looked} THEN NULL ELSE recheck_file END,
                    recheck_at = CASE WHEN {looked} THEN NULL ELSE recheck_at END,
                    updated_at = CASE WHEN {looked} THEN clock_timestamp() ELSE updated_at END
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
#[allow(clippy::unwrap_used)]
mod tests {
    use serde_json::{Value, json};

    use super::*;

    #[test]
    fn the_files_a_sentence_names_come_without_what_is_around_them() {
        let named = |text| files(text).collect::<Vec<_>>();
        assert_eq!(
            named(
                "the lockfile is `pnpm-lock.yaml`. see (./apps/api/config.toml), /web/vite.config.ts:12, \
                 .env! and compose.yaml's ports, built by the Makefile."
            ),
            [
                "pnpm-lock.yaml",
                "apps/api/config.toml",
                "web/vite.config.ts",
                ".env",
                "compose.yaml",
                "Makefile"
            ]
        );
        assert!(named("use tabs. never spaces, and... nothing else").is_empty());
    }

    #[test]
    fn a_file_is_changed_by_a_call_that_edits_it_and_completed() {
        let rows: Vec<SessionUpdateRow> = [
            (1, json!({ "toolCallId": "edit", "kind": "edit", "locations": [{ "path": "/w/a.rs" }] })),
            (2, json!({ "toolCallId": "edit", "status": "completed" })),
            // A diff says it changed the file, whatever the call's kind.
            (3, json!({ "toolCallId": "diff", "status": "completed", "content": [{ "type": "diff", "path": "/w/b.rs" }] })),
            (4, json!({ "toolCallId": "gone", "kind": "delete", "status": "completed", "locations": [{ "path": "/w/c.rs" }] })),
            (5, json!({ "toolCallId": "moved", "kind": "move", "status": "completed", "locations": [{ "path": "/w/d.rs" }] })),
            // Reading changes nothing, and neither does an edit that never completed.
            (6, json!({ "toolCallId": "read", "kind": "read", "status": "completed", "locations": [{ "path": "/w/e.rs" }] })),
            (7, json!({ "toolCallId": "failed", "kind": "edit", "status": "failed", "locations": [{ "path": "/w/f.rs" }] })),
            (8, json!({ "toolCallId": "again", "kind": "edit", "status": "completed", "locations": [{ "path": "/w/a.rs" }] })),
        ]
        .into_iter()
        .map(|(seq, mut data): (u64, Value)| {
            data["sessionUpdate"] = json!("tool_call_update");
            let at = format!("2026-12-30T10:00:0{seq}Z");
            serde_json::from_value(json!({ "seq": seq, "at": at, "kind": "acp", "data": data })).unwrap()
        })
        .collect();
        let changed = changed(&rows);
        let paths: Vec<&str> = changed.keys().map(String::as_str).collect();
        assert_eq!(paths, ["/w/a.rs", "/w/b.rs", "/w/c.rs", "/w/d.rs"]);
        // Its last change is the one a memory is held against.
        assert_eq!(changed["/w/a.rs"], (8, rows[7].at));
    }
}
