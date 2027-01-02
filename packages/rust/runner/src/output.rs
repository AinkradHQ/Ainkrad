//! What a short command prints, read with a time limit so a hung one can't hold its caller.

use std::io::Read;
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::time::Duration;

/// What `command` printed, or `None` when it failed or was still running after `limit`: then it
/// is stopped. Callers wait behind this read, so it must end.
pub(crate) fn output_within(mut command: Command, limit: Duration) -> Option<Vec<u8>> {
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
}
