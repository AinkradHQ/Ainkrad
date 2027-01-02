//! Terminal frames on the machine link. Control frames are JSON like every other frame;
//! terminal bytes travel as binary WebSocket frames, never base64:
//!
//! ```text
//! [kind: u8][id_len: u8][term_id: id_len bytes] then, by kind:
//!   1 term.output  (machine → Core)  [offset: u64 BE][data]
//!   2 term.replay  (machine → Core)  [viewer: u64 BE][offset: u64 BE][data]
//!   3 term.input   (Core → machine)  [data]
//! ```
//!
//! Offsets are absolute byte positions in the terminal's output since it opened.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};

use super::{Down, Up};
use crate::api::EndReason;
use crate::ids::{ProjectId, SessionId, TerminalId};

/// The output a machine keeps per terminal, for reattaching.
pub const RING: usize = 1 << 20;
/// Output is sent at least this often while it flows…
pub const FLUSH_EVERY: Duration = Duration::from_millis(16);
/// …or as soon as this much is waiting; no output frame is bigger.
pub const FLUSH_AT: usize = 32 * 1024;
/// The most terminals one machine runs at once.
pub const MAX_PER_MACHINE: usize = 32;

/// What a person reads when a machine is at [`MAX_PER_MACHINE`], from Core or the machine.
#[must_use]
pub fn too_many() -> String {
    format!("This machine has {MAX_PER_MACHINE} terminals open: end one first.")
}

const OUTPUT: u8 = 1;
const REPLAY: u8 = 2;
const INPUT: u8 = 3;

/// Bytes the shell printed, from `offset` on.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Output {
    /// The terminal.
    pub term_id: TerminalId,
    /// Where `data` starts.
    pub offset: u64,
    /// The bytes.
    pub data: Vec<u8>,
}

/// The answer to [`Attach`]: what the ring holds from the asked offset (or from its start,
/// when that offset is gone) up to the last [`Output`] sent before it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Replay {
    /// The terminal.
    pub term_id: TerminalId,
    /// Echoed from [`Attach`].
    pub viewer: u64,
    /// Where `data` starts.
    pub offset: u64,
    /// The bytes.
    pub data: Vec<u8>,
}

/// Bytes typed into the terminal.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Input {
    /// The terminal.
    pub term_id: TerminalId,
    /// The bytes.
    pub data: Vec<u8>,
}

/// Open a terminal: a login shell on a new pseudo-terminal, in its own process group.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Open {
    /// Its id, from Core.
    pub term_id: TerminalId,
    /// Where it starts.
    pub folder: Folder,
    /// Columns.
    pub cols: u16,
    /// Rows.
    pub rows: u16,
    /// Run this program instead of the login shell, in `folder` (`home` for ssh).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub exec: Option<Exec>,
    /// Core's GitHub token for a project folder's repo owner: the checkout and the shell's git
    /// use it, and it goes when the terminal ends. A session's folder uses the session's.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub github: Option<crate::link::GitHub>,
}

/// Stands for the private folder in an [`Exec`]'s arguments and files.
pub const FILES: &str = "{files}";
/// With [`Exec::askpass`], the file whose content answers ssh's first password prompt.
pub const ASKPASS_FILE: &str = "password";
/// The one program a terminal may run instead of the login shell.
pub const EXEC_PROGRAM: &str = "ssh";
/// The most files an [`Exec`] carries: the host's key, one key per jump host, and the config
/// that names the jump hosts (a stored password file comes only without jump hosts, so fewer)…
pub const MAX_EXEC_FILES: usize = crate::api::MAX_JUMPS + 2;
/// …and the biggest one, in bytes.
pub const MAX_EXEC_FILE: usize = 64 * 1024;

/// A program a terminal runs instead of the login shell. Its `files` (each `0600`) go in a
/// private folder (`0700`) made for this terminal alone, removed when the terminal ends and when
/// the machine starts. Arguments and file contents name that folder as [`FILES`]: the machine
/// puts its absolute path there (and refuses a path with spaces, quotes or shell characters, so
/// it can stand unquoted where ssh pastes it into a command).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Exec {
    /// [`EXEC_PROGRAM`], found on the machine's `PATH`; the machine refuses any other.
    pub program: String,
    /// Its arguments, as they are: never through a shell.
    #[serde(default)]
    pub args: Vec<String>,
    /// Files it reads, like a key.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub files: Vec<ExecFile>,
    /// Answer ssh's first password prompt from the file [`ASKPASS_FILE`]: the machine adds its
    /// own askpass helper (`SSH_ASKPASS`, `SSH_ASKPASS_REQUIRE=force`), which deletes the file
    /// once read and asks every other prompt (a second try, a host key) in the terminal.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub askpass: bool,
}

/// A file an [`Exec`] reads: it may hold a private key, so it is never logged.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ExecFile {
    /// A plain file name: letters, digits, `-`, `_` and `.`.
    pub name: String,
    /// What it holds.
    pub content: String,
}

/// Never prints the content.
impl std::fmt::Debug for ExecFile {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ExecFile")
            .field("name", &self.name)
            .finish_non_exhaustive()
    }
}

/// Where a terminal starts, resolved by Core.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Folder {
    /// The machine user's home folder.
    Home,
    /// A checkout of a project's repo, made beside the sessions' worktrees on first use.
    Project {
        /// The project.
        id: ProjectId,
        /// The repo's name in the project: its folder.
        repo: String,
        /// The repo to clone.
        url: String,
        /// The branch it starts on (`HEAD`: the repo's default).
        base: String,
    },
    /// An AI session's worktree.
    Session {
        /// The session.
        id: SessionId,
        /// One repo's folder in it, across repos.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        repo: Option<String>,
    },
}

/// Resize a terminal.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Resize {
    /// The terminal.
    pub term_id: TerminalId,
    /// Columns.
    pub cols: u16,
    /// Rows.
    pub rows: u16,
}

/// A viewer attached: replay the ring to it from `after`, or from the ring's start when
/// `after` is absent or no longer held.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Attach {
    /// The terminal.
    pub term_id: TerminalId,
    /// Echoed in the [`Replay`].
    pub viewer: u64,
    /// The offset the viewer has up to.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub after: Option<u64>,
}

/// What changed in a terminal's list row, at most twice a second. None of it is stored; the
/// title becomes the terminal's title unless a person renamed it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Line {
    /// The terminal.
    pub term_id: TerminalId,
    /// Its last non-empty printed line, without colours.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    /// The title its shell or program set (OSC 0 or 2), without control characters.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    /// Whether a job is stopped with the shell holding the terminal; sent when it changes.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub paused: Option<bool>,
    /// The CPU its processes (every one in its session) use, in percent of one core; sent when it
    /// changes. Older machines leave it out.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cpu: Option<u32>,
    /// Their memory in use (resident) in MB; sent when it changes. Older machines leave it out.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub memory_mb: Option<u32>,
}

/// The terminal's shell started, in `path`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Opened {
    /// The terminal.
    pub term_id: TerminalId,
    /// Its folder on the machine, absolute.
    pub path: String,
}

/// The program took the terminal over (put it in raw mode): ssh logged in and its session
/// started. Sent once, for a terminal that runs an [`Exec`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Connected {
    /// The terminal.
    pub term_id: TerminalId,
}

/// The terminal ended, or never started.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Exit {
    /// The terminal.
    pub term_id: TerminalId,
    /// Why.
    pub reason: EndReason,
    /// The shell's exit code.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub code: Option<i32>,
    /// The signal that killed it, like `KILL`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub signal: Option<String>,
    /// Why it couldn't start, for a person.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

/// A terminal the machine runs, in its hello. One it runs but Core doesn't know is closed.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Mark {
    /// The terminal.
    pub id: TerminalId,
    /// Its columns now.
    pub cols: u16,
    /// Its rows now.
    pub rows: u16,
}

/// The signals a person may send. They go to the terminal's foreground process group.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum Signal {
    /// Stop (Ctrl-C).
    #[serde(rename = "INT")]
    Int,
    /// Pause (Ctrl-Z).
    #[serde(rename = "TSTP")]
    Tstp,
    /// Resume.
    #[serde(rename = "CONT")]
    Cont,
    /// Force quit.
    #[serde(rename = "KILL")]
    Kill,
}

impl Up {
    /// This frame as a binary WebSocket frame, for the ones that carry terminal bytes.
    #[must_use]
    pub fn to_binary(&self) -> Option<Vec<u8>> {
        match self {
            Up::TermOutput(o) => Some(frame(OUTPUT, &o.term_id, &[o.offset], &o.data)),
            Up::TermReplay(r) => Some(frame(REPLAY, &r.term_id, &[r.viewer, r.offset], &r.data)),
            _ => None,
        }
    }

    /// Reads a binary frame from a machine.
    #[must_use]
    pub fn from_binary(bytes: &[u8]) -> Option<Self> {
        let (kind, term_id, rest) = header(bytes)?;
        match kind {
            OUTPUT => {
                let (offset, data) = number(rest)?;
                Some(Up::TermOutput(Output {
                    term_id,
                    offset,
                    data: data.to_vec(),
                }))
            }
            REPLAY => {
                let (viewer, rest) = number(rest)?;
                let (offset, data) = number(rest)?;
                Some(Up::TermReplay(Replay {
                    term_id,
                    viewer,
                    offset,
                    data: data.to_vec(),
                }))
            }
            _ => None,
        }
    }
}

/// How long a machine has, from when a `term.close_idle` reaches it, to find the shell idle and
/// end it. Core waits a second longer for the answer.
pub const CLOSE_IDLE_WITHIN: Duration = Duration::from_secs(2);

/// Now, as Unix milliseconds: the clock a `term.close_idle` expiry is written and read by.
pub fn unix_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |since| {
            u64::try_from(since.as_millis()).unwrap_or(u64::MAX)
        })
}

impl Down {
    /// This frame as a binary WebSocket frame, for the ones that carry terminal bytes.
    #[must_use]
    pub fn to_binary(&self) -> Option<Vec<u8>> {
        match self {
            Down::TermInput(i) => Some(frame(INPUT, &i.term_id, &[], &i.data)),
            _ => None,
        }
    }

    /// Reads a binary frame from Core.
    #[must_use]
    pub fn from_binary(bytes: &[u8]) -> Option<Self> {
        match header(bytes)? {
            (INPUT, term_id, data) => Some(Down::TermInput(Input {
                term_id,
                data: data.to_vec(),
            })),
            _ => None,
        }
    }

    /// Whether the terminals take this frame.
    #[must_use]
    pub fn is_term(&self) -> bool {
        matches!(
            self,
            Down::TermOpen(_)
                | Down::TermInput(_)
                | Down::TermResize(_)
                | Down::TermSignal { .. }
                | Down::TermClose { .. }
                | Down::TermCloseIdle { .. }
                | Down::TermAttach(_)
        )
    }
}

fn frame(kind: u8, term_id: &TerminalId, numbers: &[u64], data: &[u8]) -> Vec<u8> {
    let id = term_id.as_str().as_bytes();
    // Ids are short ASCII (`trm_` + a ULID); a longer one is cut, and Core won't know it.
    let id = &id[..id.len().min(255)];
    let mut out = Vec::with_capacity(2 + id.len() + 8 * numbers.len() + data.len());
    out.push(kind);
    out.push(id.len() as u8);
    out.extend_from_slice(id);
    for n in numbers {
        out.extend_from_slice(&n.to_be_bytes());
    }
    out.extend_from_slice(data);
    out
}

fn header(bytes: &[u8]) -> Option<(u8, TerminalId, &[u8])> {
    let (&[kind, len], rest) = bytes.split_first_chunk::<2>()?;
    let (id, rest) = rest.split_at_checked(usize::from(len))?;
    let id = std::str::from_utf8(id).ok()?.to_owned();
    Some((kind, id.into(), rest))
}

fn number(bytes: &[u8]) -> Option<(u64, &[u8])> {
    let (n, rest) = bytes.split_first_chunk::<8>()?;
    Some((u64::from_be_bytes(*n), rest))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn terminal_bytes_round_trip_as_binary_frames() {
        let id = TerminalId::generate();
        let output = Up::TermOutput(Output {
            term_id: id.clone(),
            offset: 7,
            data: b"\x1b[1mhi".to_vec(),
        });
        let bytes = output.to_binary().unwrap();
        assert_eq!(bytes[0], OUTPUT);
        assert_eq!(Up::from_binary(&bytes), Some(output));

        let replay = Up::TermReplay(Replay {
            term_id: id.clone(),
            viewer: 3,
            offset: 1 << 33,
            data: vec![],
        });
        assert_eq!(Up::from_binary(&replay.to_binary().unwrap()), Some(replay));

        let input = Down::TermInput(Input {
            term_id: id,
            data: b"ls\r".to_vec(),
        });
        assert_eq!(Down::from_binary(&input.to_binary().unwrap()), Some(input));

        assert_eq!(Up::from_binary(&[1, 200, b'x']), None, "a cut-off id");
        assert_eq!(Down::from_binary(&[1, 0]), None, "an up kind sent down");
        let pong = Up::Pong {
            free_memory_mb: None,
            low_memory: None,
        };
        assert!(pong.to_binary().is_none());
    }

    #[test]
    fn terminal_control_frames_are_json() {
        let open: Down = serde_json::from_value(json!({ "t": "term.open", "term_id": "trm_1",
            "folder": { "kind": "project", "id": "prj_1", "repo": "api", "url": "https://x/api.git", "base": "HEAD" },
            "cols": 80, "rows": 24 }))
        .unwrap();
        assert!(open.is_term());
        let Down::TermOpen(Open { exec: None, .. }) = open else {
            panic!("no exec when none is sent")
        };
        let ssh: Down = serde_json::from_value(json!({ "t": "term.open", "term_id": "trm_1",
            "folder": { "kind": "home" }, "cols": 80, "rows": 24,
            "exec": { "program": "ssh", "args": ["-i", "key", "--", "web"], "files": [{ "name": "key", "content": "SECRET" }] } }))
        .unwrap();
        let Down::TermOpen(Open {
            exec: Some(exec), ..
        }) = &ssh
        else {
            panic!("an exec")
        };
        assert_eq!(exec.args, ["-i", "key", "--", "web"]);
        assert!(
            !format!("{ssh:?}").contains("SECRET"),
            "file contents never print"
        );
        let signal: Down = serde_json::from_value(
            json!({ "t": "term.signal", "term_id": "trm_1", "signal": "TSTP" }),
        )
        .unwrap();
        assert!(matches!(
            signal,
            Down::TermSignal {
                signal: Signal::Tstp,
                ..
            }
        ));
        let exit: Up = serde_json::from_value(
            json!({ "t": "term.exit", "term_id": "trm_1", "reason": "exited", "code": 3 }),
        )
        .unwrap();
        assert!(matches!(exit, Up::TermExit(Exit { code: Some(3), .. })));
        assert!(
            serde_json::to_string(&Up::TermOutput(Output {
                term_id: "trm_1".to_owned().into(),
                offset: 0,
                data: vec![],
            }))
            .is_err(),
            "terminal bytes never go out as JSON"
        );
    }
}
