//! Terminals as the REST API, the event log and the attach WebSocket show them. A terminal's
//! output is never in any of these bodies: it only crosses the attach WebSocket.
//!
//! Attach (`GET /api/terminals/{id}/attach?after=<offset>`), both ways:
//! - binary, Core → app: [`OFFSET_LEN`] bytes of big-endian absolute offset, then the output
//!   bytes that start there ([`output_frame`], [`read_output_frame`]);
//! - binary, app → Core: typed bytes, at most [`MAX_INPUT_FRAME`] per frame and
//!   [`MAX_INPUT_RATE`] bytes a second (Core paces a faster sender); an empty one is ignored;
//! - text: [`AttachEvent`] from Core, [`AttachControl`] from the app, as JSON.
//!
//! Every attach goes in this order: `size`, then `reset` (only when `after` is gone), then the
//! replayed bytes (history: never answer terminal queries from them), then `live`, then live
//! bytes.

use jiff::Timestamp;
use serde::{Deserialize, Serialize};

use crate::ids::{DeviceId, HostId, ProjectId, SessionId, TerminalId};

/// The most bytes one input frame may carry; a bigger one closes the socket (1009).
pub const MAX_INPUT_FRAME: usize = 64 * 1024;
/// Input bytes a second, per attached socket.
pub const MAX_INPUT_RATE: usize = 256 * 1024;
/// The bytes of offset before each output frame's data.
pub const OFFSET_LEN: usize = 8;
/// The widest or tallest terminal, in cells.
pub const MAX_CELLS: u16 = 1000;
/// Close code: this viewer fell behind and was dropped; attach again with `?after=`.
pub const CLOSE_BEHIND: u16 = 4001;
/// Close code: the machine went offline; attach again once it is back.
pub const CLOSE_OFFLINE: u16 = 4002;

/// Where a terminal opens.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum TerminalFolder {
    /// The machine user's home folder.
    Home,
    /// A checkout of one of a project's repos (the first when `repo` is absent).
    Project {
        /// The project.
        id: ProjectId,
        /// The repo, by name in the project.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        repo: Option<String>,
    },
    /// An AI session's folder (one repo's worktree in it, across repos).
    Session {
        /// The session; it must run on the terminal's machine.
        id: SessionId,
        /// One of its repos, by name.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        repo: Option<String>,
    },
    /// A kind this build does not know.
    #[serde(other)]
    Unknown,
}

/// Where a terminal is in its life.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TerminalState {
    /// Its shell runs on a linked machine.
    Running,
    /// Its machine's link is down; it comes back as running, or ends as machine_restarted.
    MachineOffline,
    /// Over; see `reason`.
    Ended,
    /// A state this build does not know, kept as sent.
    #[serde(untagged)]
    Unknown(String),
}

/// Why a terminal ended.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum EndReason {
    /// Its shell exited: see `exit_code` or `signal`.
    Exited,
    /// Someone ended it.
    Ended,
    /// Unwatched and idle past its warning (`closes_at`).
    Idle,
    /// Its machine restarted, which ends every terminal on it.
    MachineRestarted,
    /// Its machine was removed from Core.
    MachineRemoved,
    /// It couldn't start: see `error`.
    Failed,
    /// A reason this build does not know, kept as sent.
    #[serde(untagged)]
    Unknown(String),
}

/// A terminal (`GET /api/terminals`, and the `terminal.*` events without `last_line`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Terminal {
    /// Its id.
    pub id: TerminalId,
    /// The machine it runs on.
    pub runner_id: DeviceId,
    /// Where it opened.
    pub folder: TerminalFolder,
    /// Its name as stored: the folder's label (Home, the project and repo, or the session's
    /// title), or the one a person gave it.
    pub title: String,
    /// The title its shell set (OSC 0/2), for a terminal no one renamed: show it over `title`.
    /// Only in REST answers (live in `GET /terminals/lines`); never stored or in events.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub shell_title: Option<String>,
    /// Running, machine offline or ended.
    pub state: TerminalState,
    /// The last line it printed, without colours; only in REST answers, live in
    /// `GET /terminals/lines`. Never stored.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_line: Option<String>,
    /// Why it ended.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason: Option<EndReason>,
    /// The shell's exit code, when it exited.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub exit_code: Option<i32>,
    /// The signal that killed the shell, like `KILL`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub signal: Option<String>,
    /// Why it couldn't start, for a person.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
    /// Idle and unwatched: it closes at this time unless someone attaches or types.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub closes_at: Option<Timestamp>,
    /// When it opened.
    pub created_at: Timestamp,
    /// When it last changed.
    pub updated_at: Timestamp,
    /// When it ended; Core removes it an hour later.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ended_at: Option<Timestamp>,
    /// Its folder on the machine, once the machine opened it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    /// A job is stopped and the shell has the terminal back (see [`TerminalLine::paused`]).
    /// Only in REST answers, never stored or in events.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub paused: bool,
    /// The host it is an `ssh` session to (`POST /hosts/{id}/connect`); its folder is `home`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub host_id: Option<HostId>,
}

/// One line of `GET /api/terminals/lines` (SSE `terminal.line`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TerminalLine {
    /// The terminal.
    pub id: TerminalId,
    /// Its last non-empty printed line, without colours or escapes, when it has one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    /// The title its shell set (OSC 0 or 2) for an unrenamed terminal, when it set one: show it
    /// over [`Terminal::title`]. Never stored.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub shell_title: Option<String>,
    /// A job of its shell is stopped (⌃Z) and the shell has the terminal back: show Paused and
    /// offer Resume. Never stored.
    #[serde(default)]
    pub paused: bool,
    /// The CPU its processes use, in percent of one core, when its machine says. Never stored.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cpu: Option<u32>,
    /// Their memory in use in MB, when its machine says. Never stored.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub memory_mb: Option<u32>,
    /// When it last printed, since Core started relaying it. Never stored.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub output_at: Option<Timestamp>,
}

/// A text frame from Core on the attach socket.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "t", rename_all = "snake_case")]
pub enum AttachEvent {
    /// Clear the screen: the bytes asked for are gone, and what follows is the whole ring,
    /// starting at `offset`.
    Reset {
        /// Where the next output frame starts.
        offset: u64,
    },
    /// The terminal's size now; sent on attach and whenever it changes. `mine`: this socket
    /// set it (else "Sized by another device").
    Size {
        /// Columns.
        cols: u16,
        /// Rows.
        rows: u16,
        /// This socket's size is the one in use.
        mine: bool,
    },
    /// The replay is over: bytes from `offset` on are live, and may be answered.
    Live {
        /// Where live output starts (the end of the replay).
        offset: u64,
    },
    /// The terminal ended; Core closes the socket (1000) after this.
    Exit {
        /// Why.
        reason: EndReason,
        /// The shell's exit code.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        code: Option<i32>,
        /// The signal that killed the shell.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        signal: Option<String>,
        /// Why it couldn't start, for `failed`.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        error: Option<String>,
    },
    /// A frame this build does not know.
    #[serde(other)]
    Unknown,
}

/// A text frame from the app on the attach socket.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "t", rename_all = "snake_case")]
pub enum AttachControl {
    /// This screen's size. It applies at once when this socket sets the size (it typed or
    /// claimed last, or no attached socket sets it); otherwise when it next types or claims.
    Resize {
        /// Columns, 1 to [`MAX_CELLS`].
        cols: u16,
        /// Rows, 1 to [`MAX_CELLS`].
        rows: u16,
    },
    /// This socket sets the size from now on ("Take it back"), with its last `resize`.
    Claim,
    /// A frame this build does not know.
    #[serde(other)]
    Unknown,
}

/// An output frame for the attach socket: `offset` (big-endian) then `data`.
#[must_use]
pub fn output_frame(offset: u64, data: &[u8]) -> Vec<u8> {
    let mut frame = Vec::with_capacity(OFFSET_LEN + data.len());
    frame.extend_from_slice(&offset.to_be_bytes());
    frame.extend_from_slice(data);
    frame
}

/// Reads an [`output_frame`]: its offset and data.
#[must_use]
pub fn read_output_frame(frame: &[u8]) -> Option<(u64, &[u8])> {
    let (offset, data) = frame.split_first_chunk::<OFFSET_LEN>()?;
    Some((u64::from_be_bytes(*offset), data))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn folders_and_frames_match_the_contract() {
        let folder: TerminalFolder =
            serde_json::from_value(json!({ "kind": "session", "id": "ses_1", "repo": "api" }))
                .unwrap();
        assert!(matches!(
            folder,
            TerminalFolder::Session { repo: Some(_), .. }
        ));
        let home = serde_json::to_value(TerminalFolder::Home).unwrap();
        assert_eq!(home, json!({ "kind": "home" }));
        let newer: TerminalFolder = serde_json::from_value(json!({ "kind": "ssh" })).unwrap();
        assert_eq!(newer, TerminalFolder::Unknown);

        let size = AttachEvent::Size {
            cols: 80,
            rows: 24,
            mine: true,
        };
        let text = serde_json::to_value(&size).unwrap();
        assert_eq!(
            text,
            json!({ "t": "size", "cols": 80, "rows": 24, "mine": true })
        );
        let resize: AttachControl =
            serde_json::from_value(json!({ "t": "resize", "cols": 100, "rows": 30 })).unwrap();
        assert_eq!(
            resize,
            AttachControl::Resize {
                cols: 100,
                rows: 30
            }
        );
        let claim: AttachControl = serde_json::from_value(json!({ "t": "claim" })).unwrap();
        assert_eq!(claim, AttachControl::Claim);
        let live = serde_json::to_value(AttachEvent::Live { offset: 9 }).unwrap();
        assert_eq!(live, json!({ "t": "live", "offset": 9 }));

        let frame = output_frame(1 << 40, b"hi");
        assert_eq!(read_output_frame(&frame), Some((1 << 40, &b"hi"[..])));
        assert_eq!(read_output_frame(b"short"), None);
    }
}
