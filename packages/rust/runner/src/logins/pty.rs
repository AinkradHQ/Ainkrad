//! Running an agent's login on a pseudo-terminal, for an app with no terminal
//! ([`super::capture_value_on_pty`]): it spots where to log in and when to paste a code.

use std::fs;
use std::io::{Read, Write};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{Child, Command, ExitStatus};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering::SeqCst};
use std::sync::{Arc, LazyLock, Mutex, PoisonError};

use regex::Regex;

use super::capture::{Captured, Prompt, captured, finished};
use crate::state::LoginConfig;
use crate::text::plain;
use crate::{Error, Result};

/// Runs the login on a pseudo-terminal, reading everything it prints to spot [`Prompt`]s and
/// the token. A terminal this wide never wraps a long login address or token.
pub(super) fn run_on_pty(
    login: &LoginConfig,
    program: &str,
    args: &[String],
    folder: &Path,
    on: impl FnMut(Prompt) -> Option<String> + Send + 'static,
) -> Result<Captured> {
    let on = Arc::new(Mutex::new(on));
    let ask = |prompt| (on.lock().unwrap_or_else(PoisonError::into_inner))(prompt);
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
        .envs(&login.env)
        .env("PATH", crate::tools::path())
        .stdin(tty.try_clone().map_err(pty)?)
        .stdout(tty.try_clone().map_err(pty)?)
        .stderr(tty);
    for home in login.homes() {
        command.env(home, folder);
    }
    // Its own process group, so stopping it stops whatever it started too.
    command.process_group(0);
    let mut child = command
        .spawn()
        .map_err(|e| Error::Login(format!("`{program}` didn't start: {e}. Is it installed?")))?;
    // Only the child holds the terminal now, so reading ends when it exits.
    drop(command);
    // Only now, so a login that never started leaves no handler swallowing SIGTERM.
    // Dropped when this returns, once the child is reaped.
    let _watch = match watch_stops(child.id(), folder) {
        Ok(watch) => watch,
        Err(e) => {
            stop(child.id());
            let _ = child.wait();
            return Err(pty(e));
        }
    };
    let mut master = fs::File::from(master);
    // What the terminal shows, for the prompts and then the token and email; `raw` holds the
    // end of a chunk that may finish in the next one (a split character or escape).
    let (mut text, mut raw) = (String::new(), Vec::new());
    // Each is asked once: a terminal UI draws its screen again and again. `typed_at`: where the
    // text stood when the code was typed, so only what follows can say it was refused.
    let (mut opened, mut answered, mut typed_at, mut shown) = (false, false, 0, false);
    let mut chunk = [0u8; 4096];
    // The token on screen is the end, whether or not it exits: Claude Code's own browser sign-in shows it and then
    // waits for a key, so the login sat at "Paste the code" after the browser said it was done (2026-12-25 walk).
    let token = login
        .token_pattern
        .as_deref()
        .and_then(|p| Regex::new(p).ok());
    let cancelled = Arc::new(AtomicBool::new(false));
    let reaped = Arc::new(Mutex::new(false));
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
        // A screen that stays open once signed in (Gemini's): done when its file is written.
        if let Some(done) = &login.done_when
            && fs::metadata(folder.join(done)).is_ok_and(|file| file.len() > 0)
        {
            // ponytail: a short wait for the write to land; read the file's whole JSON if one is ever cut.
            std::thread::sleep(std::time::Duration::from_millis(500));
            stop(child.id());
            let _ = reap(&mut child, &reaped);
            return captured(login, &text, folder);
        }
        // Only once a line ends after it: a token split across two reads would be cut short.
        if let Some(token) = &token
            && token
                .find(&text)
                .is_some_and(|found| text[found.end()..].contains('\n'))
        {
            stop(child.id());
            let _ = reap(&mut child, &reaped);
            return captured(login, &text, folder);
        }
        if answered {
            // A refused code waits for Enter to start over: stop there and say why.
            if let Some(why) = refused(&text[typed_at..]) {
                stop(child.id());
                let _ = reap(&mut child, &reaped);
                return Err(Error::Login(why));
            }
            continue;
        }
        // Before the browser opens, so the code is on the sheet when the page asks for it.
        if !shown && let Some(code) = device_code(&text) {
            shown = true;
            ask(Prompt::Device(code));
        }
        if !opened && let Some(url) = first_url(&text) {
            opened = true;
            ask(Prompt::Open(url));
        }
        if !answered && CODE_PROMPT.is_match(&text) {
            answered = true;
            typed_at = text.len();
            // Asked on its own thread: the code comes from stdin, and waiting there stopped this loop reading, so the
            // agent froze writing its screen and a sign-in that needed no code never finished (2026-12-25 walk).
            let (on, pid, stopped) = (Arc::clone(&on), child.id(), Arc::clone(&cancelled));
            let reaped = Arc::clone(&reaped);
            let mut writer = master.try_clone().map_err(pty)?;
            std::thread::spawn(move || {
                match (on.lock().unwrap_or_else(PoisonError::into_inner))(Prompt::Code) {
                    Some(code) => {
                        let _ = type_line(&mut writer, code.trim());
                    }
                    // Cancelled: the agent stops, and the login ends as not finished.
                    None => {
                        stopped.store(true, SeqCst);
                        // Held while stopping, so the child can't be reaped (and its pid reused) in between.
                        let reaped = reaped.lock().unwrap_or_else(PoisonError::into_inner);
                        if !*reaped {
                            stop(pid);
                        }
                    }
                }
            });
        }
    }
    let status =
        reap(&mut child, &reaped).map_err(|e| Error::Login(format!("`{program}` failed: {e}")))?;
    if cancelled.load(SeqCst) {
        return Err(Error::Login("The login was cancelled.".into()));
    }
    text.push_str(&plain(&String::from_utf8_lossy(&raw)));
    finished(login, program, status, &text, folder)
}

/// Asks to paste a code, in any case: "Paste code here:", "paste the authorization code", Gemini's
/// "Enter the authorization code:".
#[allow(
    clippy::expect_used,
    reason = "a constant pattern; the login tests compile it"
)]
static CODE_PROMPT: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)paste[^\n]*code|enter the authorization code").expect("a valid pattern")
});

/// A login that offers to start over: the code was refused. Claude Code: "✘ OAuth error: That
/// code wasn't accepted. … Press Enter to retry" (the spaces it moves the cursor over are gone).
#[allow(
    clippy::expect_used,
    reason = "a constant pattern; the login tests compile it"
)]
static REFUSED: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?is)(?:error:\s*(?P<why>.*?)\s*)?press\s*enter\s*to\s*(?:retry|try\s*again)")
        .expect("a valid pattern")
});

/// Why the agent refused the code, in its words, once it offers to start over.
fn refused(after_code: &str) -> Option<String> {
    let found = REFUSED.captures(after_code)?;
    let why = found.name("why").map_or("", |why| why.as_str().trim());
    Some(if why.is_empty() || why.len() > 300 {
        "The code wasn't accepted. Try again, and copy the whole code.".to_owned()
    } else {
        why.to_owned()
    })
}

/// A one-time code to type in the browser, under the line that asks for it. Codex: "Enter this
/// one-time code (expires in 15 minutes)", then the code on its own line; OpenCode: "Enter code:
/// XXXX-XXXX" on one.
#[allow(
    clippy::expect_used,
    reason = "a constant pattern; the login tests compile it"
)]
static DEVICE_CODE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)enter (?:(?:this|the)[^\n]*code[^\n]*\n\s*|code:\s*)(?-i:([A-Z0-9]{4,5}-[A-Z0-9]{4,5}))\s")
        .expect("a valid pattern")
});

/// The device code, once all of it has been printed.
fn device_code(text: &str) -> Option<String> {
    Some(DEVICE_CODE.captures(text)?.get(1)?.as_str().to_owned())
}

/// A web address.
#[allow(
    clippy::expect_used,
    reason = "a constant pattern; the login tests compile it"
)]
static URL: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r#"https://[^\s"'<>]+"#).expect("a valid pattern"));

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

/// Kills the login's process group.
/// Waits for the child, after marking it reaped: from then its pid may be another process's, so
/// the code thread must not stop it.
fn reap(child: &mut Child, reaped: &Mutex<bool>) -> std::io::Result<ExitStatus> {
    *reaped.lock().unwrap_or_else(PoisonError::into_inner) = true;
    child.wait()
}

fn stop(pid: u32) {
    let group = i32::try_from(pid).ok().and_then(crate::terminal::positive);
    if let Some(group) = group {
        let _ = rustix::process::kill_process_group(group, rustix::process::Signal::KILL);
    }
}

/// The watch over a running login. Dropped when the login is over, on every path: if a stop
/// signal arrived by then, it waits for the watcher to clean up and exit instead of returning.
struct Watch {
    running: Arc<AtomicBool>,
    code: Arc<AtomicUsize>,
}

impl Drop for Watch {
    fn drop(&mut self) {
        while self.code.load(SeqCst) != 0 {
            std::thread::park();
        }
        self.running.store(false, SeqCst);
    }
}

/// When the app stops this command (SIGTERM, SIGHUP, or Ctrl-C), stops the login `pid` if it
/// still runs, removes `scratch`, which may hold a token by then, and exits as the signal says
/// (143, 129, 130). Only the watcher thread exits for a signal, so nothing cuts the cleanup short.
fn watch_stops(pid: u32, scratch: &Path) -> std::io::Result<Watch> {
    use signal_hook::consts::{SIGHUP, SIGINT, SIGTERM};
    // The exit code of the signal that arrived (0: none yet). Written inside the signal handler,
    // so whatever the login does next because of that stop (its input closes, its agent dies)
    // already sees it.
    let code = Arc::new(AtomicUsize::new(0));
    for (signal, exit) in [(SIGTERM, 143), (SIGHUP, 129), (SIGINT, 130)] {
        signal_hook::flag::register_usize(signal, Arc::clone(&code), exit)?;
    }
    // After the flags: the watcher wakes with the code already set.
    let mut signals = signal_hook::iterator::Signals::new([SIGTERM, SIGHUP, SIGINT])?;
    let running = Arc::new(AtomicBool::new(true));
    let watch = Watch {
        running: Arc::clone(&running),
        code: Arc::clone(&code),
    };
    let scratch = scratch.to_owned();
    std::thread::spawn(move || {
        if signals.forever().next().is_none() {
            return;
        }
        if running.load(SeqCst) {
            stop(pid);
        }
        let _ = fs::remove_dir_all(&scratch);
        std::process::exit(i32::try_from(code.load(SeqCst)).unwrap_or(1));
    });
    Ok(watch)
}

/// Types `line`, then Enter on its own. A terminal UI built on Ink (Claude Code's) reads one chunk
/// with text and `\r` as a paste, so an Enter sent with the code never submitted it: the login sat at
/// "Paste code here" (2026-12-25 walk).
fn type_line(terminal: &mut impl Write, line: &str) -> std::io::Result<()> {
    terminal.write_all(line.as_bytes())?;
    terminal.flush()?;
    // ponytail: a fixed pause for the UI to take the paste; a slow machine may need longer.
    std::thread::sleep(std::time::Duration::from_millis(300));
    terminal.write_all(b"\r")?;
    terminal.flush()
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
    }

    #[test]
    fn a_device_code_is_read_once_it_is_whole() {
        // What Codex 0.166 prints, with a made-up code.
        let screen = "1. Open this link in your browser and sign in to your account\n   \
            https://auth.openai.com/codex/device\n\n2. Enter this one-time code (expires in 15 minutes)\n   ";
        assert_eq!(
            device_code(&format!("{screen}AB12-CD34E\n\nContinue")).as_deref(),
            Some("AB12-CD34E")
        );
        assert_eq!(device_code(&format!("{screen}AB12-CD")), None);
        assert_eq!(device_code("Paste code here if prompted >"), None);
        // OpenCode 2.2's sign-ins, on one line.
        assert_eq!(
            device_code(
                "│\n●  Enter code: WXYZ-9876\n│\n●  https://auth.openai.com/codex/device\n"
            )
            .as_deref(),
            Some("WXYZ-9876")
        );
    }

    #[test]
    fn a_refused_code_says_why_in_the_agents_words() {
        // What Claude Code 2.1 shows after a wrong code, as the terminal leaves it.
        let screen = " · Finishing sign-i… ✢ ✳ ✘OAuth error: That code wasn't accepted. It may be \
            expired. Sign in again to get a new code. PressEnter toretry";
        assert_eq!(
            refused(screen).as_deref(),
            Some("That code wasn't accepted. It may be expired. Sign in again to get a new code.")
        );
        assert!(
            refused("Press Enter to retry")
                .unwrap()
                .contains("wasn't accepted")
        );
        assert_eq!(refused(" · Finishing sign-in…"), None);
    }
}
