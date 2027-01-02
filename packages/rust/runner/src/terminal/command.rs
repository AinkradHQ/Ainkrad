//! How a terminal's program starts: its command line and the environment it may see.

use std::path::{Path, PathBuf};

use ainkrad_protocol::ids::TerminalId;
use ainkrad_protocol::link::Down;
use portable_pty::{CommandBuilder, PtySize};

use super::{Inner, Terminals};

/// Variables a shell inherits from the machine; everything else (tokens included) stays out.
const ALLOWED_ENV: &[&str] = &[
    "HOME",
    "USER",
    "LOGNAME",
    "PATH",
    "LANG",
    "TMPDIR",
    "TZ",
    "SSH_AUTH_SOCK",
];
/// Variable prefixes a shell inherits.
const ALLOWED_PREFIXES: &[&str] = &["LC_", "XDG_"];

impl Terminals {
    /// The machine user's shell: `$SHELL`, else `/bin/sh`.
    pub fn login_shell() -> PathBuf {
        std::env::var_os("SHELL").map_or_else(|| "/bin/sh".into(), PathBuf::from)
    }
}

impl Inner {
    /// `program args` in `cwd`, with the allow-listed environment.
    pub(super) fn command(&self, program: &Path, args: &[String], cwd: &Path) -> CommandBuilder {
        let mut command = CommandBuilder::new(program);
        command.args(args);
        command.cwd(cwd);
        command.env_clear();
        for (key, value) in std::env::vars_os() {
            let name = key.to_string_lossy();
            if ALLOWED_ENV.contains(&name.as_ref())
                || ALLOWED_PREFIXES.iter().any(|p| name.starts_with(p))
            {
                command.env(&key, value);
            }
        }
        // What the machine installed itself (`tools`) comes first.
        command.env("PATH", crate::tools::path());
        command.env("SHELL", &self.shell);
        command.env("TERM", "xterm-256color");
        command.env("COLORTERM", "truecolor");
        command
    }
}

pub(super) fn pty_error(error: impl std::fmt::Display) -> String {
    format!("Couldn't open a terminal: {error}")
}

pub(super) fn size(cols: u16, rows: u16) -> PtySize {
    PtySize {
        rows,
        cols,
        pixel_width: 0,
        pixel_height: 0,
    }
}

/// The terminal a frame is for.
pub(super) fn target(frame: &Down) -> Option<&TerminalId> {
    match frame {
        Down::TermInput(input) => Some(&input.term_id),
        Down::TermResize(resize) => Some(&resize.term_id),
        Down::TermSignal { term_id, .. } | Down::TermClose { term_id } => Some(term_id),
        Down::TermAttach(attach) => Some(&attach.term_id),
        _ => None,
    }
}
