//! The terminal tests' machine: real terminals, with every frame they send to Core kept.
#![allow(clippy::unwrap_used, clippy::expect_used, dead_code)]

use std::path::Path;
use std::time::Duration;

use ainkrad_protocol::ids::TerminalId;
use ainkrad_protocol::link::term::{Exec, Exit, FLUSH_AT, Folder, Input, Open};
use ainkrad_protocol::link::{Down, Up};
use ainkrad_runner::terminal::Terminals;
use tokio::sync::mpsc;
use tokio::time::timeout;

pub struct Machine {
    pub terminals: Terminals,
    pub up: mpsc::Receiver<Up>,
    /// Every output byte seen per terminal, checked to arrive in order.
    pub seen: std::collections::HashMap<TerminalId, Vec<u8>>,
    pub exits: std::collections::HashMap<TerminalId, Exit>,
    /// The last `term.line` text and title per terminal.
    pub lines: std::collections::HashMap<TerminalId, (Option<String>, Option<String>)>,
    /// The last CPU (percent) and memory (MB) each terminal was said to use.
    pub usage: std::collections::HashMap<TerminalId, (Option<u32>, Option<u32>)>,
    /// Whether each terminal was last said to be paused.
    pub paused: std::collections::HashMap<TerminalId, bool>,
    /// The folder each terminal opened in (`term.opened`).
    pub opened: std::collections::HashMap<TerminalId, String>,
    /// The terminals whose program said it logged in (`term.connected`).
    pub connected: Vec<TerminalId>,
    _dir: tempfile::TempDir,
}

impl Machine {
    /// With the scripted shell.
    pub fn new() -> Self {
        Self::with(
            env!("CARGO_BIN_EXE_fake-shell").into(),
            Duration::from_secs(180),
        )
    }

    /// With `shell`, failing an open whose folder takes longer than `open_within`.
    pub fn with(shell: std::path::PathBuf, open_within: Duration) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let (to_core, up) = mpsc::channel(64);
        Self {
            terminals: Terminals::new(dir.path(), shell.clone(), to_core)
                .opening_within(open_within)
                .ssh_at(shell),
            up,
            seen: Default::default(),
            exits: Default::default(),
            lines: Default::default(),
            opened: Default::default(),
            connected: Default::default(),
            paused: Default::default(),
            usage: Default::default(),
            _dir: dir,
        }
    }

    pub fn dir(&self) -> &Path {
        self._dir.path()
    }

    pub fn open(&self, folder: Folder) -> TerminalId {
        self.open_with(folder, None)
    }

    /// Opens a terminal that runs `exec` (the scripted shell stands in for `ssh`).
    pub fn open_with(&self, folder: Folder, exec: Option<Exec>) -> TerminalId {
        self.open_frame(folder, exec, None)
    }

    /// Opens a terminal with Core's GitHub token for its folder's repo.
    #[allow(dead_code)]
    pub fn open_with_github(&self, folder: Folder, token: &str) -> TerminalId {
        let github = ainkrad_protocol::link::GitHub {
            token: token.into(),
            ..Default::default()
        };
        self.open_frame(folder, None, Some(github))
    }

    fn open_frame(
        &self,
        folder: Folder,
        exec: Option<Exec>,
        github: Option<ainkrad_protocol::link::GitHub>,
    ) -> TerminalId {
        let term_id = TerminalId::generate();
        self.terminals.handle(Down::TermOpen(Open {
            term_id: term_id.clone(),
            folder,
            cols: 80,
            rows: 24,
            exec,
            github,
        }));
        term_id
    }

    pub fn type_line(&self, term_id: &TerminalId, line: &str) {
        self.terminals.handle(Down::TermInput(Input {
            term_id: term_id.clone(),
            data: format!("{line}\n").into_bytes(),
        }));
    }

    pub async fn next(&mut self) -> Up {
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
            let usage = self.usage.entry(line.term_id.clone()).or_default();
            usage.0 = line.cpu.or(usage.0);
            usage.1 = line.memory_mb.or(usage.1);
        }
        if let Up::TermLine(line) = &frame
            && let Some(paused) = line.paused
        {
            self.paused.insert(line.term_id.clone(), paused);
        }
        if let Up::TermOpened(opened) = &frame {
            self.opened
                .insert(opened.term_id.clone(), opened.path.clone());
        }
        if let Up::TermConnected(connected) = &frame {
            self.connected.push(connected.term_id.clone());
        }
        if let Up::TermExit(exit) = &frame {
            self.exits.insert(exit.term_id.clone(), exit.clone());
        }
        frame
    }

    /// Takes frames until `term_id`'s output holds `needle`.
    pub async fn until_output(&mut self, term_id: &TerminalId, needle: &str) {
        while !String::from_utf8_lossy(self.seen.get(term_id).map_or(&[][..], |s| s))
            .contains(needle)
        {
            self.next().await;
        }
    }

    /// Takes frames until `needle` was printed twice (a typed line's echo, then the answer).
    pub async fn until_seen_twice(&mut self, term_id: &TerminalId, needle: &str) {
        while String::from_utf8_lossy(self.seen.get(term_id).map_or(&[][..], |s| s))
            .matches(needle)
            .count()
            < 2
        {
            self.next().await;
        }
    }

    pub async fn until_exit(&mut self, term_id: &TerminalId) -> Exit {
        loop {
            if let Some(exit) = self.exits.get(term_id) {
                return exit.clone();
            }
            self.next().await;
        }
    }
}
