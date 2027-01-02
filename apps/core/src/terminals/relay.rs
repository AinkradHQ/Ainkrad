//! The live side of terminals, in memory only: who is attached to each, the size in use, and
//! the last line. Output passes through here on its way to viewers and is never kept.
//!
//! Each viewer has a bounded queue. One that falls behind is dropped (its socket closes with
//! 4001) and attaches again with `?after=`; the others never wait for it. A viewer stays
//! pending until the machine's replay for it arrives, and Core tracks the offset each viewer
//! holds, so its stream is always whole: `size`, then (`reset`,) replay, `live`, live bytes.

use std::collections::HashMap;
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use ainkrad_protocol::api::{AttachEvent, TerminalLine};
use ainkrad_protocol::link::term;
use axum::body::Bytes;
use laravel::container::singleton;
use tokio::sync::{broadcast, mpsc};
use tokio::time::Instant;

/// Row changes a slow `GET /terminals/lines` reader may lag behind before it skips ahead.
const LINES_BACKLOG: usize = 256;
/// Frames a viewer may have waiting before it is dropped.
const QUEUE: usize = 64;

/// Every live terminal Core knows, by id.
pub struct Relay {
    terms: Mutex<HashMap<String, Live>>,
    /// The last line of each ended terminal, until its row is removed, so the row still shows it.
    kept: Mutex<HashMap<String, String>>,
    next: AtomicU64,
    lines: broadcast::Sender<TerminalLine>,
}

#[singleton]
async fn relay() -> laravel::Result<Relay> {
    Ok(Relay {
        terms: Mutex::new(HashMap::new()),
        kept: Mutex::new(HashMap::new()),
        next: AtomicU64::new(1),
        lines: broadcast::channel(LINES_BACKLOG).0,
    })
}

/// What a viewer's socket sends next.
pub enum Out {
    /// Output from `offset`.
    Data(u64, Bytes),
    /// `reset` or `live`.
    Event(AttachEvent),
    /// The size in use, and which viewer set it.
    Size {
        cols: u16,
        rows: u16,
        by: Option<u64>,
    },
    /// `exit`, then a normal close.
    End(AttachEvent),
    /// Close with this code and reason.
    Gone(u16, &'static str),
}

struct Live {
    runner: String,
    /// [`Terminal::renamed`]: its shell's title is never shown over its name.
    renamed: bool,
    /// The title its shell set; never stored.
    title: Option<String>,
    /// A job is stopped and the shell has the terminal back; never stored.
    paused: bool,
    size: (u16, u16),
    /// The viewer that typed or claimed last.
    sizer: Option<u64>,
    viewers: HashMap<u64, Viewer>,
    last_line: Option<String>,
    /// What its processes use, as its machine last said: CPU in percent of one core, memory in
    /// MB; never stored.
    cpu: Option<u32>,
    memory_mb: Option<u32>,
    /// When it last printed; never stored.
    output_at: Option<laravel::time::Timestamp>,
    /// The last output, input or attach.
    active: Instant,
    /// Idle and told it closes.
    warned: bool,
}

struct Viewer {
    queue: mpsc::Sender<Out>,
    /// The offset it holds up to; `None` until its replay arrives.
    next: Option<u64>,
    after: Option<u64>,
    size: Option<(u16, u16)>,
    /// The size changed while it waited for its replay: it hears the new one after `live`.
    missed_size: bool,
}

/// One terminal's activity, for the idle sweep.
pub struct Activity {
    pub id: String,
    pub watched: bool,
    pub idle_for: Duration,
    pub warned: bool,
}

impl Relay {
    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<String, Live>> {
        self.terms
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// Starts relaying a terminal on `runner`, or takes the machine's size for one relayed.
    /// `warned`: the row holds an idle warning (`closes_at`), so the sweep clears it once the
    /// terminal is busy again, even after Core restarted and forgot it warned.
    pub fn track(&self, id: &str, runner: &str, size: (u16, u16), renamed: bool, warned: bool) {
        let mut terms = self.lock();
        let live = terms.entry(id.to_owned()).or_insert_with(|| Live {
            runner: runner.to_owned(),
            renamed,
            title: None,
            paused: false,
            size,
            sizer: None,
            viewers: HashMap::new(),
            last_line: None,
            cpu: None,
            memory_mb: None,
            output_at: None,
            active: Instant::now(),
            warned,
        });
        live.size = size;
        live.warned |= warned;
    }

    pub fn is_live(&self, id: &str) -> bool {
        self.lock().contains_key(id)
    }

    /// Adds a pending viewer holding output up to `after`; its queue starts with the size.
    pub fn join(&self, id: &str, after: Option<u64>) -> Option<(u64, mpsc::Receiver<Out>)> {
        let mut terms = self.lock();
        let live = terms.get_mut(id)?;
        let viewer = self.next.fetch_add(1, Ordering::Relaxed);
        let (queue, receiver) = mpsc::channel(QUEUE);
        // Nobody attached sets the size: this viewer does, so it isn't letterboxed by no one.
        if !live.sizer.is_some_and(|s| live.viewers.contains_key(&s)) {
            live.sizer = Some(viewer);
        }
        let (cols, rows) = live.size;
        let _ = queue.try_send(Out::Size {
            cols,
            rows,
            by: live.sizer,
        });
        live.viewers.insert(
            viewer,
            Viewer {
                queue,
                next: None,
                after,
                size: None,
                missed_size: false,
            },
        );
        live.active = Instant::now();
        Some((viewer, receiver))
    }

    /// `viewer` left. When it set the size, the newest viewer still attached takes over
    /// (preferring one that sent its size); returns the size to apply, if it changed.
    pub fn leave(&self, id: &str, viewer: u64) -> Option<(u16, u16)> {
        let mut terms = self.lock();
        let live = terms.get_mut(id)?;
        live.viewers.remove(&viewer);
        live.active = Instant::now();
        if live.sizer != Some(viewer) {
            return None;
        }
        let sized = live.viewers.iter().filter(|(_, v)| v.size.is_some());
        let next =
            (sized.map(|(id, _)| *id).max()).or_else(|| live.viewers.keys().max().copied())?;
        live.claim(next)
    }

    /// Live output; `false` for a terminal Core doesn't relay.
    pub fn output(&self, id: &str, offset: u64, data: Bytes) -> bool {
        let mut terms = self.lock();
        let Some(live) = terms.get_mut(id) else {
            return false;
        };
        live.active = Instant::now();
        live.output_at = Some(laravel::time::Timestamp::now());
        live.viewers
            .retain(|_, viewer| viewer.deliver(offset, data.clone()));
        true
    }

    /// The machine's replay for `viewer`: then it is live.
    pub fn replay(&self, id: &str, viewer: u64, offset: u64, data: Bytes) {
        let mut terms = self.lock();
        let Some(live) = terms.get_mut(id) else {
            return;
        };
        let ((cols, rows), by) = (live.size, live.sizer);
        let Some(v) = live.viewers.get_mut(&viewer).filter(|v| v.next.is_none()) else {
            return;
        };
        let end = offset + data.len() as u64;
        let mut sent = true;
        if v.after.is_some_and(|after| after != offset) {
            sent &= v
                .queue
                .try_send(Out::Event(AttachEvent::Reset { offset }))
                .is_ok();
        }
        if !data.is_empty() {
            sent &= v.queue.try_send(Out::Data(offset, data)).is_ok();
        }
        sent &= v
            .queue
            .try_send(Out::Event(AttachEvent::Live { offset: end }))
            .is_ok();
        if std::mem::take(&mut v.missed_size) {
            sent &= v.queue.try_send(Out::Size { cols, rows, by }).is_ok();
        }
        v.next = Some(end);
        if !sent {
            live.viewers.remove(&viewer);
        }
    }

    /// `viewer` typed: it sets the size from now on. Returns the size to apply, if it changed.
    pub fn typed(&self, id: &str, viewer: u64) -> Option<(u16, u16)> {
        let mut terms = self.lock();
        let live = terms.get_mut(id)?;
        live.active = Instant::now();
        if live.sizer == Some(viewer) {
            return None;
        }
        live.claim(viewer)
    }

    /// `viewer` claims the size ("Take it back").
    pub fn claim(&self, id: &str, viewer: u64) -> Option<(u16, u16)> {
        self.lock().get_mut(id)?.claim(viewer)
    }

    /// `viewer`'s screen size. It applies when `viewer` sets the size, or no attached viewer does.
    pub fn resize(&self, id: &str, viewer: u64, size: (u16, u16)) -> Option<(u16, u16)> {
        let mut terms = self.lock();
        let live = terms.get_mut(id)?;
        live.viewers.get_mut(&viewer)?.size = Some(size);
        let sizer_here = live.sizer.is_some_and(|s| live.viewers.contains_key(&s));
        (live.sizer == Some(viewer) || !sizer_here)
            .then(|| live.claim(viewer))
            .flatten()
    }

    /// A new last line, shell title or usage, each kept until the next; says the row's state to
    /// `GET /terminals/lines`. `false` for a terminal Core doesn't relay.
    pub fn status(&self, id: &str, line: term::Line) -> bool {
        let mut terms = self.lock();
        let Some(live) = terms.get_mut(id) else {
            return false;
        };
        live.last_line = line.text.or(live.last_line.take());
        live.title = line.title.or(live.title.take());
        live.paused = line.paused.unwrap_or(live.paused);
        live.cpu = line.cpu.or(live.cpu);
        live.memory_mb = line.memory_mb.or(live.memory_mb);
        let _ = self.lines.send(live.line(id));
        true
    }

    /// A person renamed it: its shell's title is no longer shown.
    pub fn renamed(&self, id: &str) {
        if let Some(live) = self.lock().get_mut(id) {
            live.renamed = true;
            let _ = self.lines.send(live.line(id));
        }
    }

    pub fn last_line(&self, id: &str) -> Option<String> {
        let live = self.lock().get(id).and_then(|live| live.last_line.clone());
        live.or_else(|| self.kept().get(id).cloned())
    }

    pub fn paused(&self, id: &str) -> bool {
        self.lock().get(id).is_some_and(|live| live.paused)
    }

    /// The title its shell set, unless it was renamed. The one place that rule lives.
    pub fn title(&self, id: &str) -> Option<String> {
        self.lock().get(id).and_then(Live::shell_title)
    }

    fn kept(&self) -> std::sync::MutexGuard<'_, HashMap<String, String>> {
        self.kept
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// The terminal was removed: what was kept for it goes too.
    pub fn forget(&self, id: &str) {
        self.kept().remove(id);
    }

    /// Every row's line and title now, and the changes from here on.
    pub fn lines(&self) -> (Vec<TerminalLine>, broadcast::Receiver<TerminalLine>) {
        let terms = self.lock();
        let now = (terms.iter())
            .map(|(id, live)| live.line(id))
            .filter(|line| {
                line.text.is_some() || line.shell_title.is_some() || line.memory_mb.is_some()
            })
            .collect();
        (now, self.lines.subscribe())
    }

    /// The terminal ended: viewers get `exit` and it stops being relayed.
    pub fn ended(&self, id: &str, exit: AttachEvent) {
        let live = self.lock().remove(id);
        if let Some(live) = live {
            if let Some(line) = &live.last_line {
                self.kept().insert(id.to_owned(), line.clone());
            }
            for viewer in live.viewers.values() {
                let _ = viewer.queue.try_send(Out::End(exit.clone()));
            }
        }
    }

    /// The machine's link dropped: its viewers are closed (4002); its terminals stay relayed.
    pub fn offline(&self, runner: &str) {
        for live in self.lock().values_mut().filter(|l| l.runner == runner) {
            for viewer in live.viewers.values() {
                let _ = viewer.queue.try_send(Out::Gone(
                    ainkrad_protocol::api::CLOSE_OFFLINE,
                    "The machine went offline.",
                ));
            }
            live.viewers.clear();
            live.sizer = None;
        }
    }

    pub fn activity(&self) -> Vec<Activity> {
        self.lock()
            .iter()
            .map(|(id, live)| Activity {
                id: id.clone(),
                watched: !live.viewers.is_empty(),
                idle_for: live.active.elapsed(),
                warned: live.warned,
            })
            .collect()
    }

    /// Whether a viewer is attached.
    pub fn watched(&self, id: &str) -> bool {
        self.lock()
            .get(id)
            .is_some_and(|live| !live.viewers.is_empty())
    }

    pub fn set_warned(&self, id: &str, warned: bool) {
        if let Some(live) = self.lock().get_mut(id) {
            live.warned = warned;
        }
    }
}

impl Live {
    fn shell_title(&self) -> Option<String> {
        self.title.clone().filter(|_| !self.renamed)
    }

    fn line(&self, id: &str) -> TerminalLine {
        TerminalLine {
            id: id.to_owned().into(),
            text: self.last_line.clone(),
            shell_title: self.shell_title(),
            paused: self.paused,
            cpu: self.cpu,
            memory_mb: self.memory_mb,
            output_at: self.output_at,
        }
    }

    fn claim(&mut self, viewer: u64) -> Option<(u16, u16)> {
        self.sizer = Some(viewer);
        let wanted = self.viewers.get(&viewer).and_then(|v| v.size);
        let changed = wanted.filter(|&size| size != self.size);
        if let Some(size) = changed {
            self.size = size;
        }
        let ((cols, rows), by) = (self.size, self.sizer);
        // A viewer still waiting for its replay hears it after `live`, so that order holds.
        self.viewers.retain(|_, v| {
            if v.next.is_none() {
                v.missed_size = true;
                return true;
            }
            v.queue.try_send(Out::Size { cols, rows, by }).is_ok()
        });
        changed
    }
}

impl Viewer {
    /// Sends the part of live output this viewer doesn't hold yet; `false` when its queue is
    /// full (it fell behind) or its socket is gone.
    fn deliver(&mut self, offset: u64, data: Bytes) -> bool {
        let Some(next) = self.next else {
            return true; // pending: its replay covers this
        };
        let end = offset + data.len() as u64;
        if end <= next {
            return true;
        }
        let out = if offset > next {
            // Bytes went missing on the way (the machine dropped some): start over there.
            if self
                .queue
                .try_send(Out::Event(AttachEvent::Reset { offset }))
                .is_err()
            {
                return false;
            }
            Out::Data(offset, data)
        } else {
            let skip = usize::try_from(next - offset).unwrap_or(usize::MAX);
            Out::Data(next, data.slice(skip..))
        };
        self.next = Some(end);
        self.queue.try_send(out).is_ok()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A row's usage stays until its machine says a new one, and its output time comes from Core.
    #[tokio::test]
    async fn a_row_keeps_its_usage_and_says_when_it_last_printed() {
        let relay = Relay {
            terms: Mutex::new(HashMap::new()),
            kept: Mutex::new(HashMap::new()),
            next: AtomicU64::new(1),
            lines: broadcast::channel(LINES_BACKLOG).0,
        };
        relay.track("trm_1", "dev_1", (80, 24), false, false);
        let usage = |cpu, memory_mb| term::Line {
            term_id: "trm_1".to_owned().into(),
            text: None,
            title: None,
            paused: None,
            cpu,
            memory_mb,
        };
        assert!(relay.status("trm_1", usage(Some(40), Some(120))));
        assert!(relay.status("trm_1", usage(Some(3), None)));
        assert!(relay.output("trm_1", 0, Bytes::from_static(b"hi")));
        let (now, _) = relay.lines();
        let row = &now[0];
        assert_eq!((row.cpu, row.memory_mb), (Some(3), Some(120)));
        assert!(row.output_at.is_some());
    }
}
