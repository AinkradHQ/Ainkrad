//! Rows survive a dropped link and a restart (E3-7), against the fake agent.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::collections::BTreeMap;
use std::path::Path;
use std::time::Duration;

use ainkrad_protocol::api::{SessionState, SessionUpdateRow, Update};
use ainkrad_protocol::ids::{DeviceId, SessionId};
use ainkrad_protocol::link::{Ack, Down, SessionStart, Up};
use ainkrad_runner::session::Sessions;
use ainkrad_runner::state::{AgentConfig, Config};
use tokio::sync::mpsc;
use tokio::time::timeout;

fn sessions(dir: &Path) -> (Sessions, mpsc::Receiver<Up>) {
    let script = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures");
    let agent = |name: &str| AgentConfig {
        name: name.into(),
        command: vec![
            env!("CARGO_BIN_EXE_fake-agent").into(),
            format!("{script}/{name}.jsonl"),
        ],
        ask_mode: (name == "claude").then(|| "default".into()),
        authenticate: None,
        env: Default::default(),
        login: None,
    };
    let config = Config {
        max_sessions: 4,
        agents: BTreeMap::from([
            ("claude".into(), agent("claude")),
            ("codex".into(), agent("codex")),
        ]),
    };
    let (up, from_machine) = mpsc::channel(1024);
    (
        Sessions::new(dir, config, "ak_run_machine_secret", up),
        from_machine,
    )
}

fn start(agent: &str) -> (SessionId, Down) {
    let id = SessionId::generate();
    let start = SessionStart {
        session_id: id.clone(),
        agent: agent.into(),
        repo_url: None,
        repos: Vec::new(),
        focus: None,
        branch: Some("ainkrad/test".into()),
        base: "HEAD".into(),
        prompt: "Fix it".into(),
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

/// Rows until one matches `until`.
async fn rows_until(
    from: &mut mpsc::Receiver<Up>,
    until: impl Fn(&Update) -> bool,
) -> Vec<SessionUpdateRow> {
    let mut rows = Vec::new();
    loop {
        let frame = timeout(Duration::from_secs(10), from.recv())
            .await
            .expect("the machine went quiet")
            .unwrap();
        let Up::SessionEvents { events, .. } = frame else {
            continue;
        };
        for row in events {
            let done = until(&row.update);
            rows.push(row);
            if done {
                return rows;
            }
        }
    }
}

async fn quiet(from: &mut mpsc::Receiver<Up>) -> bool {
    timeout(Duration::from_millis(500), from.recv())
        .await
        .is_err()
}

fn seqs(rows: &[SessionUpdateRow]) -> Vec<u64> {
    rows.iter().map(|row| row.seq).collect()
}

#[test]
fn a_killed_machine_picks_its_sessions_up_again() {
    let dir = tempfile::tempdir().unwrap();

    // The first run gets to the agent's first question, then dies with nothing acked.
    let first = tokio::runtime::Runtime::new().unwrap();
    let (id, before) = first.block_on(async {
        let (mut sessions, mut from) = sessions(dir.path());
        let (id, frame) = start("claude");
        sessions.handle(frame);
        let rows = rows_until(&mut from, |update| matches!(update, Update::Ask(_))).await;
        // Hello reports it asking, or a reconnecting Core would drop the open question.
        let mut asking = false;
        for _ in 0..50 {
            asking = sessions
                .outbox()
                .marks()
                .first()
                .is_some_and(|mark| mark.state == SessionState::Asking);
            if asking {
                break;
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        assert!(asking, "the machine doesn't report the session as asking");
        (id, rows)
    });
    first.shutdown_background();
    let asked = before.last().unwrap().seq;

    tokio::runtime::Runtime::new().unwrap().block_on(async {
        let (mut sessions, mut from) = sessions(dir.path());
        let marks = sessions.outbox().marks();
        assert_eq!(marks.len(), 1);
        assert_eq!((&marks[0].id, &marks[0].state, marks[0].last_seq), (&id, &SessionState::Interrupted, asked + 1));

        // Everything unacked goes again, in order, ending with the interruption.
        let resent = rows_until(&mut from, |update| matches!(update, Update::State { .. })).await;
        assert_eq!(seqs(&resent), (1..=asked + 1).collect::<Vec<_>>());
        assert!(matches!(&resent.last().unwrap().update, Update::State { state: SessionState::Interrupted, .. }));

        // A reconnect where Core has everything sends nothing again.
        sessions.handle(Down::Welcome { runner_id: DeviceId::generate(), ack: vec![Ack { session_id: id.clone(), seq: asked + 1 }] });
        assert!(quiet(&mut from).await);

        // The next prompt reloads the agent's session; its replayed history isn't sent as rows.
        sessions.handle(Down::SessionPrompt { session_id: id.clone(), text: "Go on".into(), attachments: None });
        let turn = rows_until(&mut from, |update| matches!(update, Update::TurnEnd { .. })).await;
        assert_eq!(seqs(&turn), (asked + 2..asked + 2 + turn.len() as u64).collect::<Vec<_>>());
        assert!(matches!(&turn[0].update, Update::User { text, .. } if text == "Go on"));
        let replayed = turn.iter().any(|row| matches!(&row.update, Update::Acp(acp) if acp["sessionUpdate"] == "user_message_chunk"));
        assert!(!replayed, "the reloaded history was sent again");
        assert!(matches!(&turn.last().unwrap().update, Update::TurnEnd { stop_reason, .. } if stop_reason == "end_turn"));
    });
}

#[tokio::test]
async fn acks_while_a_session_opens_keep_its_numbering() {
    let dir = tempfile::tempdir().unwrap();
    let (mut sessions, mut from) = sessions(dir.path());
    let (id, frame) = start("claude");
    sessions.handle(frame);
    // Like Core: ack every frame as it arrives, from the first row on.
    let mut rows: Vec<SessionUpdateRow> = Vec::new();
    while !rows.iter().any(|row| matches!(row.update, Update::Ask(_))) {
        let frame = timeout(Duration::from_secs(10), from.recv())
            .await
            .unwrap()
            .unwrap();
        let Up::SessionEvents { events, .. } = frame else {
            continue;
        };
        sessions.handle(Down::Ack(Ack {
            session_id: id.clone(),
            seq: events.last().unwrap().seq,
        }));
        rows.extend(events);
    }
    assert_eq!(seqs(&rows), (1..=rows.len() as u64).collect::<Vec<_>>());
    assert!(
        rows.iter()
            .any(|row| matches!(&row.update, Update::User { text, .. } if text == "Fix it"))
    );
}

#[tokio::test]
async fn a_reconnect_resends_only_what_core_lacks() {
    let dir = tempfile::tempdir().unwrap();
    let (mut sessions, mut from) = sessions(dir.path());
    let (id, frame) = start("codex");
    sessions.handle(frame);
    let turn = rows_until(&mut from, |update| matches!(update, Update::TurnEnd { .. })).await;
    let last = turn.last().unwrap().seq;

    sessions.handle(Down::Ack(Ack {
        session_id: id.clone(),
        seq: 5,
    }));
    let kept = std::fs::read_to_string(
        dir.path()
            .join("sessions")
            .join(id.as_str())
            .join("rows.jsonl"),
    )
    .unwrap();
    assert_eq!(
        kept.lines().count() as u64,
        last - 5,
        "acked rows leave the disk"
    );

    sessions.handle(Down::Welcome {
        runner_id: DeviceId::generate(),
        ack: vec![Ack {
            session_id: id.clone(),
            seq: 5,
        }],
    });
    let resent = rows_until(&mut from, |update| matches!(update, Update::TurnEnd { .. })).await;
    assert_eq!(seqs(&resent), (6..=last).collect::<Vec<_>>());

    // Core holds more than this machine: numbering goes on after Core's.
    let welcome = |seq| Down::Welcome {
        runner_id: DeviceId::generate(),
        ack: vec![Ack {
            session_id: id.clone(),
            seq,
        }],
    };
    sessions.handle(welcome(last + 10));
    sessions.handle(Down::SessionPrompt {
        session_id: id.clone(),
        text: "Next".into(),
        attachments: None,
    });
    let next = rows_until(&mut from, |update| matches!(update, Update::TurnEnd { .. })).await;
    assert_eq!(next[0].seq, last + 11);

    // A session Core no longer lists keeps nothing, and isn't resent.
    sessions.handle(Down::Welcome {
        runner_id: DeviceId::generate(),
        ack: vec![],
    });
    assert!(!dir.path().join("sessions").join(id.as_str()).exists());
    assert!(quiet(&mut from).await);
}

#[tokio::test]
async fn an_ended_session_keeps_nothing() {
    let dir = tempfile::tempdir().unwrap();
    let (mut sessions, mut from) = sessions(dir.path());
    let (id, frame) = start("codex");
    sessions.handle(frame);
    rows_until(&mut from, |update| matches!(update, Update::TurnEnd { .. })).await;
    sessions.handle(Down::SessionEnd {
        session_id: id.clone(),
    });
    assert!(
        !dir.path().join("sessions").join(id.as_str()).exists(),
        "an ended session keeps nothing"
    );
}

#[tokio::test]
async fn past_its_limit_a_session_keeps_the_newest_rows_and_a_gap() {
    use ainkrad_runner::outbox::{Limits, Outbox};
    let dir = tempfile::tempdir().unwrap();
    let id = SessionId::generate();
    let chunk = || {
        Update::Acp(
            serde_json::json!({ "sessionUpdate": "agent_message_chunk", "content": { "type": "text", "text": "x" } }),
        )
    };
    let kept = || -> Vec<(u64, Option<(u64, u64)>)> {
        let mut rows = Vec::new();
        for line in std::fs::read_to_string(
            dir.path()
                .join("sessions")
                .join(id.as_str())
                .join("rows.jsonl"),
        )
        .unwrap()
        .lines()
        {
            let row: SessionUpdateRow = serde_json::from_str(line).unwrap();
            let gap = match row.update {
                Update::Gap { from, to } => Some((from, to)),
                _ => None,
            };
            rows.push((row.seq, gap));
        }
        rows
    };

    // Nobody reads the link, so nothing is acked.
    let (up, _link) = mpsc::channel(1);
    let (outbox, _) = Outbox::open_with(
        dir.path(),
        up,
        Limits {
            rows: 10,
            bytes: 1 << 20,
        },
    );
    for _ in 0..11 {
        outbox.push(&id, chunk());
    }
    // Over 10: down to 9 with the gap, which takes the last dropped seq.
    let rows = kept();
    assert_eq!(rows[0], (3, Some((1, 3))));
    assert_eq!(
        rows[1..].iter().map(|r| r.0).collect::<Vec<_>>(),
        (4..=11).collect::<Vec<_>>()
    );

    // A later drop grows the same gap; numbering goes on.
    for _ in 0..2 {
        outbox.push(&id, chunk());
    }
    let rows = kept();
    assert_eq!(rows.len(), 9);
    assert_eq!(rows[0], (5, Some((1, 5))));
    assert_eq!(rows.last().unwrap().0, 13);
    assert_eq!(outbox.next_seq(&id), 14);

    // The byte limit drops rows the same way.
    let dir2 = tempfile::tempdir().unwrap();
    let (up, _link) = mpsc::channel(1);
    let (small, _) = Outbox::open_with(
        dir2.path(),
        up,
        Limits {
            rows: 10_000,
            bytes: 2_000,
        },
    );
    for _ in 0..100 {
        small.push(&id, chunk());
    }
    let file = dir2
        .path()
        .join("sessions")
        .join(id.as_str())
        .join("rows.jsonl");
    assert!(std::fs::metadata(&file).unwrap().len() <= 2_000);
    assert!(
        std::fs::read_to_string(&file)
            .unwrap()
            .starts_with(r#"{"seq":"#)
    );
    assert!(
        std::fs::read_to_string(&file)
            .unwrap()
            .lines()
            .next()
            .unwrap()
            .contains(r#""kind":"gap""#)
    );
}

/// A log sink the test can read: every thread writes its warnings into one buffer.
#[derive(Clone, Default)]
struct Logs(std::sync::Arc<std::sync::Mutex<Vec<u8>>>);

impl std::io::Write for Logs {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(bytes);
        Ok(bytes.len())
    }
    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

/// Saves from several threads at once (a state change and an ack's re-save) must each land whole:
/// they shared one `meta.tmp`, so a rename failed ("couldn't save the session's state") and an
/// older state could be the one left on disk for a restart.
#[tokio::test(flavor = "multi_thread")]
async fn saves_at_once_each_land_whole() {
    use ainkrad_runner::outbox::{Meta, Outbox};
    let dir = tempfile::tempdir().unwrap();
    let (up, _from_machine) = mpsc::channel(16);
    let (outbox, _) = Outbox::open(dir.path(), up);
    let id = SessionId::generate();
    let meta = |mode: String| Meta {
        agent: "claude".into(),
        repo_url: None,
        repos: Vec::new(),
        focus: None,
        branch: Some("ainkrad/test".into()),
        base: "HEAD".into(),
        mode: Some(mode),
        acp_id: "acp".into(),
        state: SessionState::Waiting,
        notes: false,
        brief: None,
        told: false,
    };
    let logs = Logs::default();
    std::thread::scope(|scope| {
        for t in 0..8 {
            let (outbox, id, meta, logs) = (&outbox, &id, &meta, logs.clone());
            scope.spawn(move || {
                let subscriber = tracing_subscriber::fmt()
                    .with_writer(move || logs.clone())
                    .finish();
                tracing::subscriber::with_default(subscriber, || {
                    for i in 0..500 {
                        outbox.save(id, &meta(format!("{t}-{i}")));
                    }
                });
            });
        }
    });
    let logs = String::from_utf8(logs.0.lock().unwrap().clone()).unwrap();
    assert!(!logs.contains("couldn't save"), "{logs}");
    let (up, _from_machine) = mpsc::channel(16);
    let (_, restored) = Outbox::open(dir.path(), up);
    let (_, back) = restored
        .iter()
        .find(|(r, _)| r == &id)
        .expect("the session is back");
    assert!(
        back.mode.as_deref().is_some_and(|m| m.ends_with("-499")),
        "{back:?}"
    );
}

/// An ack while the session saves a new state must not undo it: the ack re-saved a copy of the state
/// it read before writing the rows, so an `asking` saved meanwhile went back to `working`, the next
/// hello told Core `working`, and Core dropped the open question (e2e, 2026-12-28).
#[tokio::test(flavor = "multi_thread")]
async fn an_ack_never_undoes_a_state_saved_meanwhile() {
    use ainkrad_runner::outbox::{Meta, Outbox};
    use std::sync::atomic::{AtomicBool, Ordering};
    let dir = tempfile::tempdir().unwrap();
    let (up, _from_machine) = mpsc::channel(16);
    let (outbox, _) = Outbox::open(dir.path(), up);
    let id = SessionId::generate();
    let meta = |i: usize| Meta {
        agent: "claude".into(),
        repo_url: None,
        repos: Vec::new(),
        focus: None,
        branch: Some("ainkrad/test".into()),
        base: "HEAD".into(),
        mode: Some(i.to_string()),
        acp_id: "acp".into(),
        state: if i.is_multiple_of(2) {
            SessionState::Working
        } else {
            SessionState::Asking
        },
        notes: false,
        brief: None,
        told: false,
    };
    // Rows the acks rewrite: the longer that write, the wider the window an old copy could slip through.
    let long = "x".repeat(4096);
    for _ in 0..16 {
        outbox.push(&id, Update::Note { text: long.clone() });
    }
    outbox.save(&id, &meta(0));
    let (done, mut undone) = (AtomicBool::new(false), 0);
    std::thread::scope(|scope| {
        let (outbox, id, done, long) = (&outbox, &id, &done, &long);
        scope.spawn(move || {
            while !done.load(Ordering::Relaxed) {
                // Each ack drops the oldest row; the session keeps adding one, so every ack rewrites.
                let seq = outbox.next_seq(id).saturating_sub(16);
                outbox.ack(&Ack {
                    session_id: id.clone(),
                    seq,
                });
            }
        });
        for i in 1..=1000 {
            outbox.push(id, Update::Note { text: long.clone() });
            outbox.save(id, &meta(i));
            std::thread::sleep(Duration::from_micros(200));
            let now = outbox.marks().into_iter().find(|m| m.id == *id).unwrap();
            if now.state != meta(i).state {
                undone += 1;
            }
        }
        done.store(true, Ordering::Relaxed);
    });
    assert_eq!(
        undone, 0,
        "an ack put back a state saved before the last one"
    );
}

/// A session that failed stays failed after the machine restarts: it is never picked up again as
/// interrupted.
#[tokio::test]
async fn a_failed_session_stays_failed_after_a_restart() {
    use ainkrad_runner::outbox::{Meta, Outbox};
    let dir = tempfile::tempdir().unwrap();
    let id = SessionId::generate();
    {
        let (up, _from_machine) = mpsc::channel(16);
        let (outbox, _) = Outbox::open(dir.path(), up);
        outbox.save(
            &id,
            &Meta {
                agent: "claude".into(),
                repo_url: None,
                repos: Vec::new(),
                focus: None,
                branch: None,
                base: "HEAD".into(),
                mode: None,
                acp_id: "acp".into(),
                state: SessionState::Asking,
                notes: false,
                brief: None,
                told: false,
            },
        );
        outbox.push(
            &id,
            Update::State {
                state: SessionState::Failed,
                error: Some("the agent exited".into()),
                login_id: None,
            },
        );
    }
    let (up, _from_machine) = mpsc::channel(16);
    let (_, restored) = Outbox::open(dir.path(), up);
    assert!(
        restored.iter().all(|(r, _)| r != &id),
        "a failed session came back"
    );
}
