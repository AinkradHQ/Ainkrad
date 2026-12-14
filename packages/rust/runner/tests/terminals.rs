//! Terminals against the scripted shell (`tests/support/fake_shell.rs`): every step waits for
//! the frame that proves it, never for time.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::path::Path;
use std::time::Duration;

use ainkrad_protocol::api::EndReason;
use ainkrad_protocol::ids::{SessionId, TerminalId};
use ainkrad_protocol::link::term::{
    Attach, Exit, FLUSH_AT, Folder, Input, MAX_PER_MACHINE, Open, Resize, Signal,
};
use ainkrad_protocol::link::{Down, Up};
use ainkrad_runner::terminal::Terminals;
use tokio::sync::mpsc;
use tokio::time::timeout;

struct Machine {
    terminals: Terminals,
    up: mpsc::Receiver<Up>,
    /// Every output byte seen per terminal, checked to arrive in order.
    seen: std::collections::HashMap<TerminalId, Vec<u8>>,
    exits: std::collections::HashMap<TerminalId, Exit>,
    /// The last `term.line` text and title per terminal.
    lines: std::collections::HashMap<TerminalId, (Option<String>, Option<String>)>,
    _dir: tempfile::TempDir,
}

impl Machine {
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let (to_core, up) = mpsc::channel(64);
        let shell = env!("CARGO_BIN_EXE_fake-shell").into();
        Self {
            terminals: Terminals::new(dir.path(), shell, to_core),
            up,
            seen: Default::default(),
            exits: Default::default(),
            lines: Default::default(),
            _dir: dir,
        }
    }

    fn dir(&self) -> &Path {
        self._dir.path()
    }

    fn open(&self, folder: Folder) -> TerminalId {
        let term_id = TerminalId::generate();
        self.terminals.handle(Down::TermOpen(Open {
            term_id: term_id.clone(),
            folder,
            cols: 80,
            rows: 24,
        }));
        term_id
    }

    fn type_line(&self, term_id: &TerminalId, line: &str) {
        self.terminals.handle(Down::TermInput(Input {
            term_id: term_id.clone(),
            data: format!("{line}\n").into_bytes(),
        }));
    }

    async fn next(&mut self) -> Up {
        let frame = timeout(Duration::from_secs(10), self.up.recv())
            .await
            .expect("a frame within 10 s")
            .expect("the channel is open");
        if let Up::TermOutput(output) = &frame {
            let seen = self.seen.entry(output.term_id.clone()).or_default();
            assert_eq!(
                output.offset,
                seen.len() as u64,
                "output arrives in order, no gaps"
            );
            assert!(output.data.len() <= FLUSH_AT, "no frame above FLUSH_AT");
            seen.extend_from_slice(&output.data);
        }
        if let Up::TermLine(line) = &frame {
            let seen = self.lines.entry(line.term_id.clone()).or_default();
            seen.0 = line.text.clone().or(seen.0.take());
            seen.1 = line.title.clone().or(seen.1.take());
        }
        if let Up::TermExit(exit) = &frame {
            self.exits.insert(exit.term_id.clone(), exit.clone());
        }
        frame
    }

    /// Takes frames until `term_id`'s output holds `needle`.
    async fn until_output(&mut self, term_id: &TerminalId, needle: &str) {
        while !String::from_utf8_lossy(self.seen.get(term_id).map_or(&[][..], |s| s))
            .contains(needle)
        {
            self.next().await;
        }
    }

    async fn until_exit(&mut self, term_id: &TerminalId) -> Exit {
        loop {
            if let Some(exit) = self.exits.get(term_id) {
                return exit.clone();
            }
            self.next().await;
        }
    }
}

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
    let exit = machine.until_exit(&term).await;
    assert_eq!(exit.signal.as_deref(), Some("KILL"));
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
            Some("KILL")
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
