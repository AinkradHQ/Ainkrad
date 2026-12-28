//! Snapshots of recorded turns, and how asks and edits show.

use super::*;
use serde_json::json;

const FIXTURE: &str = concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../packages/rust/runner/tests/fixtures/claude.jsonl"
);

/// The first turn of the recorded Claude session, as Core stores it: the prompt, each ACP
/// update, each ask answered "allow once", then the turn's end.
fn recorded_turn() -> Vec<SessionUpdateRow> {
    let mut rows = Vec::new();
    for line in std::fs::read_to_string(FIXTURE).unwrap().lines() {
        let record: Value = serde_json::from_str(line).unwrap();
        let msg = &record["msg"];
        let params = &msg["params"];
        let mut push = |kind: &str, data: Value| {
            let seq = rows.len() as u64 + 1;
            rows.push(
                serde_json::from_value(
                    json!({ "seq": seq, "at": "2026-12-04T14:24:00Z", "kind": kind, "data": data }),
                )
                .unwrap(),
            );
        };
        match (record["dir"].as_str(), msg["method"].as_str()) {
            (Some("out"), Some("session/prompt")) => {
                push("user", json!({ "text": params["prompt"][0]["text"] }));
            }
            (Some("in"), Some("session/update")) => push("acp", params["update"].clone()),
            (Some("in"), Some("session/request_permission")) => {
                let options: Vec<Value> = params["options"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|o| json!({ "option_id": o["optionId"], "name": o["name"], "kind": o["kind"] }))
                    .collect();
                let ask_id = params["toolCall"]["toolCallId"].clone();
                push(
                    "ask",
                    json!({ "ask_id": ask_id, "tool_call": params["toolCall"], "options": options }),
                );
                push(
                    "answer",
                    json!({ "ask_id": ask_id, "option_id": "allow-once" }),
                );
            }
            (Some("in"), None) if msg["id"] == 4 => {
                push(
                    "turn_end",
                    json!({ "stop_reason": msg["result"]["stopReason"] }),
                );
                break;
            }
            _ => {}
        }
    }
    rows
}

fn render(rows: &[SessionUpdateRow], live: bool) -> String {
    let mut renderer = Renderer::new(false, live);
    rows.iter().map(|row| renderer.row(row)).collect()
}

/// Compares with `tests/snapshots/<name>.txt`; `AINKRAD_SNAPSHOTS=update` rewrites it.
pub(crate) fn snapshot(name: &str, text: &str) {
    let path = format!("{}/tests/snapshots/{name}.txt", env!("CARGO_MANIFEST_DIR"));
    if std::env::var("AINKRAD_SNAPSHOTS").as_deref() == Ok("update") {
        std::fs::write(&path, text).unwrap();
    }
    let want = std::fs::read_to_string(&path)
        .unwrap_or_else(|_| panic!("no {path}: run with AINKRAD_SNAPSHOTS=update"));
    assert_eq!(
        text, want,
        "{name} changed; if on purpose, run with AINKRAD_SNAPSHOTS=update"
    );
}

#[test]
fn a_recorded_claude_turn_renders_as_steps_text_and_asks() {
    snapshot("claude-turn", &render(&recorded_turn(), false));
}

#[test]
fn the_plan_is_printed_again_only_when_it_changes() {
    let plan = |statuses: [&str; 3]| -> SessionUpdateRow {
        let entries: Vec<Value> = ["Find where the redirect is built", "Change the default path", "Run the tests"]
            .iter()
            .zip(statuses)
            .map(|(content, status)| json!({ "content": content, "priority": "medium", "status": status }))
            .collect();
        serde_json::from_value(
            json!({ "seq": 1, "at": "2026-12-04T14:24:00Z", "kind": "acp",
            "data": { "sessionUpdate": "plan", "entries": entries } }),
        )
        .unwrap()
    };
    let rows = [
        plan(["in_progress", "pending", "pending"]),
        plan(["in_progress", "pending", "pending"]),
        plan(["completed", "in_progress", "pending"]),
    ];
    snapshot("plan", &render(&rows, false));
}

#[test]
fn a_running_step_is_overwritten_when_it_finishes_on_a_terminal() {
    let row = |data: Value| -> SessionUpdateRow {
        serde_json::from_value(
            json!({ "seq": 1, "at": "2026-12-04T14:24:00Z", "kind": "acp", "data": data }),
        )
        .unwrap()
    };
    let rows = [
        row(
            json!({ "sessionUpdate": "tool_call", "toolCallId": "t1", "title": "Reading src/lib.rs", "status": "in_progress" }),
        ),
        row(
            json!({ "sessionUpdate": "tool_call_update", "toolCallId": "t1", "status": "completed" }),
        ),
    ];
    assert_eq!(
        render(&rows, true),
        "  ▸ Reading src/lib.rs\n\x1b[1A\r\x1b[K  ✓ Reading src/lib.rs\n"
    );
    assert_eq!(render(&rows, false), "  ✓ Reading src/lib.rs\n");

    // Text printed after the ▸ line: the finished step goes below it, not over it.
    let rows = [
        rows[0].clone(),
        row(
            json!({ "sessionUpdate": "agent_message_chunk", "content": { "type": "text", "text": "Looking." } }),
        ),
        rows[1].clone(),
    ];
    assert_eq!(
        render(&rows, true),
        "  ▸ Reading src/lib.rs\n  Looking.\n  ✓ Reading src/lib.rs\n"
    );
}

#[test]
fn asks_are_answered_by_key() {
    let ask: Ask = serde_json::from_value(json!({ "ask_id": "a", "tool_call": {}, "options": [
        { "option_id": "y", "name": "Yes", "kind": "allow_once" },
        { "option_id": "all", "name": "Always", "kind": "allow_always" },
        { "option_id": "n", "name": "No", "kind": "reject_once" },
        { "option_id": "x", "name": "Something else", "kind": "other" } ] }))
    .unwrap();
    let keys: Vec<(char, &str)> = keys(&ask)
        .iter()
        .map(|(k, o)| (*k, o.option_id.as_str()))
        .collect();
    assert_eq!(keys, [('a', "y"), ('A', "all"), ('d', "n"), ('1', "x")]);
}

#[test]
fn edits_count_added_and_removed_lines() {
    let content =
        json!([{ "type": "diff", "oldText": "# demo\n", "newText": "# demo\n\nHello!\n" }]);
    assert_eq!(diff_counts(&content), Some((2, 0)));
    assert_eq!(diff_counts(&json!([{ "type": "content" }])), None);
}

#[test]
fn one_branch_reads_as_on_branch_only_when_it_is_checked_out() {
    let branches = |data: Value| {
        let row =
            json!({ "seq": 1, "at": "2026-12-04T14:24:00Z", "kind": "branches", "data": data });
        render(&[serde_json::from_value(row).unwrap()], false)
    };
    assert_eq!(
        branches(json!({ "current": "fix/a", "names": ["fix/a"] })),
        "  On branch fix/a\n"
    );
    assert_eq!(
        branches(json!({ "current": "main", "names": ["fix/a"] })),
        "  Branches: fix/a, on main\n"
    );
}

#[test]
fn branches_across_repos_read_per_repo() {
    let row = json!({ "seq": 1, "at": "2026-12-04T14:24:00Z", "kind": "branches", "data": { "names": [], "repos": [
        { "repo": "api", "current": "feat/x", "names": ["feat/x"] },
        { "repo": "web", "names": ["feat/y", "fix/z"] },
        { "repo": "docs", "names": [] } ] } });
    assert_eq!(
        render(&[serde_json::from_value(row).unwrap()], false),
        "  Branches: api: feat/x · web: feat/y, fix/z\n"
    );
}
