//! Ending everything a terminal started. Its shell leads its own session (the pty crate calls
//! `setsid`), and every process it starts stays in that session unless it calls `setsid`
//! itself: background jobs, `nohup` and `( … &)` subshells included. So ending a terminal hangs
//! up its shell, then kills every process whose session id is the shell's pid. Also here: how
//! the shell ended, whether a job is paused, and the signals a person may send.

use std::time::Duration;

use ainkrad_protocol::api::EndReason;
use ainkrad_protocol::ids::TerminalId;
use ainkrad_protocol::link::term::{self, Exit};
use rustix::process::{
    Pid, Signal, WaitOptions, getsid, kill_process, kill_process_group, waitpid,
};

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
    all_pids()
        .into_iter()
        .filter(|&pid| pid != me && getsid(Some(pid)).is_ok_and(|s| s == sid))
        .collect()
}

/// Every process id: from `/proc` on Linux, from `ps` elsewhere (macOS has no `/proc`).
fn all_pids() -> Vec<Pid> {
    let listed: Vec<i32> = match std::fs::read_dir("/proc") {
        Ok(entries) => entries
            .filter_map(|e| e.ok()?.file_name().to_str()?.parse::<i32>().ok())
            .collect(),
        Err(_) => std::process::Command::new("ps")
            .args(["-A", "-o", "pid="])
            .output()
            .map(|out| {
                String::from_utf8_lossy(&out.stdout)
                    .split_whitespace()
                    .filter_map(|pid| pid.parse::<i32>().ok())
                    .collect()
            })
            .unwrap_or_default(),
    };
    listed.into_iter().filter_map(Pid::from_raw).collect()
}

/// Whether the terminal is paused: a job in session `sid` is stopped (⌃Z, TSTP) and the shell
/// (`sid`) has the terminal back as its foreground group. Read from the system's process
/// table, so it doesn't depend on what a shell prints when it stops a job.
pub(super) fn paused(sid: Pid) -> bool {
    let processes = processes();
    let shell_in_front = processes
        .iter()
        .any(|p| p.pid == sid && p.foreground == Some(sid));
    shell_in_front
        && processes
            .iter()
            .any(|p| p.pid != sid && p.stopped && getsid(Some(p.pid)).is_ok_and(|s| s == sid))
}

struct Process {
    pid: Pid,
    /// State `T`: stopped by a signal.
    stopped: bool,
    /// The foreground process group of its controlling terminal.
    foreground: Option<Pid>,
}

/// Every process with its state: `/proc/<pid>/stat` on Linux, `ps` elsewhere.
fn processes() -> Vec<Process> {
    if let Ok(entries) = std::fs::read_dir("/proc") {
        return entries
            .filter_map(|e| {
                let pid = e.ok()?.file_name().to_str()?.parse::<i32>().ok()?;
                let stat = std::fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
                // After the command's `)`: state, ppid, pgrp, session, tty, tpgid.
                let fields: Vec<&str> = stat.rsplit_once(')')?.1.split_whitespace().collect();
                Some(Process {
                    pid: Pid::from_raw(pid)?,
                    stopped: fields.first()?.starts_with('T'),
                    foreground: fields.get(5)?.parse::<i32>().ok().and_then(Pid::from_raw),
                })
            })
            .collect();
    }
    let Ok(out) = std::process::Command::new("ps")
        .args(["-A", "-o", "pid=,stat=,tpgid="])
        .output()
    else {
        return Vec::new();
    };
    String::from_utf8_lossy(&out.stdout)
        .lines()
        .filter_map(|line| {
            let mut fields = line.split_whitespace();
            Some(Process {
                pid: Pid::from_raw(fields.next()?.parse().ok()?)?,
                stopped: fields.next()?.starts_with('T'),
                foreground: fields.next()?.parse::<i32>().ok().and_then(Pid::from_raw),
            })
        })
        .collect()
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

/// Waits for the shell and says how it ended.
pub(super) fn reap(term_id: TerminalId, pid: Pid) -> Exit {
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
