//! The link frames against the contract's examples.

use super::*;
use serde_json::json;

fn round_trip<T>(value: Value) -> T
where
    T: Serialize + for<'de> Deserialize<'de> + PartialEq + std::fmt::Debug,
{
    let parsed: T = serde_json::from_value(value.clone()).unwrap();
    assert_eq!(
        serde_json::to_value(&parsed).unwrap(),
        value,
        "round trip changed the frame"
    );
    parsed
}

#[test]
fn up_frames_match_contract() {
    let hello: Up = round_trip(json!({
        "t": "hello", "version": "0.1.0", "platform": "linux-x86_64",
        "agents": [{ "id": "claude", "name": "Claude Code", "ready": true },
                   { "id": "codex", "name": "Codex", "ready": false, "error": "not logged in" }],
        "sessions": [{ "id": "ses_1", "last_seq": 12, "state": "working" }]
    }));
    assert!(matches!(hello, Up::Hello { .. }));
    round_trip::<Up>(json!({ "t": "session.events", "session_id": "ses_1",
        "events": [{ "seq": 13, "at": "2026-12-04T10:00:00Z", "kind": "acp", "data": { "sessionUpdate": "plan" } }] }));
    round_trip::<Up>(
        json!({ "t": "session.state", "session_id": "ses_1", "state": "failed", "error": "spawn failed" }),
    );
    round_trip::<Up>(json!({ "t": "reply", "req": 7, "ok": true, "data": { "files": [] } }));
    let failed: Up = round_trip(
        json!({ "t": "reply", "req": 8, "ok": false, "error": "taken", "code": "branch_exists" }),
    );
    assert!(matches!(
        failed,
        Up::Reply {
            code: Some(ReplyError::BranchExists),
            ..
        }
    ));
    let newer: Up =
        serde_json::from_value(json!({ "t": "reply", "req": 9, "ok": false, "code": "disk_full" }))
            .unwrap();
    assert!(matches!(
        newer,
        Up::Reply {
            code: Some(ReplyError::Other),
            ..
        }
    ));
    round_trip::<Up>(json!({ "t": "pong" }));
}

#[test]
fn down_frames_match_contract() {
    round_trip::<Down>(json!({ "t": "runner.slots", "req": 3, "slots": 6 }));
    round_trip::<Down>(json!({ "t": "session.login", "session_id": "ses_1",
        "login": { "id": "lgn_1", "version": 2, "env": { "CLAUDE_CODE_OAUTH_TOKEN": "t" } }, "note": "Switched to b" }));
    round_trip::<Down>(
        json!({ "t": "session.login", "session_id": "ses_1", "note": "Stays pinned" }),
    );
    round_trip::<Down>(
        json!({ "t": "session.config", "session_id": "ses_1", "config_id": "model",
        "value": "opus", "note": "Moved to Opus" }),
    );
    round_trip::<Down>(
        json!({ "t": "session.config", "session_id": "ses_1", "config_id": "effort", "value": "high" }),
    );
    round_trip::<Down>(
        json!({ "t": "welcome", "runner_id": "dev_1", "ack": [{ "session_id": "ses_1", "seq": 12 }] }),
    );
    round_trip::<Down>(json!({ "t": "ack", "session_id": "ses_1", "seq": 13 }));
    let start: Down = round_trip(json!({
        "t": "session.start", "session_id": "ses_1", "agent": "codex",
        "repo_url": "https://github.com/example/demo.git", "branch": "ainkrad/demo", "base": "main",
        "prompt": "Add a README line", "mode": "default", "env": { "CI": "1" },
        "login": { "version": 3, "files": { "auth.json": "e30=" } },
        "github": { "token": "gho_example" },
        "resume": { "acp_session_id": "acp-1" }
    }));
    let Down::SessionStart(start) = start else {
        panic!("not session.start")
    };
    let debug = format!("{start:?}");
    assert!(
        !debug.contains("gho_example") && !debug.contains("e30="),
        "secrets leaked into Debug: {debug}"
    );
    round_trip::<Down>(json!({ "t": "session.prompt", "session_id": "ses_1", "text": "continue" }));
    round_trip::<Down>(
        json!({ "t": "session.answer", "session_id": "ses_1", "ask_id": "a1", "option_id": "allow" }),
    );
    round_trip::<Down>(json!({ "t": "session.cancel", "session_id": "ses_1" }));
    round_trip::<Down>(json!({ "t": "session.end", "session_id": "ses_1" }));
    round_trip::<Down>(json!({ "t": "session.mode", "session_id": "ses_1", "mode": "default" }));
    round_trip::<Down>(json!({ "t": "session.diff", "req": 8, "session_id": "ses_1" }));
    round_trip::<Down>(json!({ "t": "ping" }));
}

#[test]
fn frames_across_repos_match_contract() {
    let start: Down = round_trip(json!({
        "t": "session.start", "session_id": "ses_1", "agent": "codex", "base": "main",
        "repos": [{ "name": "api", "url": "https://github.com/example/api.git" },
                  { "name": "web", "url": "https://github.com/example/web.git", "base": "dev" }],
        "focus": "web", "prompt": "Wire the login", "env": {}
    }));
    let Down::SessionStart(start) = start else {
        panic!("not session.start")
    };
    assert_eq!(start.repos[1].base.as_deref(), Some("dev"));
    round_trip::<Down>(
        json!({ "t": "session.diff", "req": 8, "session_id": "ses_1", "repo": "web" }),
    );
    round_trip::<Down>(
        json!({ "t": "session.push", "req": 9, "session_id": "ses_1", "message": "m", "repo": "api" }),
    );
    let pushed: PushReply = round_trip(json!({
        "branch": "fix/a", "subject": "Fix a",
        "branches": { "current": null, "names": [],
                      "repos": [{ "repo": "api", "current": "fix/a", "names": ["fix/a"] }] }
    }));
    assert_eq!(pushed.branches.unwrap().repos[0].repo, "api");
    let keys: HostKeysReply = round_trip(json!({
        "known": false, "keys": [{ "type": "ED25519", "fingerprint": "SHA256:AbC" }]
    }));
    assert_eq!(keys.keys[0].kind, "ED25519");
    round_trip::<HostKeysReply>(json!({ "known": true }));
    let code: Up =
        round_trip(json!({ "t": "reply", "req": 9, "ok": false, "code": "repo_required" }));
    assert!(matches!(
        code,
        Up::Reply {
            code: Some(ReplyError::RepoRequired),
            ..
        }
    ));
}

#[test]
fn unknown_frames_parse_as_unknown() {
    let up: Up = serde_json::from_value(
        json!({ "t": "term.output", "term_id": "t1", "seq": 1, "data_b64": "" }),
    )
    .unwrap();
    assert_eq!(up, Up::Unknown);
    let down: Down =
        serde_json::from_value(json!({ "t": "session.fork", "session_id": "ses_1" })).unwrap();
    assert_eq!(down, Down::Unknown);
}

#[test]
fn minimal_session_start_fills_defaults() {
    let start: Down = serde_json::from_value(json!({
        "t": "session.start", "session_id": "ses_1", "agent": "claude",
        "branch": "b", "base": "main", "prompt": "hi"
    }))
    .unwrap();
    let Down::SessionStart(start) = start else {
        panic!("not session.start")
    };
    assert!(start.env.is_empty() && start.login.is_none() && start.github.is_none());
}
