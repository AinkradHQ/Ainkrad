//! Terminals: one login shell per terminal, on its own pseudo-terminal, inside this process.
//! Each shell leads its own session and process group, sees only an allow-listed environment,
//! and is killed when the machine stops ([`Terminals::end_all`]); nothing outlives the runner.
//!
//! Per terminal: a reader thread fills a 1 MB ring ([`ring`]), a writer thread types the input,
//! a waiter thread reaps the shell, and one task ([`pump`]) puts its frames on the link. No
//! output is written anywhere else: not to disk, not to the log.

use std::collections::HashMap;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex, PoisonError, mpsc as sync_mpsc};

use ainkrad_protocol::api::EndReason;
use ainkrad_protocol::ids::{ProjectId, SessionId, TerminalId};
use ainkrad_protocol::link::term::{Exit, Folder, MAX_PER_MACHINE, Mark, Open, Signal};
use ainkrad_protocol::link::{Down, Up};
use portable_pty::{CommandBuilder, MasterPty, PtySize, native_pty_system};
use rustix::process::{Pid, WaitOptions, kill_process_group, waitpid};
use tokio::sync::mpsc;

use crate::workspace::Workspace;

mod pump;
mod ring;

use pump::{Cmd, Shared};

/// Variables a shell inherits from the machine; everything else (tokens included) stays out.
const ALLOWED_ENV: &[&str] = &[
    "HOME",
    "USER",
    "LOGNAME",
    "PATH",
    "LANG",
    "TMPDIR",
    "TZ",
    "SSH_AUTH_SOCK",
];
/// Variable prefixes a shell inherits.
const ALLOWED_PREFIXES: &[&str] = &["LC_", "XDG_"];

/// Every terminal this machine runs.
#[derive(Clone)]
pub struct Terminals {
    inner: Arc<Inner>,
}

struct Inner {
    open: Mutex<HashMap<TerminalId, Slot>>,
    up: mpsc::Sender<Up>,
    /// The machine's state folder, for the worktrees.
    dir: PathBuf,
    shell: PathBuf,
}

enum Slot {
    /// Its folder is being made (a project's checkout may clone): frames for it wait here.
    Opening(Vec<Down>),
    Open(Term),
}

/// The most frames kept for a terminal still opening; later ones are dropped.
const WAITING_FRAMES: usize = 1024;

struct Term {
    master: Box<dyn MasterPty + Send>,
    input: sync_mpsc::Sender<Vec<u8>>,
    cmds: mpsc::UnboundedSender<Cmd>,
    /// The shell's pid: its session and process group too.
    pid: Pid,
    size: (u16, u16),
}

impl Terminals {
    /// No terminals yet. `shell` runs as `shell -l`; frames go to `up`.
    pub fn new(dir: &Path, shell: PathBuf, up: mpsc::Sender<Up>) -> Self {
        Self {
            inner: Arc::new(Inner {
                open: Mutex::new(HashMap::new()),
                up,
                dir: dir.to_owned(),
                shell,
            }),
        }
    }

    /// The machine user's shell: `$SHELL`, else `/bin/sh`.
    pub fn login_shell() -> PathBuf {
        std::env::var_os("SHELL").map_or_else(|| "/bin/sh".into(), PathBuf::from)
    }

    /// The terminals running now, for `hello`.
    pub fn marks(&self) -> Vec<Mark> {
        let open = self.inner.lock();
        let mut marks: Vec<Mark> = open
            .iter()
            .filter_map(|(id, slot)| match slot {
                Slot::Open(term) => Some(Mark {
                    id: id.clone(),
                    cols: term.size.0,
                    rows: term.size.1,
                }),
                Slot::Opening(_) => None,
            })
            .collect();
        marks.sort_by(|a, b| a.id.cmp(&b.id));
        marks
    }

    /// Acts on a `term.*` frame from Core. Never blocks: opening runs on its own task.
    pub fn handle(&self, frame: Down) {
        let Down::TermOpen(open) = frame else {
            let Some(term_id) = target(&frame) else {
                return;
            };
            match self.inner.lock().get_mut(term_id) {
                Some(Slot::Open(term)) => term.apply(frame),
                Some(Slot::Opening(waiting)) if waiting.len() < WAITING_FRAMES => {
                    waiting.push(frame)
                }
                _ => {}
            }
            return;
        };
        {
            let mut terms = self.inner.lock();
            if terms.contains_key(&open.term_id) {
                return;
            }
            terms.insert(open.term_id.clone(), Slot::Opening(Vec::new()));
        }
        let inner = Arc::clone(&self.inner);
        tokio::spawn(async move { inner.open(open).await });
    }

    /// Kills every terminal's processes; the machine is stopping.
    pub fn end_all(&self) {
        for slot in self.inner.lock().values() {
            if let Slot::Open(term) = slot {
                term.kill();
            }
        }
    }
}

/// The terminal a frame is for.
fn target(frame: &Down) -> Option<&TerminalId> {
    match frame {
        Down::TermInput(input) => Some(&input.term_id),
        Down::TermResize(resize) => Some(&resize.term_id),
        Down::TermSignal { term_id, .. } | Down::TermClose { term_id } => Some(term_id),
        Down::TermAttach(attach) => Some(&attach.term_id),
        _ => None,
    }
}

impl Term {
    fn apply(&mut self, frame: Down) {
        match frame {
            Down::TermInput(input) => {
                let _ = self.input.send(input.data);
            }
            Down::TermResize(resize) => {
                let (cols, rows) = (resize.cols.max(1), resize.rows.max(1));
                if self.master.resize(size(cols, rows)).is_ok() {
                    self.size = (cols, rows);
                }
            }
            Down::TermSignal { signal, .. } => {
                // The running command, or the shell when nothing runs.
                let group = (self.master.process_group_leader())
                    .and_then(Pid::from_raw)
                    .unwrap_or(self.pid);
                let _ = kill_process_group(group, signal_of(signal));
            }
            Down::TermClose { .. } => self.kill(),
            Down::TermAttach(attach) => {
                let _ = self.cmds.send(Cmd::Attach {
                    viewer: attach.viewer,
                    after: attach.after,
                });
            }
            _ => {}
        }
    }

    /// Kills the running command's group and the shell's.
    fn kill(&self) {
        if let Some(group) = self.master.process_group_leader().and_then(Pid::from_raw) {
            let _ = kill_process_group(group, rustix::process::Signal::KILL);
        }
        let _ = kill_process_group(self.pid, rustix::process::Signal::KILL);
    }
}

impl Inner {
    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<TerminalId, Slot>> {
        self.open.lock().unwrap_or_else(PoisonError::into_inner)
    }

    async fn open(self: Arc<Self>, open: Open) {
        let (dir, folder) = (self.dir.clone(), open.folder.clone());
        let folder = tokio::task::spawn_blocking(move || resolve(&dir, &folder))
            .await
            .unwrap_or_else(|e| Err(e.to_string()));
        let started = folder.and_then(|cwd| self.spawn(&open, &cwd));
        if let Err(error) = started {
            self.lock().remove(&open.term_id);
            tracing::warn!(terminal = %open.term_id, %error, "couldn't open a terminal");
            let exit = Exit {
                term_id: open.term_id,
                reason: EndReason::Failed,
                code: None,
                signal: None,
                error: Some(error),
            };
            let _ = self.up.send(Up::TermExit(exit)).await;
        }
    }

    /// Starts the shell and its threads, and registers the terminal.
    fn spawn(self: &Arc<Self>, open: &Open, cwd: &Path) -> Result<(), String> {
        let mut terms = self.lock();
        if !matches!(terms.get(&open.term_id), Some(Slot::Opening(_))) {
            return Ok(());
        }
        if terms
            .values()
            .filter(|slot| matches!(slot, Slot::Open(_)))
            .count()
            >= MAX_PER_MACHINE
        {
            return Err(format!(
                "This machine runs {MAX_PER_MACHINE} terminals already: end one first."
            ));
        }
        let (cols, rows) = (open.cols.max(1), open.rows.max(1));
        let pty = native_pty_system()
            .openpty(size(cols, rows))
            .map_err(pty_error)?;
        let child = pty
            .slave
            .spawn_command(self.command(cwd))
            .map_err(|e| format!("The shell {} didn't start: {e}", self.shell.display()))?;
        drop(pty.slave);
        let pid = (child.process_id())
            .and_then(|pid| i32::try_from(pid).ok())
            .and_then(Pid::from_raw)
            .ok_or("The shell has no process id.")?;
        let mut reader = pty.master.try_clone_reader().map_err(pty_error)?;
        let mut writer = pty.master.take_writer().map_err(pty_error)?;

        let shared = Arc::new(Shared::new());
        let (cmds, cmds_rx) = mpsc::unbounded_channel();
        let (input, input_rx) = sync_mpsc::channel::<Vec<u8>>();
        let read = Arc::clone(&shared);
        std::thread::spawn(move || {
            let mut chunk = vec![0; 32 * 1024];
            // Linux says EIO once the last process holding the terminal closed it.
            while let Ok(n @ 1..) = reader.read(&mut chunk) {
                read.ring().push(&chunk[..n]);
                read.wake.notify_one();
            }
            read.eof.store(true, Ordering::SeqCst);
            read.wake.notify_one();
        });
        // ponytail: unbounded, since Core caps input at 256 KiB/s; bound it if a stuck shell matters.
        std::thread::spawn(move || {
            while let Ok(data) = input_rx.recv() {
                if writer
                    .write_all(&data)
                    .and_then(|()| writer.flush())
                    .is_err()
                {
                    break;
                }
            }
        });
        let reaped = cmds.clone();
        let term_id = open.term_id.clone();
        std::thread::spawn(move || {
            // The pty crate's own wait can't tell a signal apart; waitpid can.
            drop(child);
            let _ = reaped.send(Cmd::Exited(reap(term_id, pid)));
        });
        let me = Arc::clone(self);
        let term_id = open.term_id.clone();
        tokio::spawn(async move {
            pump::pump(term_id.clone(), shared, cmds_rx, me.up.clone()).await;
            me.lock().remove(&term_id);
        });
        let mut term = Term {
            master: pty.master,
            input,
            cmds,
            pid,
            size: (cols, rows),
        };
        let slot = terms
            .get_mut(&open.term_id)
            .ok_or("The terminal went away.")?;
        if let Slot::Opening(waiting) = slot {
            for frame in std::mem::take(waiting) {
                term.apply(frame);
            }
        }
        *slot = Slot::Open(term);
        Ok(())
    }

    /// `shell -l` in `cwd`, with the allow-listed environment.
    fn command(&self, cwd: &Path) -> CommandBuilder {
        let mut command = CommandBuilder::new(&self.shell);
        command.arg("-l");
        command.cwd(cwd);
        command.env_clear();
        for (key, value) in std::env::vars_os() {
            let name = key.to_string_lossy();
            if ALLOWED_ENV.contains(&name.as_ref())
                || ALLOWED_PREFIXES.iter().any(|p| name.starts_with(p))
            {
                command.env(&key, value);
            }
        }
        command.env("SHELL", &self.shell);
        command.env("TERM", "xterm-256color");
        command.env("COLORTERM", "truecolor");
        command
    }
}

/// Where a terminal starts. Names from Core become path parts, so each is checked first.
fn resolve(dir: &Path, folder: &Folder) -> Result<PathBuf, String> {
    let workspace = Workspace::at(dir);
    match folder {
        Folder::Home => std::env::var_os("HOME")
            .map(PathBuf::from)
            .ok_or_else(|| "This machine has no home folder (HOME isn't set).".into()),
        Folder::Session { id, repo } => {
            let id = SessionId::parse(id.as_str()).ok_or("That isn't an AI Session id.")?;
            let mut path = workspace.worktree(id.as_str());
            if let Some(repo) = repo {
                path.push(plain_name(repo)?);
            }
            if path.is_dir() {
                Ok(path)
            } else {
                Err("This AI Session has no folder on this machine.".into())
            }
        }
        Folder::Project {
            id,
            repo,
            url,
            base,
        } => {
            let id = ProjectId::parse(id.as_str()).ok_or("That isn't a project id.")?;
            let key = format!("terminals/{id}/{}", plain_name(repo)?);
            workspace
                .prepare(&key, Some(url), None, base)
                .map_err(|e| e.to_string())
        }
    }
}

/// A repo name as one folder name.
fn plain_name(name: &str) -> Result<&str, String> {
    let ok = !name.is_empty()
        && name != "."
        && name != ".."
        && name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "-_.".contains(c));
    ok.then_some(name)
        .ok_or_else(|| format!("`{name}` can't name a repo's folder."))
}

fn pty_error(error: impl std::fmt::Display) -> String {
    format!("Couldn't open a terminal: {error}")
}

fn size(cols: u16, rows: u16) -> PtySize {
    PtySize {
        rows,
        cols,
        pixel_width: 0,
        pixel_height: 0,
    }
}

fn signal_of(signal: Signal) -> rustix::process::Signal {
    use rustix::process::Signal as S;
    match signal {
        Signal::Int => S::INT,
        Signal::Tstp => S::TSTP,
        Signal::Cont => S::CONT,
        Signal::Kill => S::KILL,
    }
}

/// Waits for the shell and says how it ended.
fn reap(term_id: TerminalId, pid: Pid) -> Exit {
    let status = loop {
        match waitpid(Some(pid), WaitOptions::empty()) {
            Err(rustix::io::Errno::INTR) => {}
            Ok(Some((_, status))) => break Some(status),
            _ => break None,
        }
    };
    Exit {
        term_id,
        reason: EndReason::Exited,
        code: status.and_then(|s| s.exit_status()),
        signal: status.and_then(|s| s.terminating_signal()).map(signal_name),
        error: None,
    }
}

/// `KILL` for 9, and so on; `SIG<n>` for the rest.
fn signal_name(number: i32) -> String {
    use rustix::process::Signal as S;
    let named = [
        (S::HUP, "HUP"),
        (S::INT, "INT"),
        (S::QUIT, "QUIT"),
        (S::ABORT, "ABRT"),
        (S::KILL, "KILL"),
        (S::SEGV, "SEGV"),
        (S::PIPE, "PIPE"),
        (S::TERM, "TERM"),
    ];
    named
        .iter()
        .find(|(s, _)| s.as_raw() == number)
        .map_or_else(|| format!("SIG{number}"), |(_, name)| (*name).to_owned())
}
