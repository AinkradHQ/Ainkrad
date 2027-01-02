//! A session's GitHub token: its own, asked for again before it ends, hidden in its rows, and
//! gone with it.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::path::{Path, PathBuf};
use std::time::Duration;

use ainkrad_protocol::api::Update;
use ainkrad_protocol::link::{Down, GitHub, Up};

#[path = "support/sessions.rs"]
mod support;
use support::{machine, start};

fn lent(token: &str, expires_at: Option<u64>) -> GitHub {
    GitHub {
        token: token.into(),
        expires_at,
        ..Default::default()
    }
}

/// Waits until `done` holds of the session's GitHub folder.
async fn until(folder: &Path, done: impl Fn(&Path) -> bool, failed: &str) {
    for _ in 0..100 {
        if done(folder) {
            return;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("{failed}");
}

fn read(folder: &Path, name: &str) -> Option<String> {
    std::fs::read_to_string(folder.join(name)).ok()
}

/// GitHub is Core's: a session's token sits in its own folder only while it runs, never a
/// machine-wide one.
#[tokio::test]
async fn a_sessions_github_token_is_its_own_and_goes_with_it() {
    let mut machine = machine(2);
    let (id, mut frame) = start("codex", "hello");
    if let Down::SessionStart(start) = &mut frame {
        start.github = Some(lent("gho_core_token_0123456789", None));
    }
    machine.sessions.handle(frame);
    machine.turn().await;
    let dir = machine._dir.path();
    let folder: PathBuf = dir.join("github").join(id.as_str());
    assert_eq!(
        read(&folder, "token").as_deref(),
        Some("gho_core_token_0123456789")
    );
    assert!(
        !dir.join("logins/github").exists(),
        "no machine-wide GitHub login"
    );

    machine.sessions.handle(Down::SessionEnd { session_id: id });
    until(
        &folder,
        |folder| !folder.exists(),
        "the GitHub token outlived its session",
    )
    .await;
}

/// A token that ends is asked for again, the answer takes its place, its rows hide it, and it
/// goes with the session, its end too.
#[tokio::test]
async fn a_github_token_near_its_end_is_asked_for_and_replaced() {
    let mut machine = machine(2);
    let (id, mut frame) = start("codex", "hello");
    let now = std::time::UNIX_EPOCH.elapsed().unwrap().as_secs();
    if let Down::SessionStart(start) = &mut frame {
        start.github = Some(lent("ghs_first_token_0123456789", Some(now + 60)));
    }
    machine.sessions.handle(frame);
    let mut asked = false;
    let mut turned = false;
    while !(asked && turned) {
        match machine.next().await {
            Up::SessionGitHub { session_id } => {
                assert_eq!(session_id, id);
                asked = true;
            }
            Up::SessionEvents { events, .. } => {
                turned |= (events.iter()).any(|row| matches!(row.update, Update::TurnEnd { .. }));
            }
            _ => {}
        }
    }
    // Words the agent says in its next turn, to see that the new token is hidden there.
    machine.sessions.handle(Down::SessionGitHub {
        session_id: id.clone(),
        github: lent("recorded script", Some(now + 3600)),
    });
    let folder = machine._dir.path().join("github").join(id.as_str());
    until(
        &folder,
        |folder| read(folder, "token").as_deref() == Some("recorded script"),
        "the new token was never written",
    )
    .await;
    assert_eq!(read(&folder, "expires"), Some((now + 3600).to_string()));
    machine.sessions.handle(Down::SessionPrompt {
        session_id: id.clone(),
        text: "And more".into(),
        attachments: None,
    });
    let rows = serde_json::to_string(&machine.turn_of(&id).await).unwrap();
    assert!(rows.contains("[redacted:github_token]"), "{rows}");
    assert!(!rows.contains("recorded script"), "{rows}");

    machine.sessions.handle(Down::SessionEnd { session_id: id });
    until(
        &folder,
        |folder| !folder.join("expires").exists() && !folder.exists(),
        "the token's end outlived its session",
    )
    .await;
}
