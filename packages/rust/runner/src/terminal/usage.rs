//! What each terminal's processes use, for its list row: CPU and memory, summed over its
//! session, looked at every [`EVERY`] and said to Core only when the rounded numbers change.

use std::collections::HashMap;
use std::time::{Duration, Instant};

use ainkrad_protocol::ids::TerminalId;
use ainkrad_protocol::link::Up;
use ainkrad_protocol::link::term::Line;
use rustix::process::Pid;

use super::{Slot, Terminals, session};

/// How often the processes are looked at.
const EVERY: Duration = Duration::from_secs(3);

/// One terminal's last look, and what Core was last told.
struct Seen {
    at: Instant,
    cpu_times: HashMap<Pid, Duration>,
    cpu: Option<u32>,
    memory_mb: u32,
}

impl Terminals {
    /// Says each running terminal's CPU and memory to Core when they change, until the machine
    /// stops. Looks at nothing while no terminal runs.
    pub async fn report_usage(&self) {
        let mut seen: HashMap<TerminalId, Seen> = HashMap::new();
        let mut every = tokio::time::interval(EVERY);
        every.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
        loop {
            every.tick().await;
            let shells: Vec<(TerminalId, Pid)> = (self.inner.lock().iter())
                .filter_map(|(id, slot)| match slot {
                    Slot::Open(term) => Some((id.clone(), term.pid)),
                    Slot::Opening { .. } => None,
                })
                .collect();
            seen.retain(|id, _| shells.iter().any(|(open, _)| open == id));
            if shells.is_empty() {
                continue;
            }
            let usage = tokio::task::spawn_blocking(session::usage)
                .await
                .unwrap_or_default();
            let now = Instant::now();
            for (id, sid) in shells {
                let Some(session) = usage.get(&sid) else {
                    continue;
                };
                let memory_mb = u32::try_from(session.memory / (1024 * 1024)).unwrap_or(u32::MAX);
                let before = seen.get(&id);
                // The first look has nothing to compare with: CPU waits for the second.
                let cpu = before.map(|b| percent(used(&b.cpu_times, &session.cpu), now - b.at));
                let frame = Line {
                    term_id: id.clone(),
                    text: None,
                    title: None,
                    paused: None,
                    cpu: cpu.filter(|&c| before.and_then(|b| b.cpu) != Some(c)),
                    memory_mb: (before.map(|b| b.memory_mb) != Some(memory_mb))
                        .then_some(memory_mb),
                };
                if (frame.cpu.is_some() || frame.memory_mb.is_some())
                    && self.inner.up.send(Up::TermLine(frame)).await.is_err()
                {
                    return;
                }
                seen.insert(
                    id,
                    Seen {
                        at: now,
                        cpu_times: session.cpu.clone(),
                        cpu,
                        memory_mb,
                    },
                );
            }
        }
    }
}

/// The CPU time the processes used between two looks. One that started since counts all its time;
/// one that exited counts nothing for its last moments.
// ponytail: a process that starts and exits between two looks isn't seen (macOS `ps` keeps no
// finished children's time), so a `make -j` of short compiles reads low. Count reaped children
// (Linux cutime, macOS proc_pid_rusage) if that matters.
fn used(before: &HashMap<Pid, Duration>, now: &HashMap<Pid, Duration>) -> Duration {
    now.iter()
        .map(|(pid, &time)| time.saturating_sub(before.get(pid).copied().unwrap_or_default()))
        .sum()
}

/// CPU time used over `wall`, in percent of one core, rounded.
fn percent(used: Duration, wall: Duration) -> u32 {
    if wall.is_zero() {
        return 0;
    }
    (used.as_secs_f64() / wall.as_secs_f64() * 100.0).round() as u32
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_process_that_exits_doesnt_take_its_time_away() {
        let pid = |n| Pid::from_raw(n).unwrap();
        let secs = Duration::from_secs_f64;
        let before = HashMap::from([(pid(1), secs(2.0)), (pid(2), secs(30.0))]);
        // 2 exited, 1 ran 1 s more, 3 started and ran half a second.
        let now = HashMap::from([(pid(1), secs(3.0)), (pid(3), secs(0.5))]);
        assert_eq!(used(&before, &now), secs(1.5));
    }

    #[test]
    fn cpu_is_a_share_of_one_core() {
        assert_eq!(
            percent(Duration::from_millis(1500), Duration::from_secs(3)),
            50
        );
        assert_eq!(percent(Duration::from_secs(6), Duration::from_secs(3)), 200);
        assert_eq!(percent(Duration::ZERO, Duration::from_secs(3)), 0);
        assert_eq!(percent(Duration::from_secs(1), Duration::ZERO), 0);
    }
}
