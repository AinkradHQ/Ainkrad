use super::stops::REFUSED;
use super::*;

fn facts(tool: Tool) -> Facts {
    Facts {
        ask: "ask-1".into(),
        tool,
        inside: true,
        once: true,
        plans: false,
        project: "prj_1".into(),
        command: None,
        shape: None,
        allowed: 0,
        refused: 0,
        stopped: None,
    }
}

fn allows(facts: &Facts) -> bool {
    decide(facts).chosen.as_deref() == Some(ALLOW)
}

#[test]
fn only_a_plain_edit_inside_the_folder_is_allowed() {
    assert!(allows(&facts(Tool::Edit)));
    assert!(!allows(&Facts {
        inside: false,
        ..facts(Tool::Edit)
    }));
    assert!(!allows(&Facts {
        once: false,
        ..facts(Tool::Edit)
    }));
    assert!(!allows(&facts(Tool::Other)));
    // A plan is the person's to approve, and says so even in a session that is stopped.
    let plan = Facts {
        stopped: Some(OUTSIDE.into()),
        ..facts(Tool::Plan)
    };
    assert!(!allows(&plan));
    assert_eq!(
        why_not(&plan).as_deref(),
        Some("A plan is yours to approve")
    );
    // Plan mode: a write asks, wherever the file is.
    assert!(plans(Some("Plan")) && !plans(Some("acceptEdits")) && !plans(None));
    assert!(!allows(&Facts {
        plans: true,
        ..facts(Tool::Edit)
    }));
    for stopped in [REFUSED, OUTSIDE] {
        let stopped = Some(stopped.to_owned());
        assert!(!allows(&Facts {
            stopped,
            ..facts(Tool::Edit)
        }));
    }
    // What isn't allowed waits, and says why.
    let outside = decide(&Facts {
        inside: false,
        ..facts(Tool::Edit)
    });
    assert_eq!(outside.chosen.as_deref(), Some(WAIT));
    let why = outside.candidates[0].rejected.as_deref();
    assert!(why.is_some_and(|why| why.contains("outside")));
}

#[test]
fn a_fetch_or_an_unknown_tool_given_an_address_or_a_search_brings_text_in() {
    let step = |kind: &str, input: serde_json::Value| serde_json::json!({ "sessionUpdate": "tool_call", "toolCallId": "t1", "kind": kind, "rawInput": input });
    let none = serde_json::json!({});
    assert!(brings_in(&step("fetch", none.clone())));
    assert!(brings_in(&step(
        "other",
        serde_json::json!({ "query": "rate limits" })
    )));
    assert!(brings_in(&step(
        "other",
        serde_json::json!({ "url": "https://example.test" })
    )));
    assert!(!brings_in(&step("other", none.clone())));
    assert!(!brings_in(&step(
        "search",
        serde_json::json!({ "query": "fn main" })
    )));
    assert!(!brings_in(&step("edit", none)));
    // A command that asks GitHub or the web prints what others wrote there.
    let ran = |command: &str| step("execute", serde_json::json!({ "command": command }));
    assert!(brings_in(&ran("gh issue view 5 --comments")));
    assert!(brings_in(&ran("cd web && rtk gh pr view 12 | head")));
    assert!(brings_in(&ran("curl https://example.test")));
    assert!(brings_in(&ran("\"gh\" pr 'view' 5 --comments")));
    assert!(!brings_in(&ran("gh pr checks 12")));
    assert!(!brings_in(&ran("cargo test")));
    let talk =
        serde_json::json!({ "sessionUpdate": "agent_message_chunk", "content": { "query": "x" } });
    assert!(!brings_in(&talk));
}

#[test]
fn a_command_is_picked_only_once_the_person_allowed_it_and_never_refused_it() {
    let command = |allowed, refused| Facts {
        allowed,
        refused,
        ..facts(Tool::Command)
    };
    assert!(!allows(&command(0, 0)));
    assert!(!allows(&command(KNOWN - 1, 0)));
    assert!(allows(&command(KNOWN, 0)));
    assert!(!allows(&command(KNOWN + 5, 1)));
    let twice = decide(&command(2, 0));
    assert_eq!(
        twice.candidates[0].rejected.as_deref(),
        Some("You allowed this command 2 of 3 times")
    );
    // A command with a kind is counted, and named, by it.
    let kind = decide(&Facts {
        shape: Some("gh run view --log".into()),
        ..command(1, 0)
    });
    assert_eq!(
        kind.candidates[0].rejected.as_deref(),
        Some("You allowed `gh run view --log` commands 1 of 3 times")
    );
}
