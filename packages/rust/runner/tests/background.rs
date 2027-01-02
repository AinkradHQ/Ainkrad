//! Work an agent leaves running beyond its turn (a command in the background, a turn it starts
//! itself after a wake-up): the session keeps working until that is over, and Stop ends it.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use ainkrad_protocol::api::{NeedsKind, SessionState, SessionUpdateRow, Update};
use ainkrad_protocol::link::Down;

#[path = "support/sessions.rs"]
mod support;
use support::{machine, start};

/// How the turn in `rows` ended: its stop reason, whether work goes on, and what it needs.
fn ended(rows: &[SessionUpdateRow]) -> (&str, bool, Option<(&NeedsKind, &str)>) {
    match &rows.last().unwrap().update {
        Update::TurnEnd {
            stop_reason,
            busy,
            needs,
            ..
        } => (
            stop_reason,
            *busy,
            needs
                .as_ref()
                .map(|needs| (&needs.kind, needs.text.as_str())),
        ),
        other => panic!("expected a turn's end, got {other:?}"),
    }
}

#[tokio::test]
async fn a_session_works_until_what_it_left_running_is_over() {
    let mut machine = machine(4);
    let (id, frame) = start("background", "Run the tests");
    machine.sessions.handle(frame);

    // The turn ends with its command still running: the row says so, and the updates about the
    // command itself are never rows.
    let rows = machine.turn().await;
    assert_eq!(ended(&rows), ("end_turn", true, None));
    assert!(rows.iter().all(|row| !matches!(
        &row.update,
        Update::Acp(acp) if acp["sessionUpdate"].as_str().is_some_and(|kind| kind.starts_with("async_task_"))
    )));
    assert!(machine.quiet().await, "it waits while the command runs");

    // The command ends and the agent starts a turn of its own on the result. Only once that is
    // over does the session wait, with what the agent's last words ask of the person.
    machine.sessions.handle(Down::SessionMode {
        session_id: id.clone(),
        mode: "wake".into(),
    });
    let rows = machine.turn().await;
    assert!(
        rows.iter().all(|row| !matches!(
            row.update,
            Update::State {
                state: SessionState::Working,
                ..
            }
        )),
        "it never left working, so nothing says it works again"
    );
    assert_eq!(
        ended(&rows),
        (
            "end_turn",
            false,
            Some((
                &NeedsKind::Question,
                "should the flaky one be skipped or fixed?"
            ))
        )
    );

    // Stop ends a session that only has a command running.
    machine.sessions.handle(Down::SessionPrompt {
        session_id: id.clone(),
        text: "Again".into(),
        attachments: None,
    });
    assert_eq!(ended(&machine.turn().await), ("end_turn", true, None));
    machine
        .sessions
        .handle(Down::SessionCancel { session_id: id });
    assert_eq!(ended(&machine.turn().await), ("cancelled", false, None));
}
