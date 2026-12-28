//! The agent probe (E3-3): ready, or one sentence on why not.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::collections::BTreeMap;

use ainkrad_runner::agents::probe_all;
use ainkrad_runner::state::{AgentConfig, Config};

const FAKE: &str = env!("CARGO_BIN_EXE_fake-agent");

fn fake(script: &str) -> Vec<String> {
    vec![FAKE.into(), script.into()]
}

/// A script that opens and then answers `session/new` with `answer`, after `before`.
fn script(dir: &std::path::Path, name: &str, before: &str, answer: &str) -> String {
    let path = dir.join(name);
    let lines = [
        r#"{"dir":"out","msg":{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}}"#
            .to_owned(),
        r#"{"dir":"in","msg":{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}}"#.to_owned(),
        r#"{"dir":"out","msg":{"jsonrpc":"2.0","id":2,"method":"session/new","params":{}}}"#
            .to_owned(),
        before.to_owned(),
        answer.to_owned(),
    ];
    std::fs::write(
        &path,
        lines
            .iter()
            .filter(|l| !l.is_empty())
            .cloned()
            .collect::<Vec<_>>()
            .join("\n"),
    )
    .unwrap();
    path.to_string_lossy().into_owned()
}

#[tokio::test]
async fn each_agent_is_ready_or_says_why_not() {
    let dir = tempfile::tempdir().unwrap();
    let opens = r#"{"dir":"in","msg":{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s"}}}"#;
    let logged_out = r#"{"dir":"in","msg":{"jsonrpc":"2.0","method":"auth/status_update","params":{"state":"unauthenticated"}}}"#;
    let auth_required = r#"{"dir":"in","msg":{"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"Authentication required"}}}"#;
    let refused = r#"{"dir":"in","msg":{"jsonrpc":"2.0","id":2,"error":{"code":-32603,"message":"no model configured"}}}"#;
    let agent = |command: Vec<String>| AgentConfig {
        name: "Agent".into(),
        command,
        ask_mode: None,
        authenticate: None,
        env: Default::default(),
        login: None,
    };
    let agents = BTreeMap::from([
        (
            "a-codex".into(),
            agent(fake(concat!(
                env!("CARGO_MANIFEST_DIR"),
                "/tests/fixtures/codex.jsonl"
            ))),
        ),
        (
            "b-logged-out".into(),
            agent(fake(&script(dir.path(), "b.jsonl", logged_out, opens))),
        ),
        (
            "c-auth".into(),
            agent(fake(&script(dir.path(), "c.jsonl", "", auth_required))),
        ),
        (
            "d-refused".into(),
            agent(fake(&script(dir.path(), "d.jsonl", "", refused))),
        ),
        (
            "e-missing".into(),
            agent(vec!["ainkrad-no-such-agent".into()]),
        ),
        (
            "f-exits".into(),
            agent(vec![
                "sh".into(),
                "-c".into(),
                "echo 'node: bad option' >&2".into(),
            ]),
        ),
        (
            "g-leaks".into(),
            agent(vec![
                "sh".into(),
                "-c".into(),
                "echo 'bad key sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123' >&2".into(),
            ]),
        ),
    ]);
    let config = Config {
        max_sessions: 1,
        agents,
    };

    let found = probe_all(&config, dir.path()).await;
    let summary: Vec<(&str, bool, &str)> = found
        .iter()
        .map(|a| (a.id.as_str(), a.ready, a.error.as_deref().unwrap_or("")))
        .collect();
    assert_eq!(
        summary,
        [
            ("a-codex", true, ""),
            // Logins are Core's: a machine without its own still has the agent ready.
            ("b-logged-out", true, ""),
            ("c-auth", true, ""),
            (
                "d-refused",
                false,
                "It refused session/new: no model configured"
            ),
            (
                "e-missing",
                false,
                "`ainkrad-no-such-agent` isn't installed, or isn't on the machine service's PATH."
            ),
            (
                "f-exits",
                false,
                "It stopped while starting. It said: node: bad option"
            ),
            (
                "g-leaks",
                false,
                "It stopped while starting. It said: bad key [redacted:anthropic_key]"
            ),
        ]
    );
}
