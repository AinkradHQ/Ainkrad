//! Switching accounts (M2 E3-7 C6): a refused prompt ends the turn with the agent's words and
//! the session goes on; Core's `session.login` is noted, and the next turn starts the agent again
//! on the new account, loading its session.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::collections::BTreeMap;
use std::time::Duration;

use ainkrad_protocol::api::{SessionUpdateRow, Update};
use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::{Down, Login, SessionStart, Up};
use ainkrad_runner::session::Sessions;
use ainkrad_runner::state::{AgentConfig, Config};
use tokio::sync::mpsc;
use tokio::time::timeout;

fn login(id: &str, token: &str) -> Login {
    Login {
        id: Some(id.to_owned().into()),
        version: 1,
        env: BTreeMap::from([("FAKE_TOKEN".into(), token.into())]),
        files: BTreeMap::new(),
    }
}

/// Rows up to and including the next `turn_end`.
async fn turn(from: &mut mpsc::Receiver<Up>) -> Vec<SessionUpdateRow> {
    let mut rows = Vec::new();
    loop {
        let frame = timeout(Duration::from_secs(10), from.recv())
            .await
            .expect("the machine went quiet")
            .unwrap();
        if let Up::SessionEvents { events, .. } = frame {
            let ended = (events.iter()).any(|row| matches!(row.update, Update::TurnEnd { .. }));
            rows.extend(events);
            if ended {
                return rows;
            }
        }
    }
}

/// A session on the agent of `limited.jsonl`, which refuses its first prompt with a usage limit
/// and takes the next: the sessions, their rows, the session and the file each start of the agent
/// writes its token to.
fn limited(
    dir: &std::path::Path,
    brief: Option<&str>,
) -> (Sessions, mpsc::Receiver<Up>, SessionId, std::path::PathBuf) {
    let tokens = dir.join("tokens.txt");
    let script = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/limited.jsonl");
    let command = format!(
        "echo \"$FAKE_TOKEN\" >> '{}'; exec '{}' '{script}'",
        tokens.display(),
        env!("CARGO_BIN_EXE_fake-agent")
    );
    let agent = AgentConfig {
        name: "Fake".into(),
        command: vec!["sh".into(), "-c".into(), command],
        ask_mode: None,
        authenticate: None,
        env: Default::default(),
        login: None,
    };
    let config = Config {
        max_sessions: 2,
        agents: BTreeMap::from([("codex".into(), agent)]),
    };
    let (up, from) = mpsc::channel(1024);
    let mut sessions = Sessions::new(dir, config, "ak_run_secret", up);
    let id = SessionId::generate();
    sessions.handle(Down::SessionStart(Box::new(SessionStart {
        session_id: id.clone(),
        agent: "codex".into(),
        repo_url: None,
        repos: Vec::new(),
        focus: None,
        branch: None,
        base: "HEAD".into(),
        prompt: "Go".into(),
        attachments: Vec::new(),
        mode: None,
        model: None,
        env: BTreeMap::new(),
        login: Some(login("lgn_a", "token-a-0123456789")),
        github: None,
        resume: None,
        branch_prefix: None,
        notes: false,
        brief: brief.map(Into::into),
    })));
    (sessions, from, id, tokens)
}

#[tokio::test]
async fn a_limit_ends_the_turn_and_the_next_turn_runs_on_the_new_account() {
    let dir = tempfile::tempdir().unwrap();
    let (mut sessions, mut from, id, tokens) = limited(dir.path(), None);

    let first = turn(&mut from).await;
    let Update::TurnEnd {
        stop_reason,
        error,
        login_id,
        ..
    } = &first.last().unwrap().update
    else {
        panic!("no turn end")
    };
    assert_eq!(stop_reason, "error");
    // The account the agent ran on, so Core marks that one.
    assert_eq!(login_id.as_ref().map(|id| id.as_str()), Some("lgn_a"));
    let error = error.as_deref().unwrap();
    assert!(
        error.contains("usageLimitExceeded") && error.contains("Try again in 2 hours"),
        "{error}"
    );

    sessions.handle(Down::SessionLogin {
        session_id: id.clone(),
        login: Some(login("lgn_b", "token-b-0123456789")),
        note: "Switched to b@example.com.".into(),
    });
    sessions.handle(Down::SessionPrompt {
        session_id: id.clone(),
        text: "Go on".into(),
        attachments: None,
    });
    let second = turn(&mut from).await;
    assert!(
        matches!(&second[0].update, Update::Note { text } if text == "Switched to b@example.com."),
        "{second:?}"
    );
    assert!(
        second
            .iter()
            .any(|row| matches!(&row.update, Update::User { text, .. } if text == "Go on"))
    );
    assert!(matches!(
        &second.last().unwrap().update,
        Update::TurnEnd { stop_reason, .. } if stop_reason == "end_turn"
    ));
    assert_eq!(
        std::fs::read_to_string(&tokens).unwrap(),
        "token-a-0123456789\ntoken-b-0123456789\n"
    );
    sessions.handle(Down::SessionEnd { session_id: id });
}

#[tokio::test]
async fn a_refused_first_prompt_leaves_the_brief_for_the_next() {
    let dir = tempfile::tempdir().unwrap();
    let brief = "Notes from Ainkrad: use pnpm here.";
    let (mut sessions, mut from, id, _) = limited(dir.path(), Some(brief));
    let refused = turn(&mut from).await;
    assert!(matches!(
        &refused.last().unwrap().update,
        Update::TurnEnd { stop_reason, .. } if stop_reason == "error"
    ));
    // The same account, later: the agent never took the prompt that carried the brief.
    sessions.handle(Down::SessionPrompt {
        session_id: id.clone(),
        text: "Go on".into(),
        attachments: None,
    });
    turn(&mut from).await;
    let log = std::fs::read_to_string(dir.path().join(format!("logs/{id}.log"))).unwrap();
    let prompts: Vec<&str> = (log.lines())
        .filter_map(|line| line.strip_prefix("prompt: "))
        .collect();
    assert_eq!(
        prompts,
        [
            format!(r#"["{brief}","Go"]"#),
            format!(r#"["{brief}","Go on"]"#)
        ]
    );
    sessions.handle(Down::SessionEnd { session_id: id });
}

#[tokio::test]
async fn a_session_moved_to_another_account_before_it_was_told_is_told_once() {
    let dir = tempfile::tempdir().unwrap();
    let brief = "Notes from Ainkrad: use pnpm here.";
    let (mut sessions, mut from, id, _) = limited(dir.path(), Some(brief));
    turn(&mut from).await;
    // What the agent's log says it was told in front of a prompt; each start of the agent
    // begins the log again.
    let log = dir.path().join(format!("logs/{id}.log"));
    let told = || {
        let log = std::fs::read_to_string(&log).unwrap();
        let prompts = log.lines().filter_map(|line| line.strip_prefix("prompt: "));
        prompts.map(str::to_owned).collect::<Vec<_>>()
    };
    assert_eq!(told(), [format!(r#"["{brief}","Go"]"#)]);
    // The first prompt was refused, so the agent starts again on another account and reloads
    // its session: it hasn't been told yet. Moved once more, it has.
    let moved = [
        ("lgn_b", "Go on", vec![format!(r#"["{brief}","Go on"]"#)]),
        ("lgn_c", "More", Vec::new()),
    ];
    for (account, text, hears) in moved {
        sessions.handle(Down::SessionLogin {
            session_id: id.clone(),
            login: Some(login(account, "token-0123456789")),
            note: "Switched.".into(),
        });
        sessions.handle(Down::SessionPrompt {
            session_id: id.clone(),
            text: text.into(),
            attachments: None,
        });
        turn(&mut from).await;
        assert_eq!(told(), hears, "{account}");
    }
    sessions.handle(Down::SessionEnd { session_id: id });
}
