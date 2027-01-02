use super::*;
use serde_json::json;

fn session(state: State) -> Snapshot {
    Snapshot {
        state,
        title: "Fix it".into(),
        pending_ask: None,
        usage: None,
        error: None,
        step: None,
        step_call: None,
        branch: None,
        branches: Vec::new(),
        repos: Vec::new(),
        focus: None,
        needs: None,
    }
}

fn row(update: Value) -> Update {
    serde_json::from_value(update).unwrap()
}

fn ask() -> Update {
    row(json!({ "kind": "ask", "data": { "ask_id": "a1", "tool_call": {}, "options": [] } }))
}

fn acp(data: Value) -> Update {
    row(json!({ "kind": "acp", "data": data }))
}

#[test]
fn a_long_command_step_is_one_short_line() {
    let mut s = session(State::Working);
    let command = format!(
        "cargo test --workspace {}\nsecond line",
        "-p crate ".repeat(30)
    );
    apply(
        &mut s,
        Input::Row(&acp(
            json!({ "sessionUpdate": "tool_call", "toolCallId": "t", "title": command }),
        )),
    );
    let step = s.step.unwrap();
    assert!(step.chars().count() <= 61 && !step.contains('\n') && step.ends_with('…'));
}

#[test]
fn only_its_own_call_renames_the_step() {
    let mut s = session(State::Working);
    let call = |id: &str, title: &str| {
        acp(json!({ "sessionUpdate": "tool_call", "toolCallId": id, "title": title }))
    };
    let update = |id: &str, title: &str| {
        acp(json!({ "sessionUpdate": "tool_call_update", "toolCallId": id, "title": title }))
    };
    apply(&mut s, Input::Row(&call("a", "Read File")));
    apply(&mut s, Input::Row(&call("b", "Run tests")));
    apply(&mut s, Input::Row(&update("a", "Read README.md")));
    assert_eq!(s.step.as_deref(), Some("Run tests"));
    apply(&mut s, Input::Row(&update("b", "Run cargo test")));
    assert_eq!(s.step.as_deref(), Some("Run cargo test"));
    // A machine restart mid-turn ends the step with the turn.
    apply(&mut s, Input::Machine(&SessionState::Interrupted, None));
    assert_eq!((s.step, s.step_call), (None, None));
}

#[test]
fn the_step_follows_tool_calls_while_it_works() {
    let mut s = session(State::Working);
    let call = |title: &str| {
        row(
            json!({ "kind": "acp", "data": { "sessionUpdate": "tool_call", "toolCallId": "t", "title": title } }),
        )
    };
    assert!(apply(&mut s, Input::Row(&call("Edit README.md"))));
    assert_eq!(s.step.as_deref(), Some("Edit README.md"));
    let update = row(
        json!({ "kind": "acp", "data": { "sessionUpdate": "tool_call_update", "toolCallId": "t", "status": "completed" } }),
    );
    apply(&mut s, Input::Row(&update));
    assert_eq!(s.step.as_deref(), Some("Edit README.md"));
    apply(&mut s, Input::Row(&call("  ")));
    assert_eq!(s.step.as_deref(), Some("Edit README.md"));
    apply(&mut s, Input::Row(&ask()));
    assert_eq!(s.step.as_deref(), Some("Edit README.md"));
    apply(
        &mut s,
        Input::Row(&row(
            json!({ "kind": "turn_end", "data": { "stop_reason": "end_turn" } }),
        )),
    );
    assert_eq!((s.state, s.step.as_deref()), (State::Waiting, None));
    // Waiting, a stray tool call doesn't bring a step back.
    apply(&mut s, Input::Row(&call("Run tests")));
    assert_eq!(s.step, None);
}

#[test]
fn a_turn_moves_through_its_states() {
    let mut s = session(State::Starting);
    assert!(apply(
        &mut s,
        Input::Row(&row(
            json!({ "kind": "user", "data": { "text": "Fix it" } })
        ))
    ));
    assert_eq!(s.state, State::Working);
    apply(&mut s, Input::Row(&ask()));
    assert_eq!(
        (s.state, pending_ask_id(&s.pending_ask).as_deref()),
        (State::Asking, Some("a1"))
    );
    apply(
        &mut s,
        Input::Row(&row(
            json!({ "kind": "answer", "data": { "ask_id": "a1", "option_id": "o" } }),
        )),
    );
    assert_eq!((s.state, s.pending_ask.is_none()), (State::Working, true));
    let end = row(
        json!({ "kind": "turn_end", "data": { "stop_reason": "end_turn", "usage": { "inputTokens": 8, "outputTokens": 643, "cachedReadTokens": 900, "cachedWriteTokens": 100 } } }),
    );
    apply(&mut s, Input::Row(&end));
    apply(&mut s, Input::Row(&end));
    assert_eq!(s.state, State::Waiting);
    assert_eq!(
        s.usage(),
        Usage {
            input: 16,
            output: 1286,
            cached: 2000,
            cost_usd: None
        }
    );
}

#[test]
fn the_agent_names_the_session_and_reports_cost() {
    let mut s = session(State::Starting);
    apply(
        &mut s,
        Input::Row(&row(
            json!({ "kind": "acp", "data": { "sessionUpdate": "session_info_update", "title": "README and notes task list" } }),
        )),
    );
    apply(
        &mut s,
        Input::Row(&row(
            json!({ "kind": "acp", "data": { "sessionUpdate": "usage_update", "used": 1, "size": 2, "cost": { "amount": 0.04, "currency": "USD" } } }),
        )),
    );
    assert_eq!(
        (s.state, s.title.as_str()),
        (State::Working, "README and notes task list")
    );
    assert_eq!(s.usage().cost_usd, Some(0.04));
    // ACP's cost is a total: a later one replaces it.
    let cost = |amount: f64, meta: Value| {
        row(
            json!({ "kind": "acp", "data": { "sessionUpdate": "usage_update", "used": 1, "size": 2,
            "cost": { "amount": amount, "currency": "USD" }, "_meta": meta } }),
        )
    };
    apply(&mut s, Input::Row(&cost(0.25, json!({}))));
    assert_eq!(s.usage().cost_usd, Some(0.25));
    // Claude's adapter reports each turn's own cost: they add up.
    apply(
        &mut s,
        Input::Row(&cost(0.5, json!({ "_claude/model": "opus" }))),
    );
    assert_eq!(s.usage().cost_usd, Some(0.75));
    // An update that changes nothing the API shows reports no change.
    assert!(!apply(
        &mut s,
        Input::Row(&row(
            json!({ "kind": "acp", "data": { "sessionUpdate": "agent_message_chunk" } })
        ))
    ));
}

#[test]
fn the_machine_reports_failure_and_restarts() {
    let mut s = session(State::Starting);
    apply(
        &mut s,
        Input::Machine(&SessionState::Failed, Some("claude isn't logged in")),
    );
    assert_eq!(
        (s.state, s.error.as_deref()),
        (State::Failed, Some("claude isn't logged in"))
    );
    apply(&mut s, Input::Machine(&SessionState::Working, None));
    assert_eq!(s.state, State::Failed, "failed only moves to ended");

    let mut s = session(State::Asking);
    apply(&mut s, Input::Row(&ask()));
    apply(&mut s, Input::Machine(&SessionState::Interrupted, None));
    assert_eq!(
        (s.state, s.pending_ask.is_none()),
        (State::Interrupted, true)
    );
    apply(
        &mut s,
        Input::Machine(&SessionState::Unknown("paused".into()), None),
    );
    assert_eq!(s.state, State::Interrupted);
}

#[test]
fn a_title_keeps_the_repos_own_case() {
    assert_eq!(
        repo_case("Lanterna-sandbox src file overview", &["lanterna-sandbox"]),
        "lanterna-sandbox src file overview"
    );
    assert_eq!(repo_case("Fix the login", &[]), "Fix the login");
    assert_eq!(
        repo_case("Live-pass.txt in lanterna-sandbox", &["lanterna-sandbox"]),
        "live-pass.txt in lanterna-sandbox"
    );
    assert_eq!(repo_case("README.md cleanup", &[]), "README.md cleanup");
    assert_eq!(repo_case("Fix e.g. typos", &[]), "Fix e.g. typos");
}

#[test]
fn ended_is_final() {
    let mut s = session(State::Ended);
    for update in [
        ask(),
        row(json!({ "kind": "turn_end", "data": { "stop_reason": "x" } })),
    ] {
        apply(&mut s, Input::Row(&update));
    }
    apply(&mut s, Input::Machine(&SessionState::Working, None));
    assert_eq!((s.state, s.pending_ask.is_none()), (State::Ended, true));
}

#[test]
fn actions_follow_the_state() {
    use State::*;
    assert!(allows(Waiting, Action::Prompt) && allows(Interrupted, Action::Prompt));
    assert!(!allows(Working, Action::Prompt) && !allows(Starting, Action::Prompt));
    assert!(allows(Asking, Action::Answer) && !allows(Waiting, Action::Answer));
    assert!(allows(Working, Action::Cancel) && !allows(Waiting, Action::Cancel));
    assert!(allows(Failed, Action::End) && !allows(Ended, Action::End));
    assert!(!allows(Ended, Action::Mode) && !allows(Starting, Action::Diff));
    assert!(allows(Ended, Action::Files) && !allows(Working, Action::Files));
}

#[test]
fn a_turn_that_leaves_work_running_keeps_working() {
    let mut s = session(State::Working);
    let busy =
        row(json!({ "kind": "turn_end", "data": { "stop_reason": "end_turn", "busy": true } }));
    apply(&mut s, Input::Row(&busy));
    assert_eq!(s.state, State::Working);
    // The machine says when that work is over, with what the agent's last words ask.
    let over = row(
        json!({ "kind": "turn_end", "data": { "stop_reason": "end_turn",
        "needs": { "kind": "question", "text": "Skip the flaky test, or fix it?" } } }),
    );
    apply(&mut s, Input::Row(&over));
    let needs = s.needs.clone().map(|needs| (needs.kind, needs.text));
    assert_eq!(
        (s.state, needs),
        (
            State::Waiting,
            Some((
                NeedsKind::Question,
                "Skip the flaky test, or fix it?".into()
            ))
        )
    );
    // The next prompt answers it.
    apply(
        &mut s,
        Input::Row(&row(
            json!({ "kind": "user", "data": { "text": "Fix it" } }),
        )),
    );
    assert_eq!((s.state, s.needs.clone()), (State::Working, None));
}

#[test]
fn a_refused_turn_says_what_it_needs_in_plain_words() {
    let refused = |error: &str| {
        let mut s = session(State::Working);
        let end = json!({ "kind": "turn_end", "data": { "stop_reason": "error", "error": error } });
        apply(&mut s, Input::Row(&row(end)));
        assert_eq!(s.state, State::Waiting);
        s.needs.map(|needs| (needs.kind, needs.text)).unwrap()
    };
    // A provider's limit, however long its own words: the session is blocked, not failed.
    let quota = "agent executor error: Error 429, Message: You exceeded your current quota, Status: RESOURCE_EXHAUSTED, Details: [map[@type:type.googleapis.com/google.rpc.ErrorInfo]]";
    let (kind, text) = refused(quota);
    assert_eq!(kind, NeedsKind::Blocked);
    assert!(
        text.starts_with("Its account is at its usage limit."),
        "{text}"
    );
    assert_eq!(refused("Authentication required").0, NeedsKind::Blocked);
    // Anything else is the agent's own failure: one line of it.
    let long = format!("The model crashed: {}\nstack line", "x".repeat(300));
    let (kind, text) = refused(&long);
    assert_eq!(
        (kind, text.chars().count(), text.contains("stack")),
        (NeedsKind::Failed, FAILURE + 1, false)
    );
}
