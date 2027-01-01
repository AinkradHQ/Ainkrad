//! The session tests' machine: sessions on the fake agent, with every frame they send to Core.
#![allow(dead_code)]

use std::collections::BTreeMap;
use std::time::Duration;

use ainkrad_protocol::api::{SessionState, SessionUpdateRow, Update};
use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::{Down, SessionStart, Up};
use ainkrad_runner::session::Sessions;
use ainkrad_runner::state::{AgentConfig, Config};
use tokio::sync::mpsc;
use tokio::time::timeout;

pub struct Machine {
    pub sessions: Sessions,
    pub from_machine: mpsc::Receiver<Up>,
    pub _dir: tempfile::TempDir,
}

/// A machine whose agents are the fake agent on a recording: `claude`, `codex`, `background`,
/// and `broken`, which can't start.
pub fn machine(max_sessions: usize) -> Machine {
    let dir = tempfile::tempdir().unwrap();
    let fixtures = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures");
    let agent = |script: &str, ask_mode: Option<&str>| AgentConfig {
        name: format!("Fake {script}"),
        command: vec![
            env!("CARGO_BIN_EXE_fake-agent").into(),
            format!("{fixtures}/{script}.jsonl"),
        ],
        ask_mode: ask_mode.map(Into::into),
        authenticate: None,
        env: Default::default(),
        login: None,
    };
    let config = Config {
        max_sessions,
        agents: BTreeMap::from([
            ("claude".into(), agent("claude", Some("default"))),
            ("codex".into(), agent("codex", None)),
            ("background".into(), agent("background", None)),
            (
                "broken".into(),
                AgentConfig {
                    name: "Broken".into(),
                    command: vec!["/no/such/agent".into()],
                    ask_mode: None,
                    authenticate: None,
                    env: Default::default(),
                    login: None,
                },
            ),
        ]),
    };
    let (up, from_machine) = mpsc::channel(1024);
    Machine {
        sessions: Sessions::new(dir.path(), config, "ak_run_machine_secret", up),
        from_machine,
        _dir: dir,
    }
}

pub fn start(agent: &str, prompt: &str) -> (SessionId, Down) {
    let id = SessionId::generate();
    let start = SessionStart {
        session_id: id.clone(),
        agent: agent.into(),
        repo_url: None,
        repos: Vec::new(),
        focus: None,
        branch: Some("ainkrad/test".into()),
        base: "HEAD".into(),
        prompt: prompt.into(),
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
    (id, Down::SessionStart(Box::new(start)))
}

impl Machine {
    pub async fn next(&mut self) -> Up {
        timeout(Duration::from_secs(10), self.from_machine.recv())
            .await
            .expect("the machine went quiet")
            .unwrap()
    }

    /// Rows up to and including the next `turn_end`.
    pub async fn turn(&mut self) -> Vec<SessionUpdateRow> {
        let mut rows = Vec::new();
        loop {
            match self.next().await {
                Up::SessionEvents { events, .. } => {
                    let ended = events
                        .iter()
                        .any(|row| matches!(row.update, Update::TurnEnd { .. }));
                    rows.extend(events);
                    if ended {
                        return rows;
                    }
                }
                other => panic!("expected rows, got {other:?}"),
            }
        }
    }

    /// The rows of `id`'s next turn, up to its `turn_end`; fails on another session's failure.
    pub async fn turn_of(&mut self, id: &SessionId) -> Vec<SessionUpdateRow> {
        let mut rows = Vec::new();
        loop {
            let frame = self.next().await;
            if let Some((failed, error)) = failure(frame.clone()) {
                panic!("{failed} failed: {error}");
            }
            if let Up::SessionEvents { session_id, events } = frame
                && &session_id == id
            {
                let ended = events
                    .iter()
                    .any(|row| matches!(row.update, Update::TurnEnd { .. }));
                rows.extend(events.into_iter().filter(|row| {
                    !matches!(row.update, Update::State { .. } | Update::Gap { .. })
                }));
                if ended {
                    return rows;
                }
            }
        }
    }

    pub async fn quiet(&mut self) -> bool {
        timeout(Duration::from_millis(500), self.from_machine.recv())
            .await
            .is_err()
    }
}

/// A failure arrives as a `state` row, in order with the session's other rows.
pub fn failure(frame: Up) -> Option<(SessionId, String)> {
    let Up::SessionEvents { session_id, events } = frame else {
        return None;
    };
    events.into_iter().find_map(|row| match row.update {
        Update::State {
            state: SessionState::Failed,
            error,
            ..
        } => Some((session_id.clone(), error.unwrap_or_default())),
        _ => None,
    })
}
