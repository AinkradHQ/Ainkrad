//! Ending everything a terminal started. Its shell leads its own session (the pty crate calls
//! `setsid`), and every process it starts stays in that session unless it calls `setsid`
//! itself: background jobs, `nohup` and `( … &)` subshells included. So ending a terminal hangs
//! up its shell, then kills every process whose session id is the shell's pid. Also here: how
//! the shell ended, whether a job is paused or the shell sits idle, what its processes use, and
//! the signals a person may send.

use std::collections::HashMap;
use std::sync::Arc;
use std::time::{Duration, Instant};

use ainkrad_protocol::api::EndReason;
use ainkrad_protocol::ids::TerminalId;
use ainkrad_protocol::link::Up;
use ainkrad_protocol::link::term::{self, Exit, unix_ms};
use rustix::process::{Pid, Signal, WaitOptions, kill_process, kill_process_group, waitpid};

use super::input::Gate;
use super::table::{Process, Table, processes};
use super::{Slot, Terminals};

/// How long the shell has to hang up its jobs before everything left is killed.
pub(super) const GRACE: Duration = Duration::from_millis(200);

/// How far apart two readings of one process's start may be: none on Linux, whose ticks are
/// exact; elsewhere `ps` counts whole seconds.
const SAME_START: Duration = Duration::from_secs(if cfg!(target_os = "linux") { 0 } else { 2 });

/// The other processes of a shell's session at one moment, each with when it started.
pub(super) type Others = Vec<(Pid, Option<Duration>)>;

/// What else runs in the session of the shell `sid` right now. Asked just before the first
/// bytes are typed into the terminal, it is the shell's own startup (its prompt's helpers, what
/// its startup files left running): nothing a person ran there.
pub(super) fn others(sid: Pid) -> Others {
    let table = processes();
    (table.beside(sid, rustix::process::getpid()))
        .map(|p| (p.pid, p.born))
        .collect()
}

/// Asks the shell to hang up (it passes the hangup on to its jobs).
pub(super) fn hang_up(sid: Pid) {
    let _ = kill_process(sid, Signal::HUP);
}

/// Kills every process in the session `sid`, the shell's group first.
pub(super) fn kill(sid: Pid) {
    let _ = kill_process_group(sid, Signal::KILL);
    for pid in members(sid) {
        let _ = kill_process(pid, Signal::KILL);
    }
}

/// Hangs up, waits [`GRACE`], then kills what is left. Blocks for the grace.
pub(super) fn end(sid: Pid) {
    hang_up(sid);
    std::thread::sleep(GRACE);
    kill(sid);
}

/// The processes in session `sid`, except this one.
fn members(sid: Pid) -> Vec<Pid> {
    let me = rustix::process::getpid();
    processes()
        .found
        .into_iter()
        .filter(|p| p.pid != me && p.session == Some(sid))
        .map(|p| p.pid)
        .collect()
}

/// Whether the terminal is paused: a job in session `sid` is stopped (⌃Z, TSTP) and the shell
/// (`sid`) has the terminal back as its foreground group. Read from the system's process
/// table, so it doesn't depend on what a shell prints when it stops a job.
pub(super) fn paused(sid: Pid) -> bool {
    let processes = processes().found;
    let shell_in_front = processes
        .iter()
        .any(|p| p.pid == sid && p.foreground == Some(sid));
    shell_in_front
        && processes
            .iter()
            .any(|p| p.pid != sid && p.stopped && p.session == Some(sid))
}

impl Terminals {
    /// Ends the terminal only if its shell sits idle at this moment, and answers which it did,
    /// once it has. One still opening is kept (nothing says yet what its startup files will run),
    /// and so is one asked past `expires_at`: Core has answered "kept" by then.
    // ponytail: a frame over a second on its way to a machine whose clock runs behind Core's
    // still ends the shell late; an answer Core acknowledges before the shell ends would close
    // that.
    pub(super) fn close_idle(&self, req: u64, term_id: &TerminalId, expires_at: u64) {
        let asked = Instant::now();
        let open = match self.inner.lock().get(term_id) {
            Some(Slot::Open(term)) => Some((term.pid, Arc::clone(&term.input.gate))),
            _ => None,
        };
        let (shell, up) = (
            self.inner.shell.display().to_string(),
            self.inner.up.clone(),
        );
        std::thread::spawn(move || {
            // By Core's clock and by this machine's own, whose clock may run behind. Read under
            // the gate and again after the look at the shell: either may have used up the wait.
            let in_time = || unix_ms() < expires_at && asked.elapsed() < term::CLOSE_IDLE_WITHIN;
            let ended = open.filter(|(sid, gate)| {
                gate.close_if(|startup| in_time() && idle(*sid, &shell, startup) && in_time())
            });
            if let Some((sid, _)) = &ended {
                end(*sid);
            }
            let reply = Up::Reply {
                req,
                ok: true,
                data: Some(serde_json::json!({ "ended": ended.is_some() })),
                error: None,
                code: None,
            };
            let _ = up.blocking_send(reply);
        });
    }
}

/// Between two short programs of a loop the shell has the terminal to itself for a moment: a
/// second look this much later sees the next one.
const LOOKS_APART: Duration = Duration::from_millis(150);

/// Whether nothing but the shell, waiting at its prompt, is in session `sid` right now, so ending
/// it loses no work. `startup` is what ran there before anything was typed: `None` while nothing
/// has been.
fn idle(sid: Pid, shell: &str, startup: Option<&Others>) -> bool {
    let look = || idle_among(&processes(), sid, rustix::process::getpid(), shell, startup);
    look() && {
        std::thread::sleep(LOOKS_APART);
        look()
    }
}

/// [`idle`] for a process table: all of it was read, the shell has the terminal, still runs
/// `shell` (not an `exec`'d program), and no other process shares its session (background and
/// paused jobs included) but a prompt's [`helpers`] and what the shell's own startup left
/// beside it: a copy of the shell, or its git helper, that was there before the first bytes
/// were typed (Powerlevel10k keeps three copies for as long as the shell lives), or any such
/// while none have been. A person's work starts with something typed, so it is never among
/// those; a program a startup file still runs (`x=$(git clone …)`) is not one either, and
/// keeps the shell.
// ponytail: a loop or a `read` made of the shell's builtins alone looks idle, in front or left
// in the background by a startup file (`( while …; done ) &` in `.zshrc` goes with the idle
// shell, as it does when any terminal closes); only the shell itself could say (shell
// integration marking its prompt).
fn idle_among(table: &Table, sid: Pid, me: Pid, shell: &str, startup: Option<&Others>) -> bool {
    let shell = command_name(shell);
    let waiting = table.found.iter().any(|p| {
        p.pid == sid && !p.stopped && p.foreground == Some(sid) && command_name(&p.command) == shell
    });
    let others: Vec<&Process> = table.beside(sid, me).collect();
    let helpers = helpers(&others, sid, &shell);
    // The same pid with the same start: a later process that got a helper's pid is not it.
    let from_startup = |p: &Process| {
        let name = command_name(&p.command);
        !p.stopped
            && (name == shell || name.starts_with("gitstatusd"))
            && startup.is_none_or(|known| {
                known.iter().any(|(pid, born)| {
                    *pid == p.pid
                        && born
                            .zip(p.born)
                            .is_some_and(|(a, b)| a.abs_diff(b) <= SAME_START)
                })
            })
    };
    table.complete
        && waiting
        && (others.iter()).all(|p| helpers.contains(&p.pid) || from_startup(p))
}

/// Powerlevel10k's git helper, which lives as long as the prompt: a `gitstatusd*` the shell
/// started itself, or through a copy of itself that does nothing else (the copy goes with it).
// ponytail: other prompt helpers still keep the shell, and a person's own background program
// named `gitstatusd*` is ended with it; shell integration could name the shell's own helpers.
fn helpers(others: &[&Process], sid: Pid, shell: &str) -> Vec<Pid> {
    let mut helpers = Vec::new();
    for p in others {
        if p.stopped || !command_name(&p.command).starts_with("gitstatusd") {
            continue;
        }
        if p.parent == Some(sid) {
            helpers.push(p.pid);
            continue;
        }
        let copy = others.iter().find(|c| {
            Some(c.pid) == p.parent
                && c.parent == Some(sid)
                && !c.stopped
                && command_name(&c.command) == shell
        });
        if let Some(copy) = copy
            && others.iter().filter(|c| c.parent == Some(copy.pid)).count() == 1
        {
            helpers.extend([copy.pid, p.pid]);
        }
    }
    helpers
}

/// A command as both systems can compare it: no folder, no login `-`, and the 15 characters
/// Linux keeps.
fn command_name(command: &str) -> String {
    let name = command.rsplit('/').next().unwrap_or(command);
    name.trim_start_matches('-').chars().take(15).collect()
}

/// What one session's processes use, at one moment.
#[derive(Debug, Clone, Default)]
pub(super) struct Usage {
    /// Each process's CPU time so far, user and system: compared process by process, so one
    /// that exits stops counting instead of taking its time out of a total.
    pub(super) cpu: HashMap<Pid, Duration>,
    /// Their memory in use (resident) together, in bytes.
    pub(super) memory: u64,
}

/// What each session's processes use now, by session.
pub(super) fn usage() -> HashMap<Pid, Usage> {
    let mut sessions: HashMap<Pid, Usage> = HashMap::new();
    for p in processes().found {
        if let Some(sid) = p.session {
            let session = sessions.entry(sid).or_default();
            session.cpu.insert(p.pid, p.cpu);
            session.memory += p.memory;
        }
    }
    sessions
}

/// A process id from the system, or `None` for one that isn't a process: `/proc` and `ps` show
/// `-1` for "no terminal" and `0` for "outside this view", and rustix's `Pid::from_raw` asserts
/// on a negative id instead of returning `None`.
pub(crate) fn positive(raw: i32) -> Option<Pid> {
    if raw > 0 { Pid::from_raw(raw) } else { None }
}

/// The signal to send for one a person may send.
pub(super) fn signal_of(signal: term::Signal) -> Signal {
    use rustix::process::Signal as S;
    match signal {
        term::Signal::Int => S::INT,
        term::Signal::Tstp => S::TSTP,
        term::Signal::Cont => S::CONT,
        term::Signal::Kill => S::KILL,
    }
}

/// Waits for the shell and says how it ended: `ended` when it was closed for being idle.
pub(super) fn reap(term_id: TerminalId, pid: Pid, gate: &Gate) -> Exit {
    let status = loop {
        match waitpid(Some(pid), WaitOptions::empty()) {
            Err(rustix::io::Errno::INTR) => {}
            Ok(Some((_, status))) => break Some(status),
            _ => break None,
        }
    };
    Exit {
        term_id,
        reason: if gate.closed() {
            EndReason::Ended
        } else {
            EndReason::Exited
        },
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

#[cfg(test)]
mod tests {
    use super::*;

    const SHELL: i32 = 10;

    fn process(raw: i32, parent: i32, command: &str, stopped: bool, foreground: i32) -> Process {
        Process {
            pid: positive(raw).unwrap(),
            parent: positive(parent),
            command: command.to_owned(),
            session: positive(SHELL),
            stopped,
            foreground: positive(foreground),
            cpu: Duration::ZERO,
            memory: 0,
            born: None,
        }
    }

    /// A copy of the shell left by its startup files, as a prompt theme's worker is: its parent
    /// gone, started at `born` seconds.
    fn copy(raw: i32, born: u64) -> Process {
        Process {
            born: Some(Duration::from_secs(born)),
            ..process(raw, 1, "/bin/zsh", false, SHELL)
        }
    }

    /// A job of the shell's, with the shell in front.
    fn job(raw: i32, command: &str) -> Process {
        process(raw, SHELL, command, false, SHELL)
    }

    /// Whether the shell is idle beside `others`, with `startup` there before anything was typed.
    fn idle_after(others: Vec<Process>, complete: bool, startup: Option<&Others>) -> bool {
        let mut found = vec![job(SHELL, "-zsh")];
        found.extend(others);
        let table = Table { found, complete };
        let (sid, me) = (positive(SHELL).unwrap(), positive(1).unwrap());
        idle_among(&table, sid, me, "/bin/zsh", startup)
    }

    /// [`idle_after`] for a shell that started alone and was typed into.
    fn idle(others: Vec<Process>, complete: bool) -> bool {
        idle_after(others, complete, Some(&Vec::new()))
    }

    #[test]
    fn only_a_shell_alone_at_its_prompt_is_idle() {
        assert!(idle(vec![], true));
        assert!(!idle(vec![], false), "a process couldn't be read");
        assert!(!idle(vec![job(11, "sleep")], true), "a background job");
        let paused = process(11, SHELL, "vim", true, SHELL);
        assert!(!idle(vec![paused], true), "a paused job");
        let front = |command| {
            let found = vec![
                process(SHELL, 1, "-zsh", false, 11),
                process(11, SHELL, command, false, 11),
            ];
            let table = Table {
                found,
                complete: true,
            };
            let sid = positive(SHELL).unwrap();
            idle_among(&table, sid, positive(1).unwrap(), "/bin/zsh", None)
        };
        assert!(!front("make"));
        assert!(!front("gitstatusd-x"), "a person's own program, in front");
        let exec = Table {
            found: vec![job(SHELL, "ssh")],
            complete: true,
        };
        let sid = positive(SHELL).unwrap();
        assert!(!idle_among(
            &exec,
            sid,
            positive(1).unwrap(),
            "/bin/zsh",
            None
        ));
    }

    #[test]
    fn a_prompts_git_helper_alone_leaves_the_shell_idle() {
        let helper = || job(11, "/opt/p10k/gitstatusd-darwin-arm64");
        assert!(idle(vec![helper()], true));
        let copied = || process(12, 11, "gitstatusd-linu", false, SHELL);
        assert!(idle(vec![job(11, "zsh"), copied()], true));
        assert!(!idle(vec![helper(), job(13, "sleep")], true));
        let sleeping = process(13, 11, "sleep", false, SHELL);
        assert!(!idle(vec![job(11, "zsh"), copied(), sleeping], true));
    }

    /// Powerlevel10k leaves copies of the shell in its session for as long as it lives, their
    /// parent gone: a shell that is only waiting was never ended with its panel (2027-01-02).
    #[test]
    fn what_the_shell_started_before_anything_was_typed_leaves_it_idle() {
        let pid = |raw| positive(raw).unwrap();
        let at = |seconds| Some(Duration::from_secs(seconds));
        let workers = || vec![copy(11, 100), copy(12, 100)];
        assert!(idle_after(workers(), true, None), "nothing was typed yet");
        let unsure: Others = vec![(pid(11), at(100)), (pid(12), None)];
        assert!(
            !idle_after(workers(), true, Some(&unsure)),
            "12's start is unknown"
        );
        let known: Others = vec![(pid(11), at(100)), (pid(12), at(100))];
        assert!(idle_after(workers(), true, Some(&known)));
        // `ps` counts whole seconds: a second apart is the same process there, not on Linux.
        let near: Others = vec![(pid(11), at(101)), (pid(12), at(100))];
        let same = !cfg!(target_os = "linux");
        assert_eq!(idle_after(workers(), true, Some(&near)), same);
        // A startup file's own program, still running: the shell is not done starting.
        let cloning = || Process {
            born: at(100),
            ..job(14, "git")
        };
        assert!(!idle_after(vec![cloning()], true, None));
        let with_clone: Others = vec![(pid(14), at(100))];
        assert!(!idle_after(vec![cloning()], true, Some(&with_clone)));
        // Its copies and the git helper one of them holds.
        let helper = Process {
            born: at(100),
            ..process(15, 11, "gitstatusd-darwin", false, SHELL)
        };
        let mut prompt = workers();
        prompt.push(helper);
        let with_helper: Others = vec![(pid(11), at(100)), (pid(12), at(100)), (pid(15), at(100))];
        assert!(idle_after(prompt, true, Some(&with_helper)));
        // What a person ran after typing: another copy of the shell, in the background.
        let mut with_loop = workers();
        with_loop.push(copy(13, 400));
        assert!(!idle_after(with_loop, true, Some(&known)));
        // A helper died and a later process got its pid.
        assert!(!idle_after(
            vec![copy(11, 400), copy(12, 100)],
            true,
            Some(&known)
        ));
        let paused = Process {
            stopped: true,
            ..copy(11, 100)
        };
        assert!(
            !idle_after(vec![paused, copy(12, 100)], true, Some(&known)),
            "a paused job"
        );
        let paused = Process {
            stopped: true,
            ..copy(11, 100)
        };
        assert!(
            !idle_after(vec![paused], true, None),
            "paused, even with nothing typed"
        );
        assert!(
            !idle_after(workers(), false, Some(&known)),
            "a process couldn't be read"
        );
    }

    #[test]
    fn a_session_holds_its_processes() {
        let me = rustix::process::getsid(None).unwrap();
        // A sandbox may show this session as outside its view (session 0): nothing to read.
        let Some(mine) = usage().remove(&me) else {
            return;
        };
        assert!(mine.memory > 0);
        assert!(mine.cpu.contains_key(&rustix::process::getpid()));
    }
}
