//! Every session's rows until Core has stored them, in memory and on disk, so neither a dropped
//! link nor a restart loses one. One pump sends them in order, up to 64 rows a frame; `ack`
//! drops what Core stored, and `welcome` (after every reconnect) resends from what Core has.
//!
//! ```text
//! sessions/<id>/meta.json    how to pick the session up again: agent, ACP id, state, last seq
//! sessions/<id>/rows.jsonl   rows Core hasn't acked yet
//! ```
//!
//! On boot a session that was `working` or `asking` gets an `interrupted` state row: the work in
//! flight is gone, and the next prompt reloads the agent's session.
//!
//! A session keeps at most 10k unacked rows or 32 MB. Past that the oldest are dropped, down to
//! nine tenths, and one `gap` row stands for them (seq = the last dropped one, so numbering goes
//! on unbroken); a later drop grows the same gap.
//!
//! `rows.jsonl` is rewritten on every ack and every drop, which is cheap while the link is up and
//! the buffer is a few rows.

use std::collections::{BTreeMap, VecDeque};
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};

use ainkrad_protocol::api::{SessionState, SessionUpdateRow, Update};
use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::{Ack, SessionMark, StartRepo, Up};
use serde::{Deserialize, Serialize};
use tokio::sync::{Notify, mpsc};

/// The most rows in one `session.events` frame.
const BATCH: usize = 64;

/// How much of a session waits for Core's ack before the oldest rows are dropped.
#[derive(Debug, Clone, Copy)]
pub struct Limits {
    /// Rows.
    pub rows: usize,
    /// Bytes, as stored in `rows.jsonl`.
    pub bytes: usize,
}

impl Default for Limits {
    fn default() -> Self {
        Self {
            rows: 10_000,
            bytes: 32 << 20,
        }
    }
}

/// What a machine needs to pick a session up again after a restart.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Meta {
    /// The agent's config key.
    pub agent: String,
    /// The repo, if the project has one.
    pub repo_url: Option<String>,
    /// Every repo, for a session across repos.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub repos: Vec<StartRepo>,
    /// The repo the work is about, said in the agent's instructions.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub focus: Option<String>,
    /// The branch it started on; `None` when it started detached.
    #[serde(default)]
    pub branch: Option<String>,
    /// The branch it started from.
    pub base: String,
    /// The mode chosen for it, if any.
    pub mode: Option<String>,
    /// The agent's own session id, for `session/load`.
    pub acp_id: String,
    /// Where it stands.
    pub state: SessionState,
    /// The agent gets the notes tools (`SessionStart::notes`).
    #[serde(default)]
    pub notes: bool,
    /// What the Brain tells the agent (`SessionStart::brief`): kept for an agent that can't
    /// reload a session, which starts a new one and is told again.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub brief: Option<String>,
    /// The agent took a prompt that carried `brief`: a reloaded session isn't told again.
    #[serde(default)]
    pub told: bool,
}

/// The sessions' rows on their way to Core.
pub struct Outbox {
    dir: PathBuf,
    inner: Mutex<BTreeMap<SessionId, Buffer>>,
    /// Held while `rows.jsonl` or `meta.json` is written, so an ack's rewrite never drops a row
    /// pushed meanwhile and two saves never share `meta.tmp`. Taken before `inner`.
    disk: Mutex<()>,
    wake: Notify,
    limits: Limits,
}

#[derive(Default)]
struct Buffer {
    rows: VecDeque<SessionUpdateRow>,
    /// The size of `rows` in `rows.jsonl`.
    bytes: usize,
    /// The last seq given to the link.
    sent: u64,
    last_seq: u64,
    meta: Option<Meta>,
    /// A `failed` row was pushed: nothing more will come.
    failed: bool,
}

impl Buffer {
    /// Failed or ended: nothing more will come.
    /// A session still opening has no meta yet, and isn't done.
    fn done(&self) -> bool {
        self.failed
            || self.meta.as_ref().is_some_and(|meta| {
                matches!(meta.state, SessionState::Failed | SessionState::Ended)
            })
    }
}

impl Outbox {
    /// Loads what a previous run left in `dir` and starts the pump sending through `up`.
    /// Returns the sessions to pick up again, now `interrupted` or `waiting`.
    pub fn open(dir: &Path, up: mpsc::Sender<Up>) -> (Arc<Self>, Vec<(SessionId, Meta)>) {
        Self::open_with(dir, up, Limits::default())
    }

    /// [`Outbox::open`] with other limits.
    pub fn open_with(
        dir: &Path,
        up: mpsc::Sender<Up>,
        limits: Limits,
    ) -> (Arc<Self>, Vec<(SessionId, Meta)>) {
        let dir = dir.join("sessions");
        let mut buffers = BTreeMap::new();
        for entry in fs::read_dir(&dir).into_iter().flatten().flatten() {
            let Some(id) = entry.file_name().to_str().and_then(SessionId::parse) else {
                continue;
            };
            let saved = fs::read_to_string(entry.path().join("meta.json"))
                .ok()
                .and_then(|text| serde_json::from_str::<(Meta, u64)>(&text).ok());
            let (meta, saved_seq) = saved.map_or((None, 0), |(meta, seq)| (Some(meta), seq));
            let rows: VecDeque<SessionUpdateRow> =
                fs::read_to_string(entry.path().join("rows.jsonl"))
                    .unwrap_or_default()
                    .lines()
                    .filter_map(|line| serde_json::from_str(line).ok())
                    .collect();
            let last_seq = rows.back().map_or(0, |row| row.seq).max(saved_seq);
            let bytes = rows.iter().map(size).sum();
            // A folder without meta is a session that failed before it opened.
            let failed = meta.is_none();
            buffers.insert(
                id,
                Buffer {
                    rows,
                    bytes,
                    sent: 0,
                    last_seq,
                    meta,
                    failed,
                },
            );
        }
        let outbox = Arc::new(Self {
            dir,
            inner: Mutex::new(BTreeMap::new()),
            disk: Mutex::new(()),
            wake: Notify::new(),
            limits,
        });
        let mut restored = Vec::new();
        for (id, buffer) in buffers {
            let done = buffer.done();
            let meta = buffer.meta.clone();
            outbox.lock().insert(id.clone(), buffer);
            if done {
                outbox.forget_if_sent(&id);
                continue;
            }
            let Some(mut meta) = meta else { continue };
            if matches!(
                meta.state,
                SessionState::Working | SessionState::Asking | SessionState::Starting
            ) {
                meta.state = SessionState::Interrupted;
                outbox.save(&id, &meta);
                outbox.push(
                    &id,
                    Update::State {
                        state: SessionState::Interrupted,
                        error: None,
                        login_id: None,
                    },
                );
            }
            restored.push((id, meta));
        }
        tokio::spawn(pump(Arc::clone(&outbox), up));
        (outbox, restored)
    }

    /// Makes the session's folder before it has a row: while it is there, the session isn't ended
    /// (`Workspace::clean`).
    pub fn hold(&self, id: &SessionId) {
        if let Err(e) = fs::create_dir_all(self.dir.join(id.as_str())) {
            tracing::warn!(session = %id, error = %e, "couldn't make the session's folder");
        }
    }

    /// Adds the session's next row and returns its seq.
    pub fn push(&self, id: &SessionId, update: Update) -> u64 {
        let disk = self
            .disk
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let (row, trimmed) = {
            let mut inner = self.lock();
            let buffer = inner.entry(id.clone()).or_default();
            buffer.last_seq += 1;
            let row = SessionUpdateRow {
                seq: buffer.last_seq,
                at: jiff::Timestamp::now(),
                update,
            };
            buffer.bytes += size(&row);
            buffer.rows.push_back(row.clone());
            let trimmed = trim(buffer, self.limits).then(|| lines(&buffer.rows));
            (row, trimmed)
        };
        let folder = self.dir.join(id.as_str());
        let appended = fs::create_dir_all(&folder).and_then(|()| {
            if let Some(all) = &trimmed {
                tracing::warn!(session = %id, "Core hasn't acked this session's rows for too long: dropped the oldest");
                return write_atomic(&folder.join("rows.jsonl"), all.as_bytes());
            }
            let mut file = OpenOptions::new()
                .create(true)
                .append(true)
                .open(folder.join("rows.jsonl"))?;
            writeln!(file, "{}", serde_json::to_string(&row).unwrap_or_default())
        });
        if let Err(e) = appended {
            tracing::warn!(session = %id, error = %e, "couldn't keep a row on disk");
        }
        // A failed session isn't picked up again after a restart. Marked in place under the disk lock,
        // like `ack`: a copy saved after it let a state saved meanwhile undo `failed`.
        if let Update::State {
            state: SessionState::Failed,
            ..
        } = &row.update
        {
            let failed = self.lock().get_mut(id).and_then(|buffer| {
                buffer.failed = true;
                let meta = buffer.meta.as_mut()?;
                meta.state = SessionState::Failed;
                Some((meta.clone(), buffer.last_seq))
            });
            if let Some((meta, seq)) = failed {
                self.write_meta(id, &meta, seq);
            }
        }
        drop(disk);
        self.wake.notify_one();
        row.seq
    }

    /// The seq the session's next row gets.
    pub fn next_seq(&self, id: &SessionId) -> u64 {
        self.lock().get(id).map_or(0, |buffer| buffer.last_seq) + 1
    }

    /// Records where the session stands, for a restart. The last seq is kept with it, since acked
    /// rows leave `rows.jsonl`. Saves take turns on the disk lock: two at once shared `meta.tmp`, so
    /// one rename failed and the older state could land last.
    pub fn save(&self, id: &SessionId, meta: &Meta) {
        let _disk = self
            .disk
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let seq = {
            let mut inner = self.lock();
            let buffer = inner.entry(id.clone()).or_default();
            buffer.meta = Some(meta.clone());
            buffer.last_seq
        };
        self.write_meta(id, meta, seq);
    }

    /// Writes `meta.json`; the caller holds the disk lock.
    fn write_meta(&self, id: &SessionId, meta: &Meta, seq: u64) {
        let folder = self.dir.join(id.as_str());
        let written = fs::create_dir_all(&folder).and_then(|()| {
            let text = serde_json::to_string_pretty(&(meta, seq)).unwrap_or_default();
            write_atomic(&folder.join("meta.json"), text.as_bytes())
        });
        if let Err(e) = written {
            tracing::warn!(session = %id, error = %e, "couldn't save the session's state");
        }
    }

    /// Where each session stands, for `hello`.
    pub fn marks(&self) -> Vec<SessionMark> {
        self.lock()
            .iter()
            .filter_map(|(id, buffer)| {
                let meta = buffer.meta.as_ref()?;
                Some(SessionMark {
                    id: id.clone(),
                    last_seq: buffer.last_seq,
                    state: meta.state.clone(),
                })
            })
            .collect()
    }

    /// Core stored the session's rows up to `seq`.
    pub fn ack(&self, ack: &Ack) {
        let disk = self
            .disk
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let remaining = {
            let mut inner = self.lock();
            let Some(buffer) = inner.get_mut(&ack.session_id) else {
                return;
            };
            let before = buffer.rows.len();
            buffer.rows.retain(|row| row.seq > ack.seq);
            if buffer.rows.len() == before {
                return;
            }
            let rows = lines(&buffer.rows);
            buffer.bytes = rows.len();
            rows
        };
        let path = self.dir.join(ack.session_id.as_str()).join("rows.jsonl");
        if let Err(e) = write_atomic(&path, remaining.as_bytes()) {
            tracing::warn!(session = %ack.session_id, error = %e, "couldn't drop acked rows on disk");
        }
        // meta.json keeps the last seq once rows.jsonl is empty. It is written as the session stands
        // now, under the disk lock `save` takes too: a copy read before the rows were written could
        // undo a state saved meanwhile (an `asking` turned back into `working` lost the open
        // question at the next hello).
        let current = self
            .lock()
            .get(&ack.session_id)
            .and_then(|buffer| Some((buffer.meta.clone()?, buffer.last_seq)));
        if let Some((meta, seq)) = current {
            self.write_meta(&ack.session_id, &meta, seq);
        }
        drop(disk);
        self.forget_if_sent(&ack.session_id);
    }

    /// After a reconnect: resend every session's rows after what Core has.
    ///
    /// Core lists every session of this machine it still runs. One it doesn't list is ended,
    /// failed or gone there, so its rows would never be stored: they are dropped, not resent on
    /// every reconnect. Where Core holds more rows than this machine (its state folder was lost),
    /// numbering goes on after Core's, since Core skips any seq it already has.
    pub fn welcome(&self, acks: &[Ack]) {
        for ack in acks {
            self.ack(ack);
        }
        let unknown: Vec<SessionId> = {
            let mut inner = self.lock();
            for (id, buffer) in inner.iter_mut() {
                let acked = acks
                    .iter()
                    .find(|ack| ack.session_id == *id)
                    .map(|ack| ack.seq);
                buffer.sent = acked.unwrap_or(0);
                buffer.last_seq = buffer.last_seq.max(acked.unwrap_or(0));
            }
            let listed = |id: &SessionId| acks.iter().any(|ack| ack.session_id == *id);
            inner.keys().filter(|id| !listed(id)).cloned().collect()
        };
        for id in unknown {
            tracing::info!(session = %id, "dropped the rows of a session Core no longer runs");
            self.end(&id);
        }
        self.wake.notify_one();
    }

    /// Core ended the session: nothing of it needs to be kept.
    pub fn end(&self, id: &SessionId) {
        self.lock().remove(id);
        let _ = fs::remove_dir_all(self.dir.join(id.as_str()));
    }

    /// Drops a failed or ended session once Core has all of its rows.
    fn forget_if_sent(&self, id: &SessionId) {
        let finished = self
            .lock()
            .get(id)
            .is_some_and(|buffer| buffer.done() && buffer.rows.is_empty());
        if finished {
            self.end(id);
        }
    }

    fn lock(&self) -> MutexGuard<'_, BTreeMap<SessionId, Buffer>> {
        self.inner
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// The next frame to send, if any, marked as sent.
    fn next_frame(&self) -> Option<Up> {
        let mut inner = self.lock();
        for (id, buffer) in inner.iter_mut() {
            let sent = buffer.sent;
            let events: Vec<_> = buffer
                .rows
                .iter()
                .filter(|row| row.seq > sent)
                .take(BATCH)
                .cloned()
                .collect();
            if let Some(last) = events.last() {
                buffer.sent = last.seq;
                return Some(Up::SessionEvents {
                    session_id: id.clone(),
                    events,
                });
            }
        }
        None
    }
}

async fn pump(outbox: Arc<Outbox>, up: mpsc::Sender<Up>) {
    loop {
        while let Some(frame) = outbox.next_frame() {
            if up.send(frame).await.is_err() {
                return;
            }
        }
        outbox.wake.notified().await;
    }
}

/// A row's line in `rows.jsonl`.
fn line(row: &SessionUpdateRow) -> String {
    serde_json::to_string(row).unwrap_or_default() + "\n"
}

fn size(row: &SessionUpdateRow) -> usize {
    line(row).len()
}

fn lines(rows: &VecDeque<SessionUpdateRow>) -> String {
    rows.iter().map(line).collect()
}

/// Past a limit, drops the oldest rows down to nine tenths of both and puts one `gap` in front
/// for them (merged with a gap already there). Returns whether anything was dropped.
fn trim(buffer: &mut Buffer, limits: Limits) -> bool {
    if buffer.rows.len() <= limits.rows && buffer.bytes <= limits.bytes {
        return false;
    }
    let (rows, bytes) = (limits.rows * 9 / 10, limits.bytes / 10 * 9);
    let (mut from, mut to) = (None, 0);
    // One row is always kept: the newest.
    while buffer.rows.len() > 1
        && (buffer.rows.len() + 1 > rows || buffer.bytes > bytes || from.is_none())
    {
        let Some(row) = buffer.rows.pop_front() else {
            break;
        };
        buffer.bytes -= size(&row);
        let first = match row.update {
            Update::Gap { from, .. } => from,
            _ => row.seq,
        };
        from.get_or_insert(first);
        to = row.seq;
    }
    let Some(from) = from else { return false };
    let gap = SessionUpdateRow {
        seq: to,
        at: jiff::Timestamp::now(),
        update: Update::Gap { from, to },
    };
    buffer.bytes += size(&gap);
    buffer.rows.push_front(gap);
    true
}

fn write_atomic(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    let temporary = path.with_extension("tmp");
    fs::write(&temporary, bytes)?;
    fs::rename(temporary, path)
}
