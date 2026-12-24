//! Terminals: one login shell per terminal, on its own pseudo-terminal, inside this process.
//! Each shell leads its own session and process group and sees only an allow-listed
//! environment. Ending a terminal ends its whole session ([`session`]): on End, when the shell
//! exits, when the machine stops ([`Terminals::end_all`]) and when the runner unwinds (`Drop`).
//!
//! Per terminal: a reader thread fills a 1 MB ring ([`ring`]), a writer thread types the input,
//! a waiter thread reaps the shell, and one task ([`pump`]) puts its frames on the link. No
//! output is written anywhere else: not to disk, not to the log.

use std::collections::HashMap;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex, PoisonError, mpsc as sync_mpsc};
use std::time::Duration;

use ainkrad_protocol::api::EndReason;
use ainkrad_protocol::ids::TerminalId;
use ainkrad_protocol::link::term::{
    self, Connected, Exit, Folder, MAX_PER_MACHINE, Mark, Open, Opened,
};
use ainkrad_protocol::link::{Down, Up};
use portable_pty::{CommandBuilder, MasterPty, PtySize, native_pty_system};
use rustix::process::{Pid, kill_process_group};
use tokio::sync::mpsc;

mod exec;
mod folder;
pub mod local;
mod pump;
mod ring;
mod session;
mod startup;

use exec::Files;
use folder::resolve;
use pump::{Cmd, Shared};
pub(crate) use session::positive;
use session::{reap, signal_of};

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
    /// The `ssh` an `exec` runs: the one on PATH, unless a test says otherwise.
    ssh: PathBuf,
    /// Making its folder (a project's clone) may take this long.
    open_within: Duration,
}

/// How long a terminal's folder may take to make, a project's clone included.
const OPEN_WITHIN: Duration = Duration::from_secs(180);

enum Slot {
    /// Its folder is being made (a project's checkout may clone): frames for it wait here.
    Opening {
        size: (u16, u16),
        waiting: Vec<Down>,
    },
    Open(Term),
}

/// How often a program's terminal is looked at for its login (see [`Inner::watch_login`]).
const LOGIN_EVERY: Duration = Duration::from_millis(250);

/// The most frames kept for a terminal still opening; later ones are dropped.
const WAITING_FRAMES: usize = 1024;

struct Term {
    master: Box<dyn MasterPty + Send>,
    input: sync_mpsc::Sender<Vec<u8>>,
    /// Its ring and the local viewers' feed.
    shared: Arc<Shared>,
    cmds: mpsc::UnboundedSender<Cmd>,
    /// The shell's pid: its session and process group too.
    pid: Pid,
    size: (u16, u16),
    /// The private folder of a terminal that runs a program; dropped after `Drop` kills it.
    _files: Option<Files>,
    /// A project terminal's GitHub login from Core; goes with it.
    _github: Option<crate::github::Held>,
}

impl Terminals {
    /// No terminals yet. `shell` runs as `shell -l`; frames go to `up`. Removes the files any
    /// earlier run left in `dir`.
    pub fn new(dir: &Path, shell: PathBuf, up: mpsc::Sender<Up>) -> Self {
        exec::sweep(dir);
        Self {
            inner: Arc::new(Inner {
                open: Mutex::new(HashMap::new()),
                up,
                dir: dir.to_owned(),
                shell,
                ssh: "ssh".into(),
                open_within: OPEN_WITHIN,
            }),
        }
    }

    /// Fails an open whose folder isn't made within `within` (180 s otherwise).
    #[must_use]
    pub fn opening_within(mut self, within: Duration) -> Self {
        if let Some(inner) = Arc::get_mut(&mut self.inner) {
            inner.open_within = within;
        }
        self
    }

    /// Runs `ssh` from `path` instead of the one on PATH.
    #[must_use]
    pub fn ssh_at(mut self, path: PathBuf) -> Self {
        if let Some(inner) = Arc::get_mut(&mut self.inner) {
            inner.ssh = path;
        }
        self
    }

    /// The machine user's shell: `$SHELL`, else `/bin/sh`.
    pub fn login_shell() -> PathBuf {
        std::env::var_os("SHELL").map_or_else(|| "/bin/sh".into(), PathBuf::from)
    }

    /// The terminals running or opening now, for `hello`.
    pub fn marks(&self) -> Vec<Mark> {
        let open = self.inner.lock();
        let mut marks: Vec<Mark> = open
            .iter()
            .map(|(id, slot)| {
                let (cols, rows) = match slot {
                    Slot::Open(term) => term.size,
                    Slot::Opening { size, .. } => *size,
                };
                Mark {
                    id: id.clone(),
                    cols,
                    rows,
                }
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
                Some(Slot::Opening { waiting, .. }) if waiting.len() < WAITING_FRAMES => {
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
            let opening = Slot::Opening {
                size: (open.cols.max(1), open.rows.max(1)),
                waiting: Vec::new(),
            };
            terms.insert(open.term_id.clone(), opening);
        }
        let inner = Arc::clone(&self.inner);
        tokio::spawn(async move { inner.open(open).await });
    }

    /// An open terminal's output and its input, for a viewer on this computer.
    pub(crate) fn local(&self, id: &str) -> Option<(Arc<Shared>, sync_mpsc::Sender<Vec<u8>>)> {
        match self
            .inner
            .lock()
            .iter()
            .find(|(term_id, _)| term_id.as_str() == id)
        {
            Some((_, Slot::Open(term))) => Some((Arc::clone(&term.shared), term.input.clone())),
            _ => None,
        }
    }

    /// Ends every terminal's session; the machine is stopping. Blocks for the hangup's grace.
    pub fn end_all(&self) {
        let shells: Vec<Pid> = (self.inner.lock().values())
            .filter_map(|slot| match slot {
                Slot::Open(term) => Some(term.pid),
                Slot::Opening { .. } => None,
            })
            .collect();
        shells.iter().for_each(|&sid| session::hang_up(sid));
        std::thread::sleep(session::GRACE);
        shells.iter().for_each(|&sid| session::kill(sid));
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
    /// Its program took the terminal over: no line editing (ICANON off).
    fn raw(&self) -> bool {
        (self.master.get_termios()).is_some_and(|t| {
            !t.local_flags
                .contains(nix::sys::termios::LocalFlags::ICANON)
        })
    }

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
                    .and_then(session::positive)
                    .unwrap_or(self.pid);
                let _ = kill_process_group(group, signal_of(signal));
            }
            Down::TermClose { .. } => {
                let sid = self.pid;
                std::thread::spawn(move || session::end(sid));
            }
            Down::TermAttach(attach) => {
                let _ = self.cmds.send(Cmd::Attach {
                    viewer: attach.viewer,
                    after: attach.after,
                });
            }
            _ => {}
        }
    }
}

/// Whenever a terminal goes (its shell exited, or the runner is unwinding), whatever it left
/// running goes too.
///
/// A runner killed outright (SIGKILL) gets no chance: its shells see the hangup of their
/// closed terminal, but a `nohup` job survives. Linux's parent-death signal would cover it,
/// but it is set in the child between fork and exec (`pre_exec`), which needs `unsafe`.
impl Drop for Term {
    fn drop(&mut self) {
        session::kill(self.pid);
    }
}

impl Inner {
    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<TerminalId, Slot>> {
        self.open.lock().unwrap_or_else(PoisonError::into_inner)
    }

    async fn open(self: Arc<Self>, open: Open) {
        let (dir, folder) = (self.dir.clone(), open.folder.clone());
        let (term_id, exec) = (open.term_id.clone(), open.exec.clone());
        let github = open.github.clone();
        let within = self.open_within;
        // A program's files go in its own folder; it starts in the folder asked for, as a shell.
        let resolving = tokio::task::spawn_blocking(move || -> Result<_, String> {
            let program = exec
                .map(|exec| exec::prepare(&dir, &term_id, &exec))
                .transpose()?;
            // Core's token for a project's repo: written before the checkout, which uses it.
            let held = match &folder {
                Folder::Project { .. } => Some(
                    crate::github::hold(&dir, term_id.as_str(), github.as_ref())
                        .map_err(|e| format!("Couldn't write the GitHub login: {e}"))?,
                ),
                _ => None,
            };
            Ok((
                resolve(&dir, &folder, term_id.as_str(), within)?,
                (program, held),
            ))
        });
        // ponytail: a clone past the limit keeps running in its thread; its worktree is reused next time.
        let folder = match tokio::time::timeout(self.open_within, resolving).await {
            Ok(done) => done.unwrap_or_else(|e| Err(e.to_string())),
            Err(_) => Err(format!(
                "Its folder took longer than {} s to make (a slow clone?).",
                self.open_within.as_secs()
            )),
        };
        let started = folder.and_then(|(cwd, (program, held))| {
            self.spawn(&open, &cwd, program, held).map(|()| cwd)
        });
        match started {
            Ok(cwd) => {
                let opened = Opened {
                    term_id: open.term_id,
                    path: cwd.display().to_string(),
                };
                let _ = self.up.send(Up::TermOpened(opened)).await;
            }
            Err(error) => self.failed(open.term_id, error).await,
        }
    }

    async fn failed(&self, term_id: TerminalId, error: String) {
        self.lock().remove(&term_id);
        tracing::warn!(terminal = %term_id, %error, "couldn't open a terminal");
        let exit = Exit {
            term_id,
            reason: EndReason::Failed,
            code: None,
            signal: None,
            error: Some(error),
        };
        let _ = self.up.send(Up::TermExit(exit)).await;
    }

    /// Starts the shell (or the program) and its threads, and registers the terminal.
    fn spawn(
        self: &Arc<Self>,
        open: &Open,
        cwd: &Path,
        program: Option<(Files, Vec<String>)>,
        github: Option<crate::github::Held>,
    ) -> Result<(), String> {
        let mut terms = self.lock();
        if !matches!(terms.get(&open.term_id), Some(Slot::Opening { .. })) {
            return Ok(());
        }
        if terms
            .values()
            .filter(|slot| matches!(slot, Slot::Open(_)))
            .count()
            >= MAX_PER_MACHINE
        {
            return Err(term::too_many());
        }
        let (cols, rows) = (open.cols.max(1), open.rows.max(1));
        let pty = native_pty_system()
            .openpty(size(cols, rows))
            .map_err(pty_error)?;
        let github_folder = folder::github(&self.dir, &open.folder, open.term_id.as_str());
        // A shell keeps Core's `gh` first, whatever its own startup files put on PATH.
        let startup = (github_folder.as_deref())
            .filter(|_| program.is_none())
            .and_then(|github| startup::keeping_gh(&self.shell, github));
        let (files, args) = match program {
            Some((files, args)) => (Some(files), args),
            None => (
                None,
                startup
                    .as_ref()
                    .map_or_else(|| vec!["-l".to_owned()], |s| s.args.clone()),
            ),
        };
        let program = if files.is_some() {
            &self.ssh
        } else {
            &self.shell
        };
        let mut command = self.command(program, &args, cwd);
        // github.com gets Core's token in a project's or a session's folder, never the machine's.
        if let Some(folder) = &github_folder {
            let exe = std::env::current_exe().unwrap_or_default();
            for (key, value) in crate::github::env(Some(folder), &exe) {
                command.env(key, value);
            }
        }
        for (key, value) in startup.into_iter().flat_map(|s| s.env) {
            command.env(key, value);
        }
        // The only variables a program gets beyond the shell's: set here, never sent by Core.
        if let Some(helper) = files.as_ref().and_then(Files::askpass) {
            command.env("SSH_ASKPASS", helper);
            command.env("SSH_ASKPASS_REQUIRE", "force");
        }
        let child = pty
            .slave
            .spawn_command(command)
            .map_err(|e| format!("`{}` didn't start: {e}", program.display()))?;
        drop(pty.slave);
        let pid = (child.process_id())
            .and_then(|pid| i32::try_from(pid).ok())
            .and_then(session::positive)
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
            loop {
                read.wait_for_room(chunk.len());
                let Ok(n @ 1..) = reader.read(&mut chunk) else {
                    break;
                };
                read.push(&chunk[..n]);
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
        if files.is_some() {
            let me = Arc::clone(self);
            tokio::spawn(me.watch_login(open.term_id.clone()));
        }
        let me = Arc::clone(self);
        let term_id = open.term_id.clone();
        let kept = Arc::clone(&shared);
        tokio::spawn(async move {
            pump::pump(term_id.clone(), shared, cmds_rx, me.up.clone(), pid).await;
            // Dropped outside the lock: ending its session can take a moment.
            let gone = me.lock().remove(&term_id);
            drop(gone);
        });
        let mut term = Term {
            master: pty.master,
            input,
            shared: kept,
            cmds,
            pid,
            size: (cols, rows),
            _files: files,
            _github: github,
        };
        let slot = terms
            .get_mut(&open.term_id)
            .ok_or("The terminal went away.")?;
        if let Slot::Opening { waiting, .. } = slot {
            for frame in std::mem::take(waiting) {
                term.apply(frame);
            }
        }
        *slot = Slot::Open(term);
        Ok(())
    }

    /// Says `term.connected` once a program puts its terminal in raw mode. ssh does that only
    /// when its session starts: its host-key, passphrase and password prompts keep the terminal
    /// line by line, so this is the login, whatever the server prints.
    async fn watch_login(self: Arc<Self>, term_id: TerminalId) {
        // ponytail: polls the mode 4 times a second until then; a pty has no mode-change event.
        let mut every = tokio::time::interval(LOGIN_EVERY);
        loop {
            every.tick().await;
            let raw = match self.lock().get(&term_id) {
                Some(Slot::Open(term)) => term.raw(),
                Some(Slot::Opening { .. }) => false,
                None => return,
            };
            if raw {
                let _ = self.up.send(Up::TermConnected(Connected { term_id })).await;
                return;
            }
        }
    }

    /// `program args` in `cwd`, with the allow-listed environment.
    fn command(&self, program: &Path, args: &[String], cwd: &Path) -> CommandBuilder {
        let mut command = CommandBuilder::new(program);
        command.args(args);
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
        // What the machine installed itself (`tools`) comes first.
        command.env("PATH", crate::tools::path());
        command.env("SHELL", &self.shell);
        command.env("TERM", "xterm-256color");
        command.env("COLORTERM", "truecolor");
        command
    }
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
