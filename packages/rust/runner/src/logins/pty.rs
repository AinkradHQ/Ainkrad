//! Running an agent's login on a pseudo-terminal, for an app with no terminal
//! ([`super::capture_value_on_pty`]): it spots where to log in and when to paste a code.

use std::fs;
use std::io::{Read, Write};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::Command;
use std::sync::LazyLock;

use regex::Regex;

use super::{Captured, Prompt, finished};
use crate::state::LoginConfig;
use crate::{Error, Result};

/// Runs the login on a pseudo-terminal, reading everything it prints to spot [`Prompt`]s and
/// the token. A terminal this wide never wraps a long login address or token.
pub(super) fn run_on_pty(
    login: &LoginConfig,
    program: &str,
    args: &[String],
    folder: &Path,
    mut on: impl FnMut(Prompt) -> Option<String>,
) -> Result<Captured> {
    use rustix::pty::{OpenptFlags, grantpt, openpt, ptsname, unlockpt};
    let pty =
        |e: std::io::Error| Error::Login(format!("Couldn't open a terminal for the login: {e}"));
    let master = openpt(OpenptFlags::RDWR | OpenptFlags::NOCTTY).map_err(|e| pty(e.into()))?;
    rustix::io::fcntl_setfd(&master, rustix::io::FdFlags::CLOEXEC).map_err(|e| pty(e.into()))?;
    grantpt(&master).map_err(|e| pty(e.into()))?;
    unlockpt(&master).map_err(|e| pty(e.into()))?;
    let name = ptsname(&master, Vec::new()).map_err(|e| pty(e.into()))?;
    let tty = fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(std::ffi::OsStr::from_bytes(name.as_bytes()))
        .map_err(pty)?;
    let size = rustix::termios::Winsize {
        ws_row: 50,
        ws_col: 4000,
        ws_xpixel: 0,
        ws_ypixel: 0,
    };
    rustix::termios::tcsetwinsize(&tty, size).map_err(|e| pty(e.into()))?;
    let mut command = Command::new(program);
    command
        .args(args)
        .stdin(tty.try_clone().map_err(pty)?)
        .stdout(tty.try_clone().map_err(pty)?)
        .stderr(tty);
    if let Some(home) = &login.home_env {
        command.env(home, folder);
    }
    // Its own process group, so stopping it stops whatever it started too.
    command.process_group(0);
    // Listening before it starts, so a stop in between isn't missed.
    let signals = Signals::listen().map_err(pty)?;
    let mut child = command
        .spawn()
        .map_err(|e| Error::Login(format!("`{program}` didn't start: {e}. Is it installed?")))?;
    // Only the child holds the terminal now, so reading ends when it exits.
    drop(command);
    // Disarmed when this returns, once the child is reaped.
    let _armed = signals.watch(child.id(), folder);
    let mut master = fs::File::from(master);
    // What the terminal shows, for the prompts and then the token and email; `raw` holds the
    // end of a chunk that may finish in the next one (a split character or escape).
    let (mut text, mut raw) = (String::new(), Vec::new());
    // Each is asked once: a terminal UI draws its screen again and again.
    let (mut opened, mut answered) = (false, false);
    let mut chunk = [0u8; 4096];
    loop {
        let read = match master.read(&mut chunk) {
            Ok(0) => break,
            Ok(read) => read,
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
            // Linux says EIO once the child has closed its end.
            Err(_) => break,
        };
        raw.extend_from_slice(&chunk[..read]);
        let done = shown_part(&raw);
        text.push_str(&plain(&String::from_utf8_lossy(&raw[..done])));
        raw.drain(..done);
        if opened && answered {
            continue;
        }
        if !opened && let Some(url) = first_url(&text) {
            opened = true;
            on(Prompt::Open(url));
        }
        if !answered && CODE_PROMPT.is_match(&text) {
            answered = true;
            let typed = match on(Prompt::Code) {
                Some(code) => master
                    .write_all(format!("{}\r", code.trim()).as_bytes())
                    .map_err(pty),
                None => Err(Error::Login("The login was cancelled.".into())),
            };
            if let Err(error) = typed {
                stop(child.id());
                let _ = child.wait();
                return Err(error);
            }
        }
    }
    let status = child
        .wait()
        .map_err(|e| Error::Login(format!("`{program}` failed: {e}")))?;
    // A stop signal ended it: the reading above stops as soon as the agent dies, which can be
    // before the watcher's own exit, so this path exits as the signal says too.
    Signals::exit_if_stopped(folder);
    text.push_str(&plain(&String::from_utf8_lossy(&raw)));
    finished(login, program, status, &text, folder)
}

/// Asks to paste a code, in any case: "Paste code here:", "paste the authorization code".
#[allow(
    clippy::expect_used,
    reason = "a constant pattern; the login tests compile it"
)]
static CODE_PROMPT: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)paste[^\n]*code").expect("a valid pattern"));

/// A web address.
#[allow(
    clippy::expect_used,
    reason = "a constant pattern; the login tests compile it"
)]
static URL: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r#"https://[^\s"'<>]+"#).expect("a valid pattern"));

/// What a terminal draws but doesn't show as text: CSI (colours, cursor moves), OSC (titles,
/// links), DCS/SOS/PM/APC strings, every other escape (keypad `ESC =`, charsets `ESC ( B`), and
/// control characters other than newline and tab.
#[allow(
    clippy::expect_used,
    reason = "a constant pattern; the login tests compile it"
)]
static ESCAPES: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(concat!(
        r"\x1b\[[0-?]*[ -/]*[@-~]",
        r"|\x1b\][^\x07\x1b]*(\x07|\x1b\\)?",
        r"|\x1b[PX^_][^\x1b]*(\x1b\\)?",
        r"|\x1b[ -/]*[0-~]",
        r"|[\x00-\x08\x0b-\x1a\x1c-\x1f\x7f]",
    ))
    .expect("a valid pattern")
});

/// A whole escape at the start of the text, to tell one cut off at the end of a chunk.
#[allow(
    clippy::expect_used,
    reason = "a constant pattern; the login tests compile it"
)]
static WHOLE_ESCAPE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^(?:\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[@-Z\\^_])")
        .expect("a valid pattern")
});

/// How much of `raw` can be shown now: all of it, except a character or an escape that the next
/// chunk finishes.
fn shown_part(raw: &[u8]) -> usize {
    let whole = match std::str::from_utf8(raw) {
        Ok(text) => text.len(),
        Err(cut) if cut.error_len().is_none() => cut.valid_up_to(),
        Err(_) => return raw.len(),
    };
    let text = String::from_utf8_lossy(&raw[..whole]);
    match text.rfind('\x1b') {
        Some(at) if text.len() - at < 256 && !WHOLE_ESCAPE.is_match(&text[at..]) => at,
        _ => whole,
    }
}

/// The first whole `https://` address: one still being printed (at the very end) waits.
fn first_url(text: &str) -> Option<String> {
    URL.find(text)
        .filter(|url| url.end() < text.len())
        .map(|url| url.as_str().to_owned())
}

/// What a terminal shows of `text`.
pub(crate) fn plain(text: &str) -> String {
    ESCAPES.replace_all(text, "").into_owned()
}

/// Kills the login's process group.
fn stop(pid: u32) {
    let group = i32::try_from(pid)
        .ok()
        .and_then(rustix::process::Pid::from_raw);
    if let Some(group) = group {
        let _ = rustix::process::kill_process_group(group, rustix::process::Signal::KILL);
    }
}

/// The signals that stop this command, listened to before the login starts.
struct Signals {
    runtime: tokio::runtime::Runtime,
    term: tokio::signal::unix::Signal,
    hup: tokio::signal::unix::Signal,
    int: tokio::signal::unix::Signal,
}

/// The exit code of the stop signal that arrived (0: none yet).
static STOPPED: std::sync::atomic::AtomicI32 = std::sync::atomic::AtomicI32::new(0);

/// Disarms the watch when dropped: the login is over.
struct Armed(std::sync::Arc<std::sync::atomic::AtomicBool>);

impl Drop for Armed {
    fn drop(&mut self) {
        self.0.store(false, std::sync::atomic::Ordering::SeqCst);
    }
}

impl Signals {
    fn listen() -> std::io::Result<Self> {
        use tokio::signal::unix::{SignalKind, signal};
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_io()
            .build()?;
        let _inside = runtime.enter();
        Ok(Self {
            term: signal(SignalKind::terminate())?,
            hup: signal(SignalKind::hangup())?,
            int: signal(SignalKind::interrupt())?,
            runtime,
        })
    }

    /// When the app stops this command (SIGTERM, SIGHUP, or Ctrl-C) while armed, stops the login
    /// `pid` and removes `scratch`, which may hold a token by then. Either way the command then
    /// exits as the signal says (143, 129, 130).
    fn watch(self, pid: u32, scratch: &Path) -> Armed {
        let armed = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(true));
        let watching = std::sync::Arc::clone(&armed);
        let scratch = scratch.to_owned();
        let Self {
            runtime,
            mut term,
            mut hup,
            mut int,
        } = self;
        std::thread::spawn(move || {
            let code = runtime.block_on(async {
                tokio::select! {
                    _ = term.recv() => 143,
                    _ = hup.recv() => 129,
                    _ = int.recv() => 130,
                }
            });
            // Recorded first, so the login's own path exits with this code if it gets there first.
            STOPPED.store(code, std::sync::atomic::Ordering::SeqCst);
            if watching.load(std::sync::atomic::Ordering::SeqCst) {
                stop(pid);
                let _ = fs::remove_dir_all(&scratch);
            }
            std::process::exit(code);
        });
        Armed(armed)
    }

    /// Exits as the stop signal says when one arrived, after removing `scratch`.
    fn exit_if_stopped(scratch: &Path) {
        let code = STOPPED.load(std::sync::atomic::Ordering::SeqCst);
        if code != 0 {
            let _ = fs::remove_dir_all(scratch);
            std::process::exit(code);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_cut_off_character_or_escape_waits_for_the_next_chunk() {
        assert_eq!(shown_part(b"plain text"), 10);
        // "é" is two bytes; only its first arrived.
        assert_eq!(shown_part(b"caf\xc3"), 3);
        assert_eq!(shown_part(b"red \x1b[3"), 4);
        assert_eq!(shown_part(b"red \x1b[31m"), 9);
        assert_eq!(shown_part(b"link \x1b]8;;https://x"), 5);
        assert_eq!(shown_part(b"link \x1b]8;;https://x\x07"), 20);
        // Joined back, a split escape still strips.
        assert_eq!(plain("Paste \x1b[1mcode\x1b[0m:"), "Paste code:");
        // Keypad mode, charsets, a DCS string and stray controls (a powerlevel10k prompt).
        assert_eq!(plain("╰─ ─╯\x1b="), "╰─ ─╯");
        assert_eq!(plain("\x1b(Bok\x1b)0\x0f\x07"), "ok");
        assert_eq!(plain("a\x1bP1$r0m\x1b\\b\r\n\tc"), "ab\n\tc");
    }
}
