//! Terminals against the scripted shell (`tests/support/fake_shell.rs`): every step waits for
//! the frame that proves it, never for time.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use ainkrad_protocol::api::EndReason;
use ainkrad_protocol::ids::{SessionId, TerminalId};
use ainkrad_protocol::link::term::{Attach, Folder, MAX_PER_MACHINE, Resize, Signal};
use ainkrad_protocol::link::{Down, Up};

#[path = "support/machine.rs"]
mod machine;
use machine::Machine;

#[tokio::test]
async fn a_terminal_runs_a_shell_resizes_and_exits() {
    let mut machine = Machine::new();
    let session = SessionId::generate();
    let folder = machine.dir().join("work").join(session.as_str());
    std::fs::create_dir_all(&folder).unwrap();
    let term = machine.open(Folder::Session {
        id: session,
        repo: None,
    });
    machine.until_output(&term, "$ ").await;
    assert_eq!(machine.terminals.marks()[0].id, term);

    machine.type_line(&term, "say hello");
    machine.until_output(&term, "said:hello").await;
    machine.type_line(&term, "pwd");
    let folder = folder.canonicalize().unwrap();
    machine
        .until_output(&term, &format!("pwd:{}", folder.display()))
        .await;

    machine.type_line(&term, "size");
    machine.until_output(&term, "size:80x24").await;
    machine.terminals.handle(Down::TermResize(Resize {
        term_id: term.clone(),
        cols: 100,
        rows: 30,
    }));
    machine.type_line(&term, "size");
    machine.until_output(&term, "size:100x30").await;
    assert_eq!(machine.terminals.marks()[0].cols, 100);

    // Only the allow-listed environment: cargo's own variables stay out.
    machine.type_line(&term, "env CARGO_MANIFEST_DIR");
    machine
        .until_output(&term, "env:CARGO_MANIFEST_DIR unset")
        .await;
    machine.type_line(&term, "env TERM");
    machine.until_output(&term, "env:TERM=xterm-256color").await;

    machine.type_line(&term, "exit 3");
    let exit = machine.until_exit(&term).await;
    assert_eq!(
        (exit.reason, exit.code, exit.signal),
        (EndReason::Exited, Some(3), None)
    );
    assert!(machine.terminals.marks().is_empty());
}

#[tokio::test]
async fn an_attach_replays_from_its_offset_or_the_whole_ring() {
    let mut machine = Machine::new();
    let term = machine.open(Folder::Home);
    machine.type_line(&term, "say one");
    machine.until_output(&term, "said:one\r\n$ ").await;
    let head = machine.seen[&term].len() as u64;

    for (viewer, after, offset, holds_one) in [
        (1, None, 0, true),
        (2, Some(head), head, false),
        (3, Some(head + 1000), 0, true),
    ] {
        machine.terminals.handle(Down::TermAttach(Attach {
            term_id: term.clone(),
            viewer,
            after,
        }));
        let replay = loop {
            if let Up::TermReplay(replay) = machine.next().await {
                break replay;
            }
        };
        assert_eq!((replay.viewer, replay.offset), (viewer, offset));
        assert_eq!(
            String::from_utf8_lossy(&replay.data).contains("said:one"),
            holds_one
        );
        assert_eq!(
            replay.offset + replay.data.len() as u64,
            head,
            "up to what was sent"
        );
    }
    machine.terminals.end_all();
    machine.until_exit(&term).await;
}

#[tokio::test]
async fn a_flood_arrives_whole_in_frames_of_32_kib_at_most() {
    let mut machine = Machine::new();
    let term = machine.open(Folder::Home);
    machine.type_line(&term, "flood 200000");
    machine.until_output(&term, "flooded").await;
    let xs = machine.seen[&term].iter().filter(|&&b| b == b'x').count();
    assert_eq!(xs, 200_000);
    machine.terminals.handle(Down::TermClose {
        term_id: term.clone(),
    });
    // End hangs the shell up first.
    let exit = machine.until_exit(&term).await;
    assert_eq!(exit.signal.as_deref(), Some("HUP"));
}

#[tokio::test]
async fn signals_reach_the_running_command() {
    let mut machine = Machine::new();
    let term = machine.open(Folder::Home);
    machine.type_line(&term, "hang");
    machine.until_output(&term, "hang\r\n").await;
    machine.terminals.handle(Down::TermSignal {
        term_id: term.clone(),
        signal: Signal::Int,
    });
    let exit = machine.until_exit(&term).await;
    assert_eq!((exit.code, exit.signal.as_deref()), (None, Some("INT")));
}

#[tokio::test]
async fn stopping_the_machine_kills_every_terminal() {
    let mut machine = Machine::new();
    let first = machine.open(Folder::Home);
    let second = machine.open(Folder::Home);
    machine.until_output(&first, "$ ").await;
    machine.until_output(&second, "$ ").await;
    machine.type_line(&second, "hang");
    machine.until_output(&second, "hang\r\n").await;
    machine.terminals.end_all();
    for term in [first, second] {
        assert_eq!(
            machine.until_exit(&term).await.signal.as_deref(),
            Some("HUP")
        );
    }
    assert!(machine.terminals.marks().is_empty());
}

#[tokio::test]
async fn a_folder_that_isnt_there_fails_to_open_and_the_cap_holds() {
    let mut machine = Machine::new();
    let term = machine.open(Folder::Session {
        id: SessionId::generate(),
        repo: None,
    });
    let exit = machine.until_exit(&term).await;
    assert_eq!(exit.reason, EndReason::Failed);
    assert!(exit.error.unwrap().contains("no folder"));

    let sneaky = machine.open(Folder::Session {
        id: SessionId::generate(),
        repo: Some("../..".into()),
    });
    assert_eq!(machine.until_exit(&sneaky).await.reason, EndReason::Failed);

    let open: Vec<TerminalId> = (0..MAX_PER_MACHINE)
        .map(|_| machine.open(Folder::Home))
        .collect();
    for term in &open {
        machine.until_output(term, "$ ").await;
    }
    let over = machine.open(Folder::Home);
    let exit = machine.until_exit(&over).await;
    assert!(exit.error.unwrap().contains("end one first"));
    machine.terminals.end_all();
    for term in &open {
        machine.until_exit(term).await;
    }
}

/// A terminal's row shows what its processes use: memory from the first look, CPU from the second.
#[tokio::test]
async fn a_busy_terminal_says_its_cpu_and_memory() {
    let mut machine = Machine::new();
    let usage = machine.terminals.clone();
    tokio::spawn(async move { usage.report_usage().await });
    let term = machine.open(Folder::Home);
    machine.until_output(&term, "$ ").await;
    machine.type_line(&term, "spin");
    let busy = |m: &Machine| {
        m.usage
            .get(&term)
            .is_some_and(|u| u.0 >= Some(50) && u.1.is_some())
    };
    while !busy(&machine) {
        machine.next().await;
    }
}

#[tokio::test]
async fn the_title_and_the_last_line_reach_core_before_the_exit() {
    let mut machine = Machine::new();
    let term = machine.open(Folder::Home);
    machine.type_line(&term, "title vim notes.md");
    while machine.lines.get(&term).and_then(|l| l.1.as_deref()) != Some("vim notes.md") {
        machine.next().await;
    }
    machine.type_line(&term, "fail about to fail");
    let exit = machine.until_exit(&term).await;
    assert_eq!(exit.code, Some(1));
    assert_eq!(
        machine.lines[&term].0.as_deref(),
        Some("about to fail"),
        "said before term.exit"
    );
}

#[tokio::test]
async fn a_program_runs_at_home_with_its_files_private_and_says_when_it_logs_in() {
    use ainkrad_protocol::link::term::{Exec, ExecFile};
    use std::os::unix::fs::PermissionsExt;

    let mut machine = Machine::new();
    let exec = Exec {
        program: "ssh".into(),
        args: vec![
            "-i".into(),
            "{files}/key".into(),
            "--".into(),
            "web; rm -rf ~".into(),
        ],
        files: vec![ExecFile {
            name: "key".into(),
            content: "PRIVATE".into(),
        }],
        askpass: false,
    };
    let term = machine.open_with(Folder::Home, Some(exec));
    let folder = machine.dir().join("term-files").join(term.as_str());
    machine.type_line(&term, "args");
    // One argument each, as sent (no shell splits or runs them), the key by its absolute path.
    machine
        .until_output(
            &term,
            &format!("args:-i {}/key -- web; rm -rf ~", folder.display()),
        )
        .await;
    assert_eq!(
        machine.opened[&term],
        std::env::var("HOME").unwrap(),
        "it runs, and says it runs, at home"
    );
    let key = folder.join("key");
    assert_eq!(std::fs::read_to_string(&key).unwrap(), "PRIVATE");
    assert_eq!(
        std::fs::metadata(&key).unwrap().permissions().mode() & 0o777,
        0o600
    );

    // At a prompt the terminal is line by line; the session starting makes it raw.
    assert!(machine.connected.is_empty(), "not while it prompts");
    machine.type_line(&term, "raw");
    while machine.connected.is_empty() {
        machine.next().await;
    }
    assert_eq!(machine.connected, std::slice::from_ref(&term));

    machine.type_line(&term, "exit 0");
    machine.until_exit(&term).await;
    // The terminal leaves the map just after its exit frame: wait for that, boundedly.
    for _ in 0..100 {
        if !folder.exists() {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    assert!(!folder.exists(), "its files went with it");

    let refused = machine.open_with(
        Folder::Home,
        Some(Exec {
            program: "bash".into(),
            args: vec![],
            files: vec![],
            askpass: false,
        }),
    );
    let exit = machine.until_exit(&refused).await;
    assert_eq!(exit.reason, EndReason::Failed);
    assert!(exit.error.unwrap().contains("doesn't run `bash`"));
}

#[tokio::test]
async fn a_stored_password_reaches_ssh_only_through_the_machines_askpass() {
    use ainkrad_protocol::link::term::{Exec, ExecFile};

    let mut machine = Machine::new();
    let plain = machine.open_with(
        Folder::Home,
        Some(Exec {
            program: "ssh".into(),
            args: vec![],
            files: vec![],
            askpass: false,
        }),
    );
    machine.type_line(&plain, "env SSH_ASKPASS");
    machine.until_output(&plain, "env:SSH_ASKPASS unset").await;

    let term = machine.open_with(
        Folder::Home,
        Some(Exec {
            program: "ssh".into(),
            args: vec![],
            files: vec![ExecFile {
                name: "password".into(),
                content: "hunter2".into(),
            }],
            askpass: true,
        }),
    );
    let folder = machine.dir().join("term-files").join(term.as_str());
    machine.type_line(&term, "env SSH_ASKPASS");
    machine
        .until_output(
            &term,
            &format!("env:SSH_ASKPASS={}/askpass", folder.display()),
        )
        .await;
    machine.type_line(&term, "env SSH_ASKPASS_REQUIRE");
    machine
        .until_output(&term, "env:SSH_ASKPASS_REQUIRE=force")
        .await;

    // ssh's real prompts, through the helper on this terminal. A host key's question, even for
    // a host named password.…, is asked in the terminal and the password stays.
    machine.type_line(
        &term,
        "askpass The authenticity of host 'password.example.com (10.0.0.1)' can't be established. Are you sure you want to continue connecting (yes/no/[fingerprint])? ",
    );
    // Typed lines are echoed, so the helper's own prompt is the second one on screen.
    machine
        .until_seen_twice(&term, "(yes/no/[fingerprint])? ")
        .await;
    machine.type_line(&term, "yes");
    machine.until_output(&term, "askpass:[yes]").await;
    assert!(
        folder.join("password").exists(),
        "a host key's question never gets it"
    );
    // The password prompt gets it once…
    machine.type_line(&term, "askpass deploy@password.example.com's password: ");
    machine.until_output(&term, "askpass:[hunter2]").await;
    assert!(!folder.join("password").exists(), "read once, then gone");
    // …and a second try (keyboard-interactive, as newer ssh words it) is typed, unseen.
    machine.type_line(&term, "askpass (deploy@web) Password: ");
    machine
        .until_seen_twice(&term, "(deploy@web) Password: ")
        .await;
    machine.type_line(&term, "typed-again");
    machine.until_output(&term, "askpass:[typed-again]").await;
    let seen = String::from_utf8_lossy(&machine.seen[&term]).into_owned();
    assert_eq!(seen.matches("typed-again").count(), 1, "not echoed: {seen}");

    machine.terminals.end_all();
    machine.until_exit(&term).await;
    for _ in 0..100 {
        if !folder.exists() {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    assert!(!folder.exists(), "the helper goes with the terminal");
    machine.until_exit(&plain).await;
}
