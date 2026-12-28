//! Running an agent's own login once, in an empty folder of its own, and keeping what it leaves
//! (a token it prints, files it writes, or OpenCode's exported sign-ins) as the login to store.

use std::collections::BTreeMap;
use std::fs;
use std::io::{BufRead, BufReader};
use std::os::unix::fs::DirBuilderExt;
use std::path::Path;
use std::process::{Command, Stdio};
use std::sync::LazyLock;

use ainkrad_protocol::api::{LoginInfo, LoginValue};
use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use regex::Regex;

use super::pty::run_on_pty;
use super::{is_inside, opencode, private};
use crate::state::{LoginConfig, State};
use crate::{Error, Result};

/// `ainkrad login <agent>` on a joined machine: [`capture_value`], then added on Core as the
/// agent's next account, with the machine's token.
pub fn capture(state: &State, agent: &str, label: Option<&str>) -> Result<LoginInfo> {
    let credentials = state.credentials()?.ok_or(Error::NotJoined)?;
    let scratch = state.dir().join("logins").join(format!(".capture-{agent}"));
    let (value, email) = capture_value(state, agent, &scratch)?;
    crate::join::add_login(&credentials, agent, label.or(email.as_deref()), &value)
}

/// Runs the agent's login command (from `config.toml`, or the default config when this computer
/// isn't a machine) with its home in the empty folder `scratch`, so this computer's own login is
/// never touched. Shows its output and returns what it leaves, with the first email it printed
/// (the account, to label it by). `scratch` is always removed.
pub fn capture_value(state: &State, agent: &str, scratch: &Path) -> Result<Captured> {
    in_scratch(state, agent, scratch, &[], run_capture)
}

/// What a login run by [`capture_value_on_pty`] asks for as it goes.
#[derive(Debug, PartialEq, Eq)]
pub enum Prompt {
    /// The first `https://` address it printed: where to log in.
    Open(String),
    /// It asks to paste a code: answer with the line to type.
    Code,
    /// It shows a one-time code to enter in the browser (a device login, as Codex's).
    Device(String),
}

/// As [`capture_value`], for an app with no terminal: the command runs on a pseudo-terminal (agent
/// CLIs often need one), nothing it prints is shown, and `on` hears each [`Prompt`]. For
/// [`Prompt::Code`] it returns the line to type, or `None` to give up; it is asked on its own thread, so it may
/// block (on stdin) while the login goes on and even finishes without a code (Claude Code's browser sign-in). `extra` goes after the login
/// command's own arguments (OpenCode's provider, `--method` and `--answer`).
pub fn capture_value_on_pty(
    state: &State,
    agent: &str,
    scratch: &Path,
    extra: &[String],
    on: impl FnMut(Prompt) -> Option<String> + Send + 'static,
) -> Result<Captured> {
    in_scratch(
        state,
        agent,
        scratch,
        extra,
        |login, program, args, folder| run_on_pty(login, program, args, folder, on),
    )
}

/// Reads the agent's login section, makes `scratch` empty, runs `run` with its home there, and
/// removes `scratch` afterwards.
fn in_scratch(
    state: &State,
    agent: &str,
    scratch: &Path,
    extra: &[String],
    run: impl FnOnce(&LoginConfig, &str, &[String], &Path) -> Result<Captured>,
) -> Result<Captured> {
    let config = state.config()?;
    let login = config
        .agents
        .get(agent)
        .and_then(|a| a.login.clone())
        .ok_or_else(|| {
            Error::Login(format!(
                "There's no login for `{agent}`: config.toml has no [agents.{agent}.login] section."
            ))
        })?;
    let (program, args) = login.command.split_first().ok_or_else(|| {
        Error::Login(format!(
            "`{agent}` logs in with an API key: add one in the app, under Settings → Logins."
        ))
    })?;
    let _ = fs::remove_dir_all(scratch);
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(scratch)
        .map_err(|source| Error::Io {
            path: scratch.to_owned(),
            source,
        })?;
    if let Some(path) = login.done_when.as_deref().filter(|path| !is_inside(path)) {
        return Err(Error::Login(format!(
            "done_when leaves the login folder: {path}"
        )));
    }
    if let Some(path) = login
        .files
        .iter()
        .find(|path| !is_inside(path.trim_end_matches('*')))
    {
        return Err(Error::Login(format!(
            "A login file leaves the login folder: {path}"
        )));
    }
    let mut args = args.to_vec();
    args.extend_from_slice(extra);
    // On OpenCode's background service the sign-in would land in the person's own database.
    if login.opencode_store && !args.iter().any(|a| a == "--standalone") {
        args.push("--standalone".into());
    }
    let value = seed(&login, scratch).and_then(|()| run(&login, program, &args, scratch));
    let _ = fs::remove_dir_all(scratch);
    value
}

/// Writes the login's `seed` files (settings it reads) into its empty folder.
fn seed(login: &LoginConfig, folder: &Path) -> Result<()> {
    for (path, content) in &login.seed {
        if !is_inside(path) {
            return Err(Error::Login(format!(
                "A seed file leaves the login folder: {path}"
            )));
        }
        let file = folder.join(path);
        let io = |source| Error::Io {
            path: file.clone(),
            source,
        };
        if let Some(parent) = file.parent() {
            fs::DirBuilder::new()
                .recursive(true)
                .mode(0o700)
                .create(parent)
                .map_err(io)?;
        }
        private(&file, content.as_bytes()).map_err(io)?;
    }
    Ok(())
}

fn run_capture(
    login: &LoginConfig,
    program: &str,
    args: &[String],
    folder: &Path,
) -> Result<Captured> {
    let mut command = Command::new(program);
    command
        .args(args)
        .envs(&login.env)
        .env("PATH", crate::tools::path())
        .stdin(Stdio::inherit())
        .stderr(Stdio::inherit())
        .stdout(Stdio::piped());
    for home in login.homes() {
        command.env(home, folder);
    }
    let mut child = command
        .spawn()
        .map_err(|e| Error::Login(format!("`{program}` didn't start: {e}. Is it installed?")))?;
    // Shown as it comes (it says where to log in), and kept to find the token.
    let mut printed = String::new();
    if let Some(stdout) = child.stdout.take() {
        for line in BufReader::new(stdout)
            .lines()
            .map_while(std::result::Result::ok)
        {
            println!("{line}");
            printed.push_str(&line);
            printed.push('\n');
        }
    }
    let status = child
        .wait()
        .map_err(|e| Error::Login(format!("`{program}` failed: {e}")))?;
    finished(login, program, status, &printed, folder)
}

/// An email address.
#[allow(
    clippy::expect_used,
    reason = "a constant pattern; the login tests compile it"
)]
static EMAIL: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}")
        .expect("a valid pattern")
});

/// What a login left, and the first email it printed: most say which account logged in.
pub type Captured = (LoginValue, Option<String>);

/// What a finished login leaves: the token it printed and the files it wrote.
pub(super) fn finished(
    login: &LoginConfig,
    program: &str,
    status: std::process::ExitStatus,
    printed: &str,
    folder: &Path,
) -> Result<Captured> {
    if !status.success() {
        return Err(Error::Login(format!(
            "`{program}` didn't finish the login ({status})."
        )));
    }
    captured(login, printed, folder)
}

/// `pattern`'s files in `folder`: the path itself, or with a trailing `*`, every file in its folder
/// whose name starts so (agy names its token file differently from version to version).
fn matching(folder: &Path, pattern: &str) -> Vec<String> {
    let Some(prefix) = pattern.strip_suffix('*') else {
        return vec![pattern.to_owned()];
    };
    let (dir, start) = prefix.rsplit_once('/').unwrap_or(("", prefix));
    let Ok(entries) = fs::read_dir(folder.join(dir)) else {
        return vec![];
    };
    let mut found: Vec<String> = entries
        .filter_map(std::result::Result::ok)
        .filter(|entry| entry.file_type().is_ok_and(|kind| kind.is_file()))
        .filter_map(|entry| entry.file_name().into_string().ok())
        .filter(|name| name.starts_with(start))
        .map(|name| {
            if dir.is_empty() {
                name
            } else {
                format!("{dir}/{name}")
            }
        })
        .collect();
    found.sort();
    found
}

/// What a finished login left: the token it printed and the files it wrote.
pub(super) fn captured(login: &LoginConfig, printed: &str, folder: &Path) -> Result<Captured> {
    let email = EMAIL.find(printed).map(|found| found.as_str().to_owned());
    if login.opencode_store {
        let program = login.command.first().map_or("opencode", String::as_str);
        return Ok((opencode::captured(program, folder)?, email));
    }
    let mut env = BTreeMap::new();
    if let (Some(name), Some(pattern)) = (&login.token_env, &login.token_pattern) {
        let pattern = Regex::new(pattern)
            .map_err(|e| Error::Login(format!("token_pattern isn't a pattern: {e}")))?;
        let token = pattern
            .find(printed)
            .ok_or_else(|| Error::Login("The login finished, but printed no token.".into()))?;
        env.insert(name.clone(), token.as_str().to_owned());
    }
    let mut files = BTreeMap::new();
    for pattern in &login.files {
        let found = matching(folder, pattern);
        if found.is_empty() {
            return Err(Error::Login(format!(
                "The login finished, but left no {pattern}."
            )));
        }
        for path in found {
            let bytes = fs::read(folder.join(&path))
                .map_err(|_| Error::Login(format!("The login finished, but left no {path}.")))?;
            // An empty file holds nothing to keep (agy leaves its session file empty), and Core
            // takes none.
            if !bytes.is_empty() {
                files.insert(path, STANDARD.encode(bytes));
            }
        }
    }
    if env.is_empty() && files.is_empty() {
        return Err(Error::Login(if login.files.is_empty() {
            "The login section names no token and no files to keep.".into()
        } else {
            "The login finished, but left only empty files.".into()
        }));
    }
    Ok((LoginValue::Subscription { env, files }, email))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_trailing_star_keeps_every_file_it_starts_and_skips_folders() {
        let folder = tempfile::tempdir().unwrap();
        let dir = folder.path().join("cli");
        fs::create_dir_all(dir.join("token-folder")).unwrap();
        for name in ["token-b", "token-a", "other"] {
            fs::write(dir.join(name), "x").unwrap();
        }
        fs::write(folder.path().join("token-top"), "x").unwrap();
        assert_eq!(
            matching(folder.path(), "cli/token*"),
            ["cli/token-a", "cli/token-b"]
        );
        assert_eq!(matching(folder.path(), "token*"), ["token-top"]);
        assert_eq!(matching(folder.path(), "cli/other"), ["cli/other"]);
        assert!(matching(folder.path(), "gone/token*").is_empty());
    }

    #[test]
    fn a_login_that_left_only_empty_files_says_so() {
        let folder = tempfile::tempdir().unwrap();
        fs::write(folder.path().join("token-session"), "").unwrap();
        let login = LoginConfig {
            files: vec!["token*".into()],
            ..Default::default()
        };
        let Err(Error::Login(why)) = captured(&login, "", folder.path()) else {
            panic!("an empty file is no login");
        };
        assert_eq!(why, "The login finished, but left only empty files.");
    }
}
