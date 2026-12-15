//! Ending everything a terminal started. Its shell leads its own session (the pty crate calls
//! `setsid`), and every process it starts stays in that session unless it calls `setsid`
//! itself: background jobs, `nohup` and `( … &)` subshells included. So ending a terminal hangs
//! up its shell, then kills every process whose session id is the shell's pid.

use std::time::Duration;

use rustix::process::{Pid, Signal, getsid, kill_process, kill_process_group};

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
