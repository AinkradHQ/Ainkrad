//! `ainkrad mcp`, the notes tools (E1-3): the MCP protocol, each tool's calls to Core and what it
//! tells the agent, against a scripted Core.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use ainkrad_runner::mcp::serve;
use serde_json::{Value, json};

type Call = (String, String, Option<Value>);

/// Runs the messages through the server, with Core answering by `core`. Returns the replies and
/// the calls Core got.
fn talk(
    messages: &[Value],
    mut core: impl FnMut(&str, &str, Option<&Value>) -> (u16, Value),
) -> (Vec<Value>, Vec<Call>) {
    let input: String = messages.iter().map(|m| format!("{m}\n")).collect();
    let mut out = Vec::new();
    let mut calls = Vec::new();
    serve(
        input.as_bytes(),
        &mut out,
        |method: &str, path: &str, body: Option<&Value>| {
            calls.push((method.to_owned(), path.to_owned(), body.cloned()));
            Ok(core(method, path, body))
        },
    )
    .unwrap();
    let replies = String::from_utf8(out)
        .unwrap()
        .lines()
        .map(|l| serde_json::from_str(l).unwrap())
        .collect();
    (replies, calls)
}

fn tool(name: &str, arguments: Value) -> Value {
    json!({ "jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": { "name": name, "arguments": arguments } })
}

/// One tool call: its text, whether it failed, and Core's calls.
fn use_tool(
    name: &str,
    arguments: Value,
    core: impl FnMut(&str, &str, Option<&Value>) -> (u16, Value),
) -> (String, bool, Vec<Call>) {
    let (replies, calls) = talk(&[tool(name, arguments)], core);
    let result = &replies[0]["result"];
    (
        result["content"][0]["text"].as_str().unwrap().to_owned(),
        result["isError"] == true,
        calls,
    )
}

fn summary(id: &str, title: &str, version: u64, folder: Option<&str>, updated: &str) -> Value {
    let mut note = json!({
        "id": id, "title": title, "preview": "", "pinned": false, "version": version,
        "word_count": 3, "linked_count": 0, "updated_by": "studio-mac",
        "created_at": "2026-12-19T10:00:00Z", "updated_at": updated,
    });
    if let Some(folder) = folder {
        note["folder_id"] = folder.into();
    }
    note
}

fn note(id: &str, title: &str, version: u64, body: &str) -> Value {
    let mut note = summary(id, title, version, Some("nfd_work"), "2026-12-19T10:00:00Z");
    note["body"] = body.into();
    note["links_out"] = json!([]);
    note
}

fn folders() -> Value {
    json!([
        { "id": "nfd_work", "name": "Work", "position": 0, "note_count": 2, "created_at": "2026-12-19T10:00:00Z" },
        { "id": "nfd_daily", "name": "Daily", "kind": "daily", "position": 1, "note_count": 0, "created_at": "2026-12-19T10:00:00Z" },
    ])
}

fn no_core(_: &str, path: &str, _: Option<&Value>) -> (u16, Value) {
    panic!("Core was called: {path}")
}

#[test]
fn initialize_list_and_protocol_errors() {
    let (replies, calls) = talk(
        &[
            json!({ "jsonrpc": "2.0", "id": 1, "method": "initialize", "params": { "protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": { "name": "claude", "version": "1" } } }),
            json!({ "jsonrpc": "2.0", "method": "notifications/initialized" }),
            json!({ "jsonrpc": "2.0", "id": 2, "method": "tools/list" }),
            json!({ "jsonrpc": "2.0", "id": 3, "method": "resources/list" }),
            json!({ "jsonrpc": "2.0", "id": 4, "method": "ping" }),
            json!({ "jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": { "name": "rm_rf", "arguments": {} } }),
        ],
        no_core,
    );
    // The notification has no reply.
    assert_eq!(replies.len(), 5);
    assert_eq!(replies[0]["id"], 1);
    assert_eq!(replies[0]["result"]["protocolVersion"], "2025-03-26");
    assert!(replies[0]["result"]["capabilities"]["tools"].is_object());
    assert_eq!(replies[0]["result"]["serverInfo"]["name"], "ainkrad-lore");

    let tools = replies[1]["result"]["tools"].as_array().unwrap();
    let names: Vec<&str> = tools.iter().map(|t| t["name"].as_str().unwrap()).collect();
    assert_eq!(
        names,
        ["notes_search", "notes_read", "notes_write", "record_search"]
    );
    for tool in tools {
        assert_eq!(tool["inputSchema"]["type"], "object", "{tool}");
        assert_eq!(tool["inputSchema"]["additionalProperties"], false, "{tool}");
    }
    assert_eq!(tools[0]["inputSchema"]["required"], json!(["query"]));
    assert_eq!(tools[2]["inputSchema"]["required"], json!(["body"]));
    assert_eq!(tools[0]["annotations"]["readOnlyHint"], true);
    assert_eq!(
        tools[2]["inputSchema"]["properties"]["body"]["maxLength"],
        1_000_000
    );

    assert_eq!(replies[2]["error"]["code"], -32601);
    assert_eq!(replies[3]["result"], json!({}));
    assert_eq!(replies[4]["error"]["code"], -32602);
    assert!(calls.is_empty());
}

#[test]
fn an_unknown_version_gets_the_newest_and_bad_json_is_a_parse_error() {
    let input = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"1999-01-01\"}}\nnot json\n";
    let mut out = Vec::new();
    serve(
        input.as_bytes(),
        &mut out,
        |_: &str, _: &str, _: Option<&Value>| Err("no Core".to_owned()),
    )
    .unwrap();
    let replies: Vec<Value> = String::from_utf8(out)
        .unwrap()
        .lines()
        .map(|l| serde_json::from_str(l).unwrap())
        .collect();
    assert_eq!(replies[0]["result"]["protocolVersion"], "2025-11-25");
    assert_eq!(replies[1]["error"]["code"], -32700);
    assert_eq!(replies[1]["id"], Value::Null);
}

#[test]
fn search_lists_titles_ids_folders_and_snippets() {
    let (text, failed, calls) = use_tool(
        "notes_search",
        json!({ "query": "roll back & \"now\"", "limit": 5 }),
        |_, path, _| match path {
            "/api/runner/lore/folders" => (200, folders()),
            _ => (
                200,
                json!([{ "note": summary("not_1", "Rollback runbook", 6, Some("nfd_work"), "2026-12-19T10:00:00Z"), "snippet": "Roll back in\nfive minutes", "ranges": [[0, 4]] },
                       { "note": summary("not_2", "Loose", 1, None, "2026-12-19T10:00:00Z"), "snippet": "roll", "ranges": [] }]),
            ),
        },
    );
    assert!(!failed, "{text}");
    assert_eq!(
        calls[0].1,
        "/api/runner/lore/search?q=roll%20back%20%26%20%22now%22&limit=5"
    );
    assert_eq!(
        text,
        "- Rollback runbook (id not_1, in Work, version 6)\n  Roll back in five minutes\n- Loose (id not_2, in top level, version 1)\n  roll"
    );

    let (text, failed, _) = use_tool("notes_search", json!({ "query": "nothing" }), |_, _, _| {
        (200, json!([]))
    });
    assert!(!failed);
    assert_eq!(text, "No notes match “nothing”.");
}

#[test]
fn search_checks_its_input_before_calling_core() {
    for args in [
        json!({}),
        json!({ "query": "  " }),
        json!({ "query": "x".repeat(201) }),
        json!({ "query": "x", "limit": 0 }),
        json!({ "query": "x", "limit": 51 }),
        json!({ "query": 3 }),
    ] {
        for tool in ["notes_search", "record_search"] {
            let (text, failed, _) = use_tool(tool, args.clone(), no_core);
            assert!(failed, "{tool} {args}: {text}");
        }
    }
    let args = json!({ "query": "x", "everywhere": "yes" });
    let (text, failed, _) = use_tool("record_search", args, no_core);
    assert!(failed, "{text}");
}

#[test]
fn record_search_lists_when_where_and_who_said_it() {
    let hit = json!({ "session_id": "ses_1", "session_title": "Fix the install", "project_id": "prj_1", "seq": 4, "at": "2026-12-19T10:00:00Z", "origin": "typed", "snippet": "Use pnpm here, never npm", "ranges": [[4, 8]] });
    let (text, failed, calls) = use_tool(
        "record_search",
        json!({ "query": "pnpm install", "everywhere": true }),
        |_, _, _| (200, json!([hit])),
    );
    assert!(!failed, "{text}");
    assert_eq!(
        calls[0].1,
        "/api/runner/brain/record?q=pnpm%20install&limit=10&everywhere=true"
    );
    assert_eq!(
        text,
        "- 2026-12-19 · Fix the install · typed\n  Use pnpm here, never npm"
    );

    let (text, failed, _) = use_tool("record_search", json!({ "query": "nothing" }), |_, _, _| {
        (200, json!([]))
    });
    assert!(!failed);
    assert_eq!(text, "Nothing said in a past session matches “nothing”.");
}

#[test]
fn read_by_id_gives_markdown_and_version() {
    let (text, failed, calls) =
        use_tool(
            "notes_read",
            json!({ "id": "not_1" }),
            |_, path, _| match path {
                "/api/runner/lore/folders" => (200, folders()),
                "/api/runner/lore/notes/not_1" => {
                    (200, note("not_1", "Plan", 4, "# Plan\n- one\n"))
                }
                other => panic!("{other}"),
            },
        );
    assert!(!failed, "{text}");
    assert_eq!(calls[0].0, "GET");
    assert_eq!(
        text,
        "title: Plan\nid: not_1\nfolder: Work\nversion: 4\n\n# Plan\n- one\n"
    );
}

#[test]
fn read_by_title_takes_the_newest_exact_match() {
    let (text, failed, calls) = use_tool("notes_read", json!({ "title": "plan" }), |_, path, _| {
        match path {
            "/api/runner/lore/folders" => (200, folders()),
            "/api/runner/lore/notes/not_new" => (200, note("not_new", "Plan", 2, "new")),
            "/api/runner/lore/search?q=plan&titles=true&exact=true&limit=50" => (
                200,
                json!([
                    { "note": summary("not_old", "Plan", 1, None, "2026-12-01T10:00:00Z"), "snippet": "", "ranges": [] },
                    { "note": summary("not_new", "PLAN", 2, None, "2026-12-18T10:00:00Z"), "snippet": "", "ranges": [] },
                    { "note": summary("not_x", "Plans", 9, None, "2026-12-19T10:00:00Z"), "snippet": "", "ranges": [] },
                ]),
            ),
            other => panic!("{other}"),
        }
    });
    assert!(!failed, "{text}");
    assert_eq!(calls[1].1, "/api/runner/lore/notes/not_new");
    assert!(text.ends_with("\n\nnew"), "{text}");

    let (text, failed, _) = use_tool("notes_read", json!({ "title": "Gone" }), |_, _, _| {
        (200, json!([]))
    });
    assert!(failed);
    assert!(text.contains("No note is titled “Gone”"), "{text}");
}

#[test]
fn read_refuses_a_path_for_an_id_and_needs_one_of_id_or_title() {
    for args in [
        json!({ "id": "../../me" }),
        json!({ "id": "not_1?x=1" }),
        json!({}),
        json!({ "id": "not_1", "title": "Plan" }),
    ] {
        let (text, failed, _) = use_tool("notes_read", args.clone(), no_core);
        assert!(failed, "{args}: {text}");
    }
}

#[test]
fn write_adds_a_note_in_a_folder_by_name() {
    let (text, failed, calls) = use_tool(
        "notes_write",
        json!({ "title": "Queue split", "body": "# Queue split\n", "folder": "work" }),
        |method, path, _| match (method, path) {
            ("GET", "/api/runner/lore/folders") => (200, folders()),
            ("POST", "/api/runner/lore/notes") => {
                (201, note("not_9", "Queue split", 1, "# Queue split\n"))
            }
            other => panic!("{other:?}"),
        },
    );
    assert!(!failed, "{text}");
    assert_eq!(
        calls[1].2,
        Some(json!({ "title": "Queue split", "body": "# Queue split\n", "folder_id": "nfd_work" }))
    );
    assert_eq!(text, "Added “Queue split” (id not_9, version 1).");

    let (text, failed, calls) = use_tool(
        "notes_write",
        json!({ "title": "X", "body": "x", "folder": "Nowhere" }),
        |_, _, _| (200, folders()),
    );
    assert!(failed);
    assert_eq!(calls.len(), 1, "nothing was added");
    assert!(text.contains("The folders: Work, Daily."), "{text}");
}

#[test]
fn write_updates_from_a_base_version_and_says_what_merged() {
    let (text, failed, calls) = use_tool(
        "notes_write",
        json!({ "id": "not_1", "base_version": 3, "body": "a\nB\n" }),
        |_, _, _| {
            let mut saved = note("not_1", "Plan", 5, "A\nB\n");
            saved["merged_from"] = json!({ "version": 4, "device": "air-mac", "at": "2026-12-19T10:00:00Z", "lines": 1 });
            (200, saved)
        },
    );
    assert!(!failed, "{text}");
    assert_eq!(calls[0].0, "PATCH");
    assert_eq!(calls[0].1, "/api/runner/lore/notes/not_1");
    assert_eq!(
        calls[0].2,
        Some(json!({ "base_version": 3, "body": "a\nB\n" }))
    );
    assert_eq!(
        text,
        "Saved “Plan” as version 5. Core merged in a change from air-mac made since version 3; the note now reads:\n\nA\nB\n"
    );
}

#[test]
fn a_conflict_returns_both_texts_and_saves_nothing() {
    let (text, failed, _) = use_tool(
        "notes_write",
        json!({ "id": "not_1", "base_version": 3, "body": "- uno\n" }),
        |_, _, _| {
            (
                409,
                json!({
                    "error": { "code": "conflict", "message": "air-mac changed the same lines: pick which to keep." },
                    "conflict": {
                        "base_version": 3, "head": note("not_1", "Plan", 4, "- 1\n"), "yours": "- uno\n",
                        "regions": [{ "line": 1, "base": "- one\n", "head": "- 1\n", "yours": "- uno\n" }]
                    }
                }),
            )
        },
    );
    assert!(failed);
    assert!(
        text.starts_with("air-mac changed the same lines: pick which to keep. Nothing was saved."),
        "{text}"
    );
    assert!(
        text.contains("The note now (version 4, saved by studio-mac):\n<<<\n- 1\n\n>>>"),
        "{text}"
    );
    assert!(text.contains("Your text:\n<<<\n- uno\n\n>>>"), "{text}");
    assert!(
        text.ends_with("call notes_write again with base_version 4."),
        "{text}"
    );
}

#[test]
fn write_checks_its_input_and_core_refusals_are_tool_errors() {
    for args in [
        json!({ "title": "x" }),
        json!({ "id": "not_1", "body": "x" }),
        json!({ "id": "not_1", "base_version": 0, "body": "x" }),
        json!({ "id": "not_1", "base_version": 2, "body": "x", "folder": "Work" }),
        json!({ "body": "x".repeat(1_000_001) }),
        json!({ "id": "a/b", "base_version": 1, "body": "x" }),
    ] {
        let (text, failed, _) = use_tool("notes_write", args, no_core);
        assert!(failed, "{text}");
    }
    let (text, failed, _) = use_tool("notes_write", json!({ "body": "x" }), |_, _, _| {
        (
            403,
            json!({ "error": { "code": "forbidden", "message": "The owner turned off notes and past sessions for AI Sessions." } }),
        )
    });
    assert!(failed);
    assert_eq!(
        text,
        "The owner turned off notes and past sessions for AI Sessions."
    );
    let (text, _, _) = use_tool("notes_write", json!({ "body": "x" }), |_, _, _| {
        (
            422,
            json!({ "error": { "code": "invalid", "message": "Check the highlighted fields.", "fields": { "body": ["A note can't hold control characters."] } } }),
        )
    });
    assert_eq!(
        text,
        "Check the highlighted fields. body: A note can't hold control characters."
    );
}

#[test]
fn a_request_without_a_method_or_a_batch_is_invalid() {
    let input = "{\"jsonrpc\":\"2.0\",\"id\":3}\n{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":5}\n[{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"ping\"}]\n{\"jsonrpc\":\"2.0\",\"result\":{}}\n";
    let mut out = Vec::new();
    serve(
        input.as_bytes(),
        &mut out,
        |_: &str, _: &str, _: Option<&Value>| Err("no Core".to_owned()),
    )
    .unwrap();
    let replies: Vec<Value> = String::from_utf8(out)
        .unwrap()
        .lines()
        .map(|l| serde_json::from_str(l).unwrap())
        .collect();
    // A reply (no id, no method) gets nothing back.
    assert_eq!(replies.len(), 3, "{replies:?}");
    assert_eq!(replies[0]["error"]["code"], -32600);
    assert_eq!(replies[0]["id"], 3);
    assert_eq!(replies[1]["error"]["code"], -32600);
    assert_eq!(replies[1]["id"], 4);
    assert_eq!(replies[2]["error"]["code"], -32600);
    assert_eq!(replies[2]["id"], Value::Null);
}

#[test]
fn a_message_that_isnt_a_json_rpc_2_object_is_invalid() {
    let input = "5\n\"ping\"\n{\"id\":1,\"method\":\"ping\"}\n{\"jsonrpc\":\"1.0\",\"id\":2,\"method\":\"ping\"}\n";
    let mut out = Vec::new();
    serve(
        input.as_bytes(),
        &mut out,
        |_: &str, _: &str, _: Option<&Value>| Err("no Core".to_owned()),
    )
    .unwrap();
    let replies: Vec<Value> = String::from_utf8(out)
        .unwrap()
        .lines()
        .map(|l| serde_json::from_str(l).unwrap())
        .collect();
    let got: Vec<(Value, Value)> = replies
        .iter()
        .map(|r| (r["id"].clone(), r["error"]["code"].clone()))
        .collect();
    assert_eq!(
        got,
        [
            (Value::Null, json!(-32600)),
            (Value::Null, json!(-32600)),
            (json!(1), json!(-32600)),
            (json!(2), json!(-32600)),
        ]
    );
}

#[test]
fn a_bad_id_is_echoed_short() {
    let id = format!("{}/x", "a".repeat(500));
    let (text, failed, _) = use_tool("notes_read", json!({ "id": id }), no_core);
    assert!(failed);
    assert!(text.chars().count() < 100, "{text}");
}
