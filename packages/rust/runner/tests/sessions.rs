//! Sessions (E3-5) against the fake agent replaying the M0 recordings.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::collections::BTreeMap;
use std::time::Duration;

use ainkrad_protocol::api::{SessionUpdateRow, Update};
use ainkrad_protocol::link::{Down, Up};
use ainkrad_runner::session::Sessions;
use ainkrad_runner::state::Config;
use tokio::sync::mpsc;

#[path = "support/sessions.rs"]
mod support;
use support::{Machine, failure, machine, start};

#[tokio::test]
async fn a_sessions_first_prompt_names_what_was_attached_in_its_row() {
    let mut machine = machine(4);
    let (_, Down::SessionStart(mut start)) = start("codex", "Read this") else {
        panic!("not a start")
    };
    let file = |data: Option<&str>| serde_json::json!({ "type": "file", "name": "plan.md", "mime_type": "text/markdown", "data": data });
    start.attachments = vec![file(Some("IyBQbGFu"))];
    machine.sessions.handle(Down::SessionStart(start));
    // Its row names the file and keeps none of its bytes.
    let rows = machine.turn().await;
    let Update::User { attachments, .. } = &rows[0].update else {
        panic!("not the prompt")
    };
    let mut named = file(None);
    named.as_object_mut().unwrap().remove("data");
    assert_eq!(attachments, &[named]);
}

#[tokio::test]
async fn a_session_runs_turns_with_rows_numbered_from_one() {
    let mut machine = machine(4);
    let (id, frame) = start("codex", "Add a line saying hello to README.md");
    machine.sessions.handle(frame);

    let first = machine.turn().await;
    assert!(
        matches!(&first[0].update, Update::User { text, .. } if text == "Add a line saying hello to README.md")
    );
    assert!(first.iter().any(|row| matches!(&row.update, Update::Acp(acp) if acp["sessionUpdate"] == "session_info_update")));
    assert!(
        matches!(&first.last().unwrap().update, Update::TurnEnd { stop_reason, .. } if stop_reason == "end_turn")
    );

    machine.sessions.handle(Down::SessionPrompt {
        session_id: id.clone(),
        text: "And more".into(),
        attachments: None,
    });
    let second = machine.turn().await;
    assert!(matches!(&second[0].update, Update::User { text, .. } if text == "And more"));

    let seqs: Vec<u64> = first.iter().chain(&second).map(|row| row.seq).collect();
    assert_eq!(
        seqs,
        (1..=seqs.len() as u64).collect::<Vec<_>>(),
        "seq from 1, no holes"
    );

    machine.sessions.handle(Down::SessionEnd {
        session_id: id.clone(),
    });
    machine.sessions.handle(Down::SessionPrompt {
        session_id: id,
        text: "Too late".into(),
        attachments: None,
    });
    assert!(machine.quiet().await, "an ended session says nothing more");
}

#[tokio::test]
async fn a_mode_the_agent_lacks_is_skipped_not_fatal() {
    let mut machine = machine(4);
    let (_, mut frame) = start("codex", "Add a line saying hello to README.md");
    if let Down::SessionStart(start) = &mut frame {
        start.mode = Some("acceptEdits".into());
    }
    machine.sessions.handle(frame);
    let rows = machine.turn().await;
    assert!(
        matches!(&rows.last().unwrap().update, Update::TurnEnd { stop_reason, .. } if stop_reason == "end_turn"),
        "Codex has no acceptEdits mode: the session runs in its own"
    );
}

/// The agent reports every setting when its mode is set, the model still its default; the model is
/// set after that, and what the agent answers then has to reach Core too.
#[tokio::test]
async fn a_start_says_which_model_it_runs_on() {
    // Reads rows until one satisfies `found`; the recorded turn then waits on a request.
    async fn until(machine: &mut Machine, found: impl Fn(&Update) -> bool) {
        loop {
            if let Up::SessionEvents { events, .. } = machine.next().await
                && events.iter().any(|row| found(&row.update))
            {
                return;
            }
        }
    }
    let mut machine = machine(4);
    let (_, mut frame) = start("claude", "Add a line saying hello to README.md");
    if let Down::SessionStart(start) = &mut frame {
        start.mode = Some("default".into());
        start.model = Some("sonnet".into());
    }
    machine.sessions.handle(frame);
    until(&mut machine, |update| {
        let Update::Acp(acp) = update else {
            return false;
        };
        let mut options = acp["configOptions"].as_array().into_iter().flatten();
        options.any(|option| option["id"] == "model" && option["currentValue"] == "sonnet")
    })
    .await;

    // A model the agent doesn't offer: the session runs, and says it is on the agent's own.
    let mut machine = self::machine(4);
    let (_, mut frame) = start("claude", "Add a line saying hello to README.md");
    if let Down::SessionStart(start) = &mut frame {
        start.model = Some("opus-9".into());
    }
    machine.sessions.handle(frame);
    until(&mut machine, |update| {
        matches!(update, Update::Note { text } if text == "This agent doesn't offer the model opus-9 here: it runs on its own.")
    })
    .await;
}

#[tokio::test]
async fn a_start_sent_twice_runs_once() {
    let mut machine = machine(4);
    let (_, frame) = start("codex", "Go");
    machine.sessions.handle(frame.clone());
    machine.sessions.handle(frame);
    let rows = machine.turn().await;
    assert_eq!(rows.iter().filter(|row| row.seq == 1).count(), 1);
    assert!(machine.quiet().await);
}

#[tokio::test]
async fn a_permission_request_becomes_an_ask() {
    let mut machine = machine(4);
    let (_, frame) = start("claude", "Fix it");
    machine.sessions.handle(frame);
    let ask = loop {
        let Up::SessionEvents { events, .. } = machine.next().await else {
            panic!("expected rows")
        };
        if let Some(Update::Ask(ask)) = events
            .into_iter()
            .map(|row| row.update)
            .find(|u| matches!(u, Update::Ask(_)))
        {
            break ask;
        }
    };
    assert!(!ask.ask_id.is_empty());
    assert!(
        ask.options.iter().any(|option| option.kind == "allow_once"),
        "{:?}",
        ask.options
    );
    assert!(ask.tool_call["toolCallId"].is_string());
    assert!(machine.quiet().await, "held until answered");
}

/// The next ask's id, skipping other rows.
async fn next_ask(machine: &mut Machine) -> String {
    loop {
        let Up::SessionEvents { events, .. } = machine.next().await else {
            panic!("expected rows")
        };
        for row in events {
            if let Update::Ask(ask) = row.update {
                return ask.ask_id;
            }
        }
    }
}

#[tokio::test]
async fn answers_let_the_turn_go_on() {
    let mut machine = machine(4);
    let (id, frame) = start("claude", "Fix it");
    machine.sessions.handle(frame);
    let answer = |ask_id: String, rule: Option<&str>| Down::SessionAnswer {
        session_id: id.clone(),
        ask_id,
        option_id: "allow".into(),
        rule: rule.map(str::to_owned),
    };

    let first = next_ask(&mut machine).await;
    machine.sessions.handle(answer("nope".into(), None));
    machine.sessions.handle(answer(first.clone(), None));
    let second = next_ask(&mut machine).await;
    assert_ne!(first, second);
    // Answered by the person's own rule: the row says which.
    machine
        .sessions
        .handle(answer(second.clone(), Some("cargo test")));

    let rest = machine.turn().await;
    assert!(
        matches!(&rest[0].update, Update::Answer { ask_id, option_id, rule } if *ask_id == second && option_id == "allow" && rule.as_deref() == Some("cargo test"))
    );
    assert!(
        matches!(&rest.last().unwrap().update, Update::TurnEnd { stop_reason, .. } if stop_reason == "end_turn")
    );
}

#[tokio::test]
async fn cancel_ends_the_turn_and_the_session_goes_on() {
    let mut machine = machine(4);
    let (id, frame) = start("claude", "Fix it");
    machine.sessions.handle(frame);
    next_ask(&mut machine).await;
    machine.sessions.handle(Down::SessionCancel {
        session_id: id.clone(),
    });
    let rows = machine.turn().await;
    assert!(
        matches!(&rows.last().unwrap().update, Update::TurnEnd { stop_reason, .. } if stop_reason == "cancelled")
    );

    machine.sessions.handle(Down::SessionMode {
        session_id: id.clone(),
        mode: "acceptEdits".into(),
    });
    machine.sessions.handle(Down::SessionPrompt {
        session_id: id,
        text: "Again".into(),
        attachments: None,
    });
    let again = machine.turn().await;
    assert!(matches!(&again[0].update, Update::User { text, .. } if text == "Again"));
    assert!(
        matches!(&again.last().unwrap().update, Update::TurnEnd { stop_reason, .. } if stop_reason == "end_turn")
    );
}

#[tokio::test]
async fn sessions_that_cant_run_fail_with_a_reason() {
    let mut machine = machine(1);
    for (agent, says) in [
        ("gemini", "no agent `gemini`"),
        ("broken", "Couldn't start Broken"),
    ] {
        let (id, mut frame) = start(agent, "Go");
        if let Down::SessionStart(start) = &mut frame {
            start.github = Some(ainkrad_protocol::link::GitHub {
                token: "gho_core_token_0123456789".into(),
                ..Default::default()
            });
        }
        machine.sessions.handle(frame);
        let (session_id, error) = failure(machine.next().await).expect("expected a failure");
        assert_eq!(session_id, id);
        assert!(error.contains(says), "{error}");
        // It never ran: Core's tokens are gone already, not at the next machine start.
        let lent = machine._dir.path().join("github").join(id.as_str());
        assert!(!lent.exists(), "{agent}: its GitHub token stayed");
    }

    let (_, Down::SessionStart(mut bad)) = start("codex", "Go") else {
        unreachable!()
    };
    bad.session_id = "../../escape".to_owned().into();
    machine.sessions.handle(Down::SessionStart(bad));
    assert!(machine.quiet().await, "a start with a bad id is skipped");
}

#[tokio::test]
async fn an_idle_session_gives_its_slot_to_one_that_needs_it() {
    // One slot: a Ready session stops its agent for a new one, and reloads it on its next prompt.
    let mut machine = machine(1);
    let (one, frame) = start("codex", "One");
    machine.sessions.handle(frame);
    assert_eq!(machine.turn_of(&one).await[0].session(), "One");

    let (two, frame) = start("codex", "Two");
    machine.sessions.handle(frame);
    assert_eq!(machine.turn_of(&two).await[0].session(), "Two");

    machine.sessions.handle(Down::SessionPrompt {
        session_id: one.clone(),
        text: "One again".into(),
        attachments: None,
    });
    assert_eq!(machine.turn_of(&one).await[0].session(), "One again");
}

trait Said {
    /// The text of a `user` row.
    fn session(&self) -> &str;
}

impl Said for SessionUpdateRow {
    fn session(&self) -> &str {
        match &self.update {
            Update::User { text, .. } => text,
            other => panic!("expected the prompt first, got {other:?}"),
        }
    }
}

#[tokio::test]
async fn the_brain_s_brief_goes_before_the_first_prompt_and_is_never_the_person_s() {
    let mut machine = machine(4);
    let dir = machine._dir.path().to_owned();
    let (id, mut frame) = start("codex", "Go");
    if let Down::SessionStart(start) = &mut frame {
        start.brief = Some("Notes from Ainkrad: use pnpm here.".into());
    }
    machine.sessions.handle(frame);
    let first = machine.turn_of(&id).await;
    machine.sessions.handle(Down::SessionPrompt {
        session_id: id.clone(),
        text: "And more".into(),
        attachments: None,
    });
    let second = machine.turn_of(&id).await;

    // The agent read it once, in front of the first prompt.
    let log = std::fs::read_to_string(dir.join(format!("logs/{id}.log"))).unwrap();
    let prompts: Vec<&str> = (log.lines())
        .filter_map(|line| line.strip_prefix("prompt: "))
        .collect();
    assert_eq!(prompts, [r#"["Notes from Ainkrad: use pnpm here.","Go"]"#]);
    // Core is sent what the person wrote, and nothing of the brief.
    let said: Vec<&str> = (first.iter().chain(&second))
        .filter_map(|row| match &row.update {
            Update::User { text, .. } => Some(text.as_str()),
            _ => None,
        })
        .collect();
    assert_eq!(said, ["Go", "And more"]);
    let rows = serde_json::to_string(&(first, second)).unwrap();
    assert!(!rows.contains("Notes from Ainkrad"));
}

#[tokio::test]
async fn the_notes_tools_are_offered_only_when_the_owner_allows_them() {
    let mut machine = machine(4);
    let dir = machine._dir.path().to_owned();
    ainkrad_runner::state::State::at(&dir)
        .save_credentials(&ainkrad_runner::state::Credentials {
            core_url: "http://127.0.0.1:7420".into(),
            device_id: ainkrad_protocol::ids::DeviceId::generate(),
            token: "ak_run_machine_secret".into(),
            fingerprint: None,
        })
        .unwrap();
    let mut told = Vec::new();
    let mut ids = Vec::new();
    for notes in [true, false] {
        let (id, mut frame) = start("codex", "Go");
        if let Down::SessionStart(start) = &mut frame {
            start.notes = notes;
        }
        machine.sessions.handle(frame);
        machine.turn_of(&id).await;
        let log = std::fs::read_to_string(dir.join(format!("logs/{id}.log"))).unwrap();
        assert!(
            !log.contains("ak_run_machine_secret"),
            "the token is in the agent's log"
        );
        let line = log.lines().find_map(|l| l.strip_prefix("mcpServers: "));
        told.push(line.map_or(serde_json::json!([]), |l| serde_json::from_str(l).unwrap()));
        ids.push(id);
    }
    let exe = std::env::current_exe().unwrap();
    let id = &ids[0];
    let file = dir.join(format!("mcp/{id}.token"));
    assert_eq!(
        told[0],
        serde_json::json!([{
            "name": "lore", "command": exe, "args": ["mcp"],
            "env": [
                "AINKRAD_MCP_CORE_URL=http://127.0.0.1:7420",
                format!("AINKRAD_MCP_TOKEN_FILE={}", file.display()),
                format!("AINKRAD_MCP_SESSION={id}"),
            ],
        }])
    );
    assert_eq!(told[1], serde_json::json!([]), "off: no notes tools");

    // The token is in a file only the machine's user reads, while the agent runs.
    use std::os::unix::fs::PermissionsExt;
    let mode = std::fs::metadata(&file).unwrap().permissions().mode() & 0o777;
    assert_eq!(mode, 0o600);
    assert_eq!(
        std::fs::read_to_string(&file).unwrap(),
        "ak_run_machine_secret"
    );
    machine.sessions.handle(Down::SessionEnd {
        session_id: id.clone(),
    });
    for _ in 0..100 {
        if !file.exists() {
            return;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    panic!("the token file outlived its session");
}

/// `machine clean` tells an ended session by its missing `sessions/<id>`: one still opening its
/// agent already has it.
#[tokio::test]
async fn a_session_isnt_ended_from_its_start_until_core_ends_it() {
    let mut m = machine(1);
    let (id, down) = start("claude", "hello");
    let folder = m._dir.path().join("sessions").join(id.as_str());
    m.sessions.handle(down);
    assert!(folder.is_dir());
    m.sessions.handle(Down::SessionEnd { session_id: id });
    assert!(!folder.exists());
}

/// GitHub is Core's: a session's token sits in its own folder only while it runs, never a
/// machine-wide one.
#[tokio::test]
async fn a_sessions_github_token_is_its_own_and_goes_with_it() {
    let mut machine = machine(2);
    let (id, mut frame) = start("codex", "hello");
    if let Down::SessionStart(start) = &mut frame {
        start.github = Some(ainkrad_protocol::link::GitHub {
            token: "gho_core_token_0123456789".into(),
            ..Default::default()
        });
    }
    machine.sessions.handle(frame);
    machine.turn().await;
    let dir = machine._dir.path();
    let token = dir.join("github").join(id.as_str()).join("token");
    assert_eq!(
        std::fs::read_to_string(&token).unwrap(),
        "gho_core_token_0123456789"
    );
    assert!(
        !dir.join("logins/github").exists(),
        "no machine-wide GitHub login"
    );

    machine.sessions.handle(Down::SessionEnd { session_id: id });
    for _ in 0..100 {
        if !token.exists() {
            return;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("the GitHub token outlived its session");
}

/// Logins of older versions, kept per agent and a machine-wide GitHub one, go when the machine
/// starts; a login being captured stays.
#[tokio::test]
async fn logins_of_older_versions_go_at_start() {
    let dir = tempfile::tempdir().unwrap();
    let logins = dir.path().join("logins");
    for old in ["github", "claude", ".capture-codex"] {
        std::fs::create_dir_all(logins.join(old)).unwrap();
        std::fs::write(logins.join(old).join("token"), "old").unwrap();
    }
    let config = Config {
        max_sessions: 1,
        agents: BTreeMap::new(),
    };
    let (up, _from_machine) = mpsc::channel(8);
    let _sessions = Sessions::new(dir.path(), config, "ak_run_machine_secret", up);
    assert!(!logins.join("github").exists() && !logins.join("claude").exists());
    assert!(logins.join(".capture-codex").exists());
}
