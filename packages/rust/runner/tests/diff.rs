//! `session.diff` (E3-8): the machine answers with the session's changes, redacted.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::collections::BTreeMap;
use std::path::Path;
use std::process::Command;
use std::time::Duration;

use ainkrad_protocol::api::Update;
use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::{Down, SessionStart, Up};
use ainkrad_runner::session::Sessions;
use ainkrad_runner::state::{AgentConfig, Config};
use serde_json::Value;
use tokio::sync::mpsc;
use tokio::time::timeout;

fn git(dir: &Path, args: &[&str]) {
    let out = Command::new("git")
        .current_dir(dir)
        .args([
            "-c",
            "user.name=Test",
            "-c",
            "user.email=test@example.com",
            "-c",
            "init.defaultBranch=main",
        ])
        .args(args)
        .output()
        .unwrap();
    assert!(
        out.status.success(),
        "git {args:?}: {}",
        String::from_utf8_lossy(&out.stderr)
    );
}

async fn next(from: &mut mpsc::Receiver<Up>) -> Up {
    timeout(Duration::from_secs(10), from.recv())
        .await
        .expect("the machine went quiet")
        .unwrap()
}

/// The reply to `req`, skipping rows.
async fn reply(from: &mut mpsc::Receiver<Up>, req: u64) -> (bool, Option<Value>, Option<String>) {
    loop {
        if let Up::Reply {
            req: r,
            ok,
            data,
            error,
            ..
        } = next(from).await
            && r == req
        {
            return (ok, data, error);
        }
    }
}

#[tokio::test]
async fn the_diff_shows_the_sessions_changes_with_secrets_masked_even_after_it_ends() {
    let dir = tempfile::tempdir().unwrap();
    let origin = dir.path().join("origin");
    std::fs::create_dir_all(&origin).unwrap();
    git(&origin, &["init", "-q"]);
    std::fs::write(origin.join("README.md"), "hello\n").unwrap();
    git(&origin, &["add", "."]);
    git(&origin, &["commit", "-qm", "first"]);

    let script = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/codex.jsonl");
    let agent = AgentConfig {
        name: "Fake".into(),
        command: vec![env!("CARGO_BIN_EXE_fake-agent").into(), script.into()],
        ask_mode: None,
        authenticate: None,
        env: Default::default(),
        login: None,
    };
    let config = Config {
        max_sessions: 4,
        agents: BTreeMap::from([("codex".into(), agent)]),
    };
    let machine = dir.path().join("machine");
    let (up, mut from) = mpsc::channel(1024);
    let mut sessions = Sessions::new(&machine, config, "ak_run_machine_secret", up);

    let id = SessionId::generate();
    let start = SessionStart {
        session_id: id.clone(),
        agent: "codex".into(),
        repo_url: Some(origin.to_string_lossy().into_owned()),
        repos: Vec::new(),
        focus: None,
        branch: Some("ainkrad/test".into()),
        base: "HEAD".into(),
        prompt: "Go".into(),
        attachments: Vec::new(),
        mode: None,
        model: None,
        env: BTreeMap::new(),
        login: None,
        github: None,
        resume: None,
        branch_prefix: None,
        notes: false,
        brief: None,
    };
    sessions.handle(Down::SessionStart(Box::new(start)));
    loop {
        if let Up::SessionEvents { events, .. } = next(&mut from).await
            && events
                .iter()
                .any(|row| matches!(row.update, Update::TurnEnd { .. }))
        {
            break;
        }
    }

    // What the agent would have written.
    let work = machine.join("work").join(id.as_str());
    std::fs::write(work.join("README.md"), "hello\nmore\n").unwrap();
    std::fs::write(
        work.join("notes.env"),
        "ANTHROPIC_API_KEY=sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123\n",
    )
    .unwrap();

    sessions.handle(Down::SessionDiff {
        req: 7,
        session_id: id.clone(),
        repo: None,
    });
    let (ok, data, _) = reply(&mut from, 7).await;
    assert!(ok);
    let files = data.unwrap()["files"].as_array().unwrap().clone();
    let summary: Vec<(&str, &str)> = files
        .iter()
        .map(|f| (f["path"].as_str().unwrap(), f["status"].as_str().unwrap()))
        .collect();
    assert_eq!(summary, [("README.md", "modified"), ("notes.env", "added")]);
    let secret = files[1]["patch"].as_str().unwrap();
    assert!(
        !secret.contains("sk-ant-api03") && secret.contains("[redacted:"),
        "{secret}"
    );

    // The worktree stays for review after the session ends, and so does its diff.
    sessions.handle(Down::SessionEnd {
        session_id: id.clone(),
    });
    tokio::time::sleep(Duration::from_millis(300)).await;
    sessions.handle(Down::SessionDiff {
        req: 9,
        session_id: id.clone(),
        repo: None,
    });
    let (ok, data, error) = reply(&mut from, 9).await;
    assert!(ok, "{error:?}");
    assert_eq!(data.unwrap()["files"].as_array().unwrap().len(), 2);

    sessions.handle(Down::SessionDiff {
        req: 8,
        session_id: SessionId::generate(),
        repo: None,
    });
    let (ok, _, error) = reply(&mut from, 8).await;
    assert!(!ok);
    assert!(error.unwrap().contains("no repo"));
}
