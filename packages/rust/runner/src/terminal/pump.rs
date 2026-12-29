//! One terminal's sender: the only task that puts its frames on the link, so replays and live
//! output stay in order. Output goes every [`FLUSH_EVERY`] while it flows, or at once when
//! [`FLUSH_AT`] is waiting; the last plain line goes at most every [`LINE_EVERY`].

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, LazyLock, Mutex, PoisonError};
use std::time::Duration;

use ainkrad_protocol::ids::TerminalId;
use ainkrad_protocol::link::Up;
use ainkrad_protocol::link::term::{self, Exit, FLUSH_AT, FLUSH_EVERY, Output, RING, Replay};
use regex::Regex;
use rustix::process::Pid;
use tokio::sync::{Notify, broadcast, mpsc};
use tokio::time::{Instant, sleep_until, timeout};

use super::ring::Ring;

/// The last line goes at most this often.
const LINE_EVERY: Duration = Duration::from_millis(500);
/// After the shell exits, its last output may still be on the way; this long at most.
const DRAIN_WITHIN: Duration = Duration::from_millis(250);
/// The longest last line sent.
const LINE_CHARS: usize = 200;
/// Whether a job is stopped is checked at most this often, after output.
const PROBE_EVERY: Duration = Duration::from_millis(500);
/// The longest title sent.
const TITLE_CHARS: usize = 100;

/// What the reader thread and the pump share.
#[derive(Default)]
pub(crate) struct Shared {
    pub(crate) ring: Mutex<Ring>,
    /// Rung when output arrives, and once more when the reader is done.
    pub(crate) wake: Notify,
    /// The reader saw the end of the output.
    pub(crate) eof: AtomicBool,
    /// Output up to here is on the link: the ring may only drop bytes before it.
    sent: AtomicU64,
    /// Rung when `sent` moves, or the pump stopped.
    room: Condvar,
    /// The pump stopped: nothing will make room again.
    stopped: AtomicBool,
    /// Output as it is read, for viewers on this computer ([`super::local`]).
    local: Local,
}

/// Each chunk of output and its offset, the moment the reader has it: no wait for a flush, and
/// no wait on Core's link.
pub(crate) type Chunk = (u64, Arc<[u8]>);

/// The sender of [`Chunk`]s. A viewer that falls this many behind is dropped (it reconnects).
struct Local(broadcast::Sender<Chunk>);

impl Default for Local {
    fn default() -> Self {
        Self(broadcast::channel(1024).0)
    }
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

    /// Keeps `data` in the ring and hands it to the local viewers, under the ring's lock, so
    /// [`Shared::watch`] never misses or repeats a chunk.
    pub(crate) fn push(&self, data: &[u8]) {
        let mut ring = self.ring();
        let offset = ring.head();
        ring.push(data);
        if self.local.0.receiver_count() > 0 {
            let _ = self.local.0.send((offset, data.into()));
        }
    }

    /// The output from `after` (or the oldest kept) up to now, and every chunk after it.
    pub(crate) fn watch(&self, after: u64) -> (Chunk, broadcast::Receiver<Chunk>) {
        let ring = self.ring();
        let (offset, data) = ring.read(after, ring.head());
        ((offset, data.into()), self.local.0.subscribe())
    }

    /// Blocks the reader until `len` more bytes fit in the ring without dropping any not sent
    /// yet. Not reading holds back whatever writes to the terminal, as a real terminal's flow
    /// control does, so a burst faster than the link is slowed down rather than lost.
    pub(crate) fn wait_for_room(&self, len: usize) {
        let mut ring = self.ring();
        while !self.stopped.load(Ordering::SeqCst)
            && ring.head() - self.sent.load(Ordering::SeqCst) + len as u64 > RING as u64
        {
            ring = self.room.wait(ring).unwrap_or_else(PoisonError::into_inner);
        }
    }

    fn sent_up_to(&self, sent: u64) {
        self.sent.store(sent, Ordering::SeqCst);
        // Under the ring's lock, so the reader can't miss it between its check and its wait.
        let _ring = self.ring();
        self.room.notify_all();
    }
}

/// Lets the reader go when the pump stops, however it stops.
struct Stopping(Arc<Shared>);

impl Drop for Stopping {
    fn drop(&mut self) {
        self.0.stopped.store(true, Ordering::SeqCst);
        let _ring = self.0.ring();
        self.0.room.notify_all();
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
    shell: Pid,
) {
    let _stopping = Stopping(Arc::clone(&shared));
    let mut out = Sender {
        term_id,
        up,
        sent: 0,
        line: Line::default(),
        paused: false,
        probe_at: None,
    };
    loop {
        let line_due = out.line.due();
        let probe_at = out.probe_at;
        tokio::select! {
            // ponytail: reads the process table (`ps` on macOS) at most twice a second while
            // output flows; watch SIGCHLD-like events instead if that ever shows up in a profile.
            () = sleep_until(probe_at.unwrap_or_else(Instant::now)), if probe_at.is_some() => {
                out.probe_at = None;
                let paused = tokio::task::spawn_blocking(move || super::session::paused(shell))
                    .await
                    .unwrap_or(false);
                if paused != out.paused {
                    out.paused = paused;
                    let frame = Up::TermLine(term::Line {
                        term_id: out.term_id.clone(),
                        text: None,
                        title: None,
                        paused: Some(paused),
                        cpu: None,
                        memory_mb: None,
                    });
                    let _ = out.up.send(frame).await;
                }
            }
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
    /// Whether Core was last told a job is stopped.
    paused: bool,
    /// When to check that again: output stopping or resuming a job came through.
    probe_at: Option<Instant>,
}

impl Sender {
    /// Sends what arrived since the last flush, [`FLUSH_AT`] at most a frame. `false` once the
    /// link side closed.
    async fn flush(&mut self, shared: &Shared) -> bool {
        loop {
            let (offset, data) = shared.ring().next(self.sent, FLUSH_AT);
            if data.is_empty() {
                return true;
            }
            self.sent = offset + data.len() as u64;
            shared.sent_up_to(self.sent);
            self.probe_at
                .get_or_insert_with(|| Instant::now() + PROBE_EVERY);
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
        if let Some((text, title)) = self.line.take(now) {
            let frame = Up::TermLine(term::Line {
                term_id: self.term_id.clone(),
                text,
                title,
                paused: None,
                cpu: None,
                memory_mb: None,
            });
            let _ = self.up.send(frame).await;
        }
    }
}

/// The last plain line and the title the shell set, throttled together.
#[derive(Default)]
struct Line {
    /// The end of the plain text seen so far.
    tail: String,
    /// An OSC sequence cut off at the end of the last chunk.
    osc: String,
    title: Option<String>,
    said: Option<String>,
    said_title: Option<String>,
    said_at: Option<Instant>,
}

/// A title set with OSC 0 or 2, ended by BEL or ST.
#[allow(
    clippy::expect_used,
    reason = "a constant pattern; the pump's tests compile it"
)]
static TITLE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"\x1b\][02];([^\x07\x1b]*)(?:\x07|\x1b\\)").expect("a valid pattern")
});

impl Line {
    fn saw(&mut self, data: &[u8]) {
        let text = String::from_utf8_lossy(data);
        let raw = std::mem::take(&mut self.osc) + &text;
        let mut parsed = 0;
        for found in TITLE.captures_iter(&raw) {
            let title: String = found[1]
                .chars()
                .filter(|c| !c.is_control())
                .take(TITLE_CHARS)
                .collect();
            let title = title.trim();
            if !title.is_empty() {
                self.title = Some(title.to_owned());
            }
            parsed = found.get(0).map_or(parsed, |m| m.end());
        }
        // An OSC still open at the end waits for the next chunk, out of the plain text too.
        let mut shown = raw.len();
        if let Some(open) = raw[parsed..].rfind("\x1b]")
            && !raw[parsed + open + 2..].contains(['\x07', '\x1b'])
            && raw.len() - parsed - open < 1024
        {
            shown = parsed + open;
            self.osc = raw[shown..].to_owned();
        }
        self.tail.push_str(&crate::text::plain(&raw[..shown]));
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
            // bash says `logout` as a login shell exits: the line before it is the one to keep.
            .find(|l| !l.is_empty() && *l != "logout")?;
        Some(line.chars().take(LINE_CHARS).collect())
    }

    /// The line and the title, each only when it changed since it was last said.
    fn changes(&self) -> (Option<String>, Option<String>) {
        let line = self
            .current()
            .filter(|line| Some(line) != self.said.as_ref());
        let title = self
            .title
            .clone()
            .filter(|title| Some(title) != self.said_title.as_ref());
        (line, title)
    }

    fn changed(&self) -> bool {
        self.changes() != (None, None)
    }

    /// When a change may go, if one is waiting.
    fn due(&self) -> Option<Instant> {
        self.changed()
            .then(|| self.said_at.map_or_else(Instant::now, |at| at + LINE_EVERY))
    }

    fn take(&mut self, now: bool) -> Option<(Option<String>, Option<String>)> {
        let ready = now || self.said_at.is_none_or(|at| at.elapsed() >= LINE_EVERY);
        if !ready || !self.changed() {
            return None;
        }
        let (line, title) = self.changes();
        self.said = line.clone().or(self.said.take());
        self.said_title = title.clone().or(self.said_title.take());
        self.said_at = Some(Instant::now());
        Some((line, title))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_last_line_is_plain_and_said_once() {
        let mut line = Line::default();
        line.saw(b"\x1b[32mcargo build\x1b[0m\r\n   Compiling core\r\n\r\n");
        assert_eq!(line.take(true), Some((Some("Compiling core".into()), None)));
        assert_eq!(line.take(true), None, "unchanged");
        line.saw(b"Finished");
        assert_eq!(line.take(false), None, "too soon");
        assert!(line.due().is_some());
        assert_eq!(line.take(true), Some((Some("Finished".into()), None)));
    }

    #[test]
    fn the_shell_title_is_read_from_osc_even_when_split() {
        let mut line = Line::default();
        line.saw(b"\x1b]0;user@host: ~/harbor\x07$ ");
        assert_eq!(
            line.take(true),
            Some((Some("$".into()), Some("user@host: ~/harbor".into())))
        );
        // Cut between two chunks, ended by ST; an icon-only title (OSC 1) is not one.
        line.saw(b"\x1b]1;icon\x07\x1b]2;vim no");
        line.saw(b"tes.md\x1b\\");
        assert_eq!(line.take(true), Some((None, Some("vim notes.md".into()))));
        line.saw(b"\r\nabout to fail\r\nlogout\r\n");
        assert_eq!(line.take(true), Some((Some("about to fail".into()), None)));
        line.saw(b"\x1b]2;\x07");
        assert_eq!(line.take(true), None, "an empty title keeps the last one");
    }
}
