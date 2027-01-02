//! The system's process table, as far as a terminal needs it: who is in a shell's session, in
//! what state, using what, and since when.

use std::io::Read;
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use rustix::process::{Pid, getsid};

use super::session::positive;

/// The process table as far as it could be read.
pub(super) struct Table {
    pub(super) found: Vec<Process>,
    /// No process that is still there was left out.
    pub(super) complete: bool,
}

impl Table {
    /// The other processes in the session of the shell `sid`: neither the shell nor `me`.
    pub(super) fn beside(&self, sid: Pid, me: Pid) -> impl Iterator<Item = &Process> {
        (self.found.iter()).filter(move |p| p.pid != sid && p.pid != me && p.session == Some(sid))
    }
}

pub(super) struct Process {
    pub(super) pid: Pid,
    pub(super) parent: Option<Pid>,
    /// The name of what it runs, as the system shows it.
    pub(super) command: String,
    /// Its session: `None` when the system shows none (`0` for a process outside this view,
    /// as in a container).
    pub(super) session: Option<Pid>,
    /// State `T`: stopped by a signal.
    pub(super) stopped: bool,
    /// The foreground process group of its controlling terminal.
    pub(super) foreground: Option<Pid>,
    /// Its CPU time so far, user and system.
    pub(super) cpu: Duration,
    /// Its memory in use (resident), in bytes.
    pub(super) memory: u64,
    /// When it started, on the system's own clock (since boot on Linux, since 1970 elsewhere):
    /// what tells it from a later process that got its pid. `None` when the system didn't say.
    pub(super) born: Option<Duration>,
}

/// `ps` takes about 10 ms; one still running after this has hung.
const PS_LIMIT: Duration = Duration::from_secs(2);

/// Every process with its state: `/proc/<pid>/stat` on Linux, `ps` elsewhere.
pub(super) fn processes() -> Table {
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
    let mut ps = Command::new("ps");
    ps.args([
        "-A",
        "-o",
        "pid=,ppid=,stat=,tpgid=,time=,rss=,etime=,comm=",
    ]);
    let Some(out) = output_within(ps, PS_LIMIT) else {
        table.complete = false;
        return table;
    };
    // `ps` counts whole seconds, so a start reads up to a second off: enough to tell a process
    // from a later one with its pid, which is all it is for.
    let now = SystemTime::now().duration_since(UNIX_EPOCH).ok();
    for line in String::from_utf8_lossy(&out).lines() {
        match ps_line(line) {
            Some((mut process, age)) => {
                process.born = now.zip(age).and_then(|(now, age)| now.checked_sub(age));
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

/// What `command` printed, or `None` when it failed or was still running after `limit`: then it
/// is stopped. A terminal's input waits behind this read, so it must end.
fn output_within(mut command: Command, limit: Duration) -> Option<Vec<u8>> {
    let mut child = (command.stdout(Stdio::piped()).stderr(Stdio::null()))
        .spawn()
        .ok()?;
    let mut stdout = child.stdout.take()?;
    let (done, printed) = mpsc::channel();
    std::thread::spawn(move || {
        let mut out = Vec::new();
        let _ = done.send(stdout.read_to_end(&mut out).map(|_| out));
    });
    let out = printed.recv_timeout(limit);
    if out.is_err() {
        let _ = child.kill();
    }
    let status = child.wait().ok()?;
    status.success().then_some(out.ok()?.ok()?)
}

/// One `/proc/<pid>/stat`: `pid (command) state ppid pgrp session tty tpgid … utime stime …
/// starttime vsize rss …`, with state at 0 after the command's `)`.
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
        born: (fields.get(19))
            .and_then(|f| f.parse::<u64>().ok())
            .map(|start| Duration::from_secs_f64(start as f64 / ticks as f64)),
    })
}

/// One line of `ps` and how long the process has run, without its session, which `ps` can't
/// say, and without its start, which needs the time `ps` looked.
fn ps_line(line: &str) -> Option<(Process, Option<Duration>)> {
    let mut fields = line.split_whitespace();
    let pid = positive(fields.next()?.parse().ok()?)?;
    let process = Process {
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
        born: None,
        command: String::new(),
    };
    let age = fields.next().and_then(elapsed);
    // Last, as it may hold spaces.
    let command = fields.collect::<Vec<_>>().join(" ");
    Some((Process { command, ..process }, age))
}

/// `ps`'s elapsed time, `[[days-]hours:]minutes:seconds`.
fn elapsed(text: &str) -> Option<Duration> {
    let (days, clock) = text.split_once('-').unwrap_or(("0", text));
    let mut seconds = 0;
    for part in clock.split(':') {
        seconds = seconds * 60 + part.parse::<u64>().ok()?;
    }
    Some(Duration::from_secs(
        days.parse::<u64>().ok()? * 86_400 + seconds,
    ))
}

/// `ps`'s CPU time, like `0:01.23`, `12:34.56` or `1:02:03.45` (minutes may pass 59).
fn cpu_time(text: &str) -> Option<Duration> {
    let mut seconds = 0.0;
    for part in text.split(':') {
        seconds = seconds * 60.0 + part.parse::<f64>().ok()?;
    }
    Some(Duration::from_secs_f64(seconds))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_command_that_hangs_is_stopped_at_its_limit() {
        let mut echo = Command::new("echo");
        echo.arg("hi");
        assert_eq!(
            output_within(echo, Duration::from_secs(5)).as_deref(),
            Some(&b"hi\n"[..])
        );
        let mut sleep = Command::new("sleep");
        sleep.arg("30");
        let asked = std::time::Instant::now();
        assert_eq!(output_within(sleep, Duration::from_millis(50)), None);
        assert!(asked.elapsed() < Duration::from_secs(5));
    }

    #[test]
    fn ps_times_read_minutes_past_an_hour_and_days() {
        assert_eq!(cpu_time("0:01.50"), Some(Duration::from_millis(1500)));
        assert_eq!(cpu_time("125:00.00"), Some(Duration::from_secs(7500)));
        assert_eq!(cpu_time("1:02:03.00"), Some(Duration::from_secs(3723)));
        assert_eq!(cpu_time("-"), None);
        assert_eq!(elapsed("00:07"), Some(Duration::from_secs(7)));
        assert_eq!(elapsed("01:02:03"), Some(Duration::from_secs(3723)));
        assert_eq!(elapsed("2-01:00:00"), Some(Duration::from_secs(176_400)));
        assert_eq!(elapsed("-"), None);
    }

    #[test]
    fn a_process_is_read_with_its_start() {
        let stat = "42 (a b) S 1 42 42 0 -1 0 0 0 0 0 7 3 0 0 20 0 1 0 250 0 5 0";
        let process = proc_stat(42, stat, 100, 4096).unwrap();
        assert_eq!(process.command, "a b");
        assert_eq!(process.cpu, Duration::from_millis(100));
        assert_eq!(process.born, Some(Duration::from_millis(2500)));
        assert_eq!(process.memory, 5 * 4096);
        let (process, age) = ps_line("42 1 S+ 42 0:01.50 2048 01:02:03 /bin/a b").unwrap();
        assert_eq!(process.command, "/bin/a b");
        assert_eq!(process.memory, 2048 * 1024);
        assert_eq!(age, Some(Duration::from_secs(3723)));
    }
}
