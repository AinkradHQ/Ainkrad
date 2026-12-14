//! One terminal's sender: the only task that puts its frames on the link, so replays and live
//! output stay in order. Output goes every [`FLUSH_EVERY`] while it flows, or at once when
//! [`FLUSH_AT`] is waiting; the last plain line goes at most every [`LINE_EVERY`].

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use ainkrad_protocol::ids::TerminalId;
use ainkrad_protocol::link::Up;
use ainkrad_protocol::link::term::{Exit, FLUSH_AT, FLUSH_EVERY, Output, Replay};
use tokio::sync::{Notify, mpsc};
use tokio::time::{Instant, sleep_until, timeout};

use super::ring::Ring;

/// The last line goes at most this often.
const LINE_EVERY: Duration = Duration::from_millis(500);
/// After the shell exits, its last output may still be on the way; this long at most.
const DRAIN_WITHIN: Duration = Duration::from_millis(250);
/// The longest last line sent.
const LINE_CHARS: usize = 200;

/// What the reader thread and the pump share.
#[derive(Default)]
pub(crate) struct Shared {
    pub(crate) ring: Mutex<Ring>,
    /// Rung when output arrives, and once more when the reader is done.
    pub(crate) wake: Notify,
    /// The reader saw the end of the output.
    pub(crate) eof: AtomicBool,
}

impl Shared {
    pub(crate) fn new() -> Self {
        Self {
            ring: Mutex::new(Ring::new()),
            ..Self::default()
        }
    }

    pub(crate) fn ring(&self) -> std::sync::MutexGuard<'_, Ring> {
        self.ring.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

pub(crate) enum Cmd {
    /// Replay to a viewer.
    Attach { viewer: u64, after: Option<u64> },
    /// The shell is gone.
    Exited(Exit),
}

/// Sends the terminal's frames until its shell exits (then `term.exit`) or the link side
/// closes.
pub(crate) async fn pump(
    term_id: TerminalId,
    shared: Arc<Shared>,
    mut cmds: mpsc::UnboundedReceiver<Cmd>,
    up: mpsc::Sender<Up>,
) {
    let mut out = Sender {
        term_id,
        up,
        sent: 0,
        line: Line::default(),
    };
    loop {
        let line_due = out.line.due();
        tokio::select! {
            () = shared.wake.notified() => {
                coalesce(&shared, out.sent).await;
                if !out.flush(&shared).await {
                    return;
                }
            }
            cmd = cmds.recv() => match cmd {
                Some(Cmd::Attach { viewer, after }) => {
                    if !out.replay(&shared, viewer, after).await {
                        return;
                    }
                }
                Some(Cmd::Exited(exit)) => {
                    let _ = timeout(DRAIN_WITHIN, drained(&shared)).await;
                    if out.flush(&shared).await {
                        out.send_line(true).await;
                        let _ = out.up.send(Up::TermExit(exit)).await;
                    }
                    return;
                }
                None => return,
            },
            () = sleep_until(line_due.unwrap_or_else(Instant::now)), if line_due.is_some() => {
                out.send_line(true).await;
            }
        }
    }
}

/// Waits until [`FLUSH_AT`] is waiting or [`FLUSH_EVERY`] passed.
async fn coalesce(shared: &Shared, sent: u64) {
    let deadline = Instant::now() + FLUSH_EVERY;
    while shared.ring().head() - sent < FLUSH_AT as u64 {
        tokio::select! {
            () = shared.wake.notified() => {}
            () = sleep_until(deadline) => return,
        }
    }
}

/// Until the reader has read everything.
async fn drained(shared: &Shared) {
    while !shared.eof.load(Ordering::SeqCst) {
        shared.wake.notified().await;
    }
}

struct Sender {
    term_id: TerminalId,
    up: mpsc::Sender<Up>,
    /// Output up to here is on the link.
    sent: u64,
    line: Line,
}

impl Sender {
    /// Sends what arrived since the last flush, [`FLUSH_AT`] at most a frame. `false` once the
    /// link side closed.
    async fn flush(&mut self, shared: &Shared) -> bool {
        loop {
            let (offset, data) = {
                let ring = shared.ring();
                let head = ring.head();
                ring.read(self.sent, head.min(self.sent + FLUSH_AT as u64))
            };
            if data.is_empty() {
                return true;
            }
            self.sent = offset + data.len() as u64;
            self.line.saw(&data);
            let frame = Up::TermOutput(Output {
                term_id: self.term_id.clone(),
                offset,
                data,
            });
            if self.up.send(frame).await.is_err() {
                return false;
            }
            self.send_line(false).await;
        }
    }

    async fn replay(&mut self, shared: &Shared, viewer: u64, after: Option<u64>) -> bool {
        let (offset, data) = {
            let ring = shared.ring();
            ring.read(ring.replay_from(after, self.sent), self.sent)
        };
        let frame = Up::TermReplay(Replay {
            term_id: self.term_id.clone(),
            viewer,
            offset,
            data,
        });
        self.up.send(frame).await.is_ok()
    }

    /// Sends the last line if it changed, unless one went less than [`LINE_EVERY`] ago (then
    /// it waits for its turn), or at once when `now`.
    async fn send_line(&mut self, now: bool) {
        if let Some(text) = self.line.take(now) {
            let frame = Up::TermLine {
                term_id: self.term_id.clone(),
                text,
            };
            let _ = self.up.send(frame).await;
        }
    }
}

/// The last plain line, throttled.
#[derive(Default)]
struct Line {
    /// The end of the plain text seen so far.
    tail: String,
    said: Option<String>,
    said_at: Option<Instant>,
}

impl Line {
    fn saw(&mut self, data: &[u8]) {
        self.tail
            .push_str(&crate::logins::pty::plain(&String::from_utf8_lossy(data)));
        if self.tail.len() > 4096 {
            let cut = self.tail.len() - 1024;
            let cut = (cut..self.tail.len())
                .find(|&i| self.tail.is_char_boundary(i))
                .unwrap_or(0);
            self.tail.drain(..cut);
        }
    }

    fn current(&self) -> Option<String> {
        let line = self
            .tail
            .lines()
            .rev()
            .map(str::trim)
            .find(|l| !l.is_empty())?;
        Some(line.chars().take(LINE_CHARS).collect())
    }

    fn changed(&self) -> bool {
        self.current().is_some() && self.current() != self.said
    }

    /// When a changed line may go, if one is waiting.
    fn due(&self) -> Option<Instant> {
        self.changed()
            .then(|| self.said_at.map_or_else(Instant::now, |at| at + LINE_EVERY))
    }

    fn take(&mut self, now: bool) -> Option<String> {
        let ready = now || self.said_at.is_none_or(|at| at.elapsed() >= LINE_EVERY);
        if !ready || !self.changed() {
            return None;
        }
        self.said = self.current();
        self.said_at = Some(Instant::now());
        self.said.clone()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_last_line_is_plain_and_said_once() {
        let mut line = Line::default();
        line.saw(b"\x1b[32mcargo build\x1b[0m\r\n   Compiling core\r\n\r\n");
        assert_eq!(line.take(true).as_deref(), Some("Compiling core"));
        assert_eq!(line.take(true), None, "unchanged");
        line.saw(b"Finished");
        assert_eq!(line.take(false), None, "too soon");
        assert!(line.due().is_some());
        assert_eq!(line.take(true).as_deref(), Some("Finished"));
    }
}
