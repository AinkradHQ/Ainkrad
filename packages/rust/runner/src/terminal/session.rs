//! Ending everything a terminal started. Its shell leads its own session (the pty crate calls
//! `setsid`), and every process it starts stays in that session unless it calls `setsid`
//! itself: background jobs, `nohup` and `( … &)` subshells included. So ending a terminal hangs
//! up its shell, then kills every process whose session id is the shell's pid. Also here: how
//! the shell ended, whether a job is paused or the shell sits idle, what its processes use, and
//! the signals a person may send.

use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;

use ainkrad_protocol::api::EndReason;
use ainkrad_protocol::ids::TerminalId;
use ainkrad_protocol::link::Up;
use ainkrad_protocol::link::term::{self, Exit, unix_ms};
use rustix::process::{
    Pid, Signal, WaitOptions, getsid, kill_process, kill_process_group, waitpid,
};

use super::input::Gate;
use super::{Slot, Terminals};

/// How long the shell has to hang up its jobs before everything left is killed.
pub(super) const GRACE: Duration = Duration::from_millis(200);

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
    pub(super) fn close_idle(&self, req: u64, term_id: &TerminalId, expires_at: u64) {
        let open = match self.inner.lock().get(term_id) {
            Some(Slot::Open(term)) => Some((term.pid, Arc::clone(&term.input.gate))),
            _ => None,
        };
        let (shell, up) = (
            self.inner.shell.display().to_string(),
            self.inner.up.clone(),
        );
        std::thread::spawn(move || {
            // The time is read under the gate: waiting for it may have used up the wait.
            let ended = open.filter(|(sid, gate)| {
                gate.close_if(|| unix_ms() < expires_at && idle(*sid, &shell))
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

/// Whether nothing but the shell, waiting at its prompt, is in session `sid` right now, so ending
/// it loses no work.
fn idle(sid: Pid, shell: &str) -> bool {
    idle_among(&processes(), sid, rustix::process::getpid(), shell)
}

/// [`idle`] for a process table: all of it was read, the shell has the terminal, still runs
/// `shell` (not an `exec`'d program), and no other process shares its session (background and
/// paused jobs included) but a prompt's [`helpers`].
// ponytail: a loop or a `read` made of the shell's builtins alone looks idle; only the shell
// itself could say (shell integration marking its prompt).
fn idle_among(table: &Table, sid: Pid, me: Pid, shell: &str) -> bool {
    let shell = command_name(shell);
    let waiting = table.found.iter().any(|p| {
        p.pid == sid && !p.stopped && p.foreground == Some(sid) && command_name(&p.command) == shell
    });
    let others: Vec<&Process> = (table.found.iter())
        .filter(|p| p.pid != sid && p.pid != me && p.session == Some(sid))
        .collect();
    let helpers = helpers(&others, sid, &shell);
    table.complete && waiting && others.iter().all(|p| helpers.contains(&p.pid))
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

/// The process table as far as it could be read.
struct Table {
    found: Vec<Process>,
    /// No process that is still there was left out.
    complete: bool,
}

struct Process {
    pid: Pid,
    parent: Option<Pid>,
    /// The name of what it runs, as the system shows it.
    command: String,
    /// Its session: `None` when the system shows none (`0` for a process outside this view,
    /// as in a container).
    session: Option<Pid>,
    /// State `T`: stopped by a signal.
    stopped: bool,
    /// The foreground process group of its controlling terminal.
    foreground: Option<Pid>,
    /// Its CPU time so far, user and system.
    cpu: Duration,
    /// Its memory in use (resident), in bytes.
    memory: u64,
}

/// Every process with its state: `/proc/<pid>/stat` on Linux, `ps` elsewhere.
fn processes() -> Table {
    let mut table = Table {
        found: Vec::new(),
        complete: true,
    };
    if let Ok(entries) = std::fs::read_dir("/proc") {
        let ticks = rustix::param::clock_ticks_per_second().max(1);
        let page = rustix::param::page_size() as u64;
        for entry in entries {
            let Ok(entry) = entry else {
                table.complete = false;
                continue;
            };
            let Some(pid) = (entry.file_name().to_str()).and_then(|name| name.parse().ok()) else {
                continue;
            };
            // Bytes, not text: a process may be named anything.
            match std::fs::read(format!("/proc/{pid}/stat")) {
                Ok(stat) => match proc_stat(pid, &String::from_utf8_lossy(&stat), ticks, page) {
                    Some(process) => table.found.push(process),
                    None => table.complete = false,
                },
                Err(error) => {
                    let gone = error.kind() == std::io::ErrorKind::NotFound
                        || error.raw_os_error() == Some(rustix::io::Errno::SRCH.raw_os_error());
                    table.complete &= gone;
                }
            }
        }
        return table;
    }
    // ponytail: runs `ps` (about 10 ms) for every usage report and paused check; read the
    // process table directly if it ever shows up in a profile.
    let out = std::process::Command::new("ps")
        .args(["-A", "-o", "pid=,ppid=,stat=,tpgid=,time=,rss=,comm="])
        .output();
    let Ok(out) = out else {
        table.complete = false;
        return table;
    };
    table.complete = out.status.success();
    for line in String::from_utf8_lossy(&out.stdout).lines() {
        match ps_line(line) {
            Some(mut process) => {
                // macOS has no namespaces, so `getsid` answers for any process still there.
                match getsid(Some(process.pid)) {
                    Ok(sid) => process.session = Some(sid),
                    Err(rustix::io::Errno::SRCH) => {}
                    Err(_) => table.complete = false,
                }
                table.found.push(process);
            }
            None => table.complete = false,
        }
    }
    table
}

/// One `/proc/<pid>/stat`: `pid (command) state ppid pgrp session tty tpgid … utime stime …
/// rss …`, with state at 0 after the command's `)`.
fn proc_stat(pid: i32, stat: &str, ticks: u64, page: u64) -> Option<Process> {
    let (head, rest) = stat.rsplit_once(')')?;
    let command = head.split_once('(')?.1.to_owned();
    let fields: Vec<&str> = rest.split_whitespace().collect();
    let number = |i: usize| {
        fields
            .get(i)
            .and_then(|f| f.parse::<u64>().ok())
            .unwrap_or(0)
    };
    Some(Process {
        pid: positive(pid)?,
        parent: fields.get(1)?.parse().ok().and_then(positive),
        command,
        session: fields.get(3)?.parse().ok().and_then(positive),
        stopped: fields.first()?.starts_with('T'),
        foreground: fields.get(5)?.parse().ok().and_then(positive),
        cpu: Duration::from_secs_f64((number(11) + number(12)) as f64 / ticks as f64),
        memory: number(21) * page,
    })
}

/// One line of `ps`, without its session, which `ps` can't say.
fn ps_line(line: &str) -> Option<Process> {
    let mut fields = line.split_whitespace();
    let pid = positive(fields.next()?.parse().ok()?)?;
    Some(Process {
        pid,
        parent: fields.next()?.parse().ok().and_then(positive),
        session: None,
        stopped: fields.next()?.starts_with('T'),
        foreground: fields.next()?.parse().ok().and_then(positive),
        cpu: fields.next().and_then(cpu_time).unwrap_or_default(),
        memory: fields
            .next()
            .and_then(|kb| kb.parse::<u64>().ok())
            .unwrap_or(0)
            * 1024,
        // Last, as it may hold spaces.
        command: fields.collect::<Vec<_>>().join(" "),
    })
}

/// `ps`'s CPU time, like `0:01.23`, `12:34.56` or `1:02:03.45` (minutes may pass 59).
fn cpu_time(text: &str) -> Option<Duration> {
    let mut seconds = 0.0;
    for part in text.split(':') {
        seconds = seconds * 60.0 + part.parse::<f64>().ok()?;
    }
    Some(Duration::from_secs_f64(seconds))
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

    #[test]
    fn ps_cpu_time_reads_minutes_past_an_hour() {
        assert_eq!(cpu_time("0:01.50"), Some(Duration::from_millis(1500)));
        assert_eq!(cpu_time("125:00.00"), Some(Duration::from_secs(7500)));
        assert_eq!(cpu_time("1:02:03.00"), Some(Duration::from_secs(3723)));
        assert_eq!(cpu_time("-"), None);
    }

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
        }
    }

    /// A job of the shell's, with the shell in front.
    fn job(raw: i32, command: &str) -> Process {
        process(raw, SHELL, command, false, SHELL)
    }

    fn idle(others: Vec<Process>, complete: bool) -> bool {
        let mut found = vec![job(SHELL, "-zsh")];
        found.extend(others);
        let table = Table { found, complete };
        idle_among(
            &table,
            positive(SHELL).unwrap(),
            positive(1).unwrap(),
            "/bin/zsh",
        )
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
            idle_among(&table, sid, positive(1).unwrap(), "/bin/zsh")
        };
        assert!(!front("make"));
        assert!(!front("gitstatusd-x"), "a person's own program, in front");
        let exec = Table {
            found: vec![job(SHELL, "ssh")],
            complete: true,
        };
        let sid = positive(SHELL).unwrap();
        assert!(!idle_among(&exec, sid, positive(1).unwrap(), "/bin/zsh"));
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
