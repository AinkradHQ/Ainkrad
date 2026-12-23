//! Agent logins on the machine (E3-11). `ainkrad login <agent>` runs the agent's own login once
//! and stores what it leaves on Core. Each session start brings that login back: it is written to
//! the session's own `<state>/logins/<session>/` (0700, files 0600) and removed when it ends, the
//! agent gets its variables and its home pointed there, and its values are masked in the session's
//! rows. A file the agent refreshed during the
//! session goes back to Core, so every machine gets the new copy.

use std::collections::BTreeMap;
use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::LazyLock;

use ainkrad_protocol::api::{LoginInfo, LoginValue};
use ainkrad_protocol::link::Login;
use ainkrad_redact::Redactor;
use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use regex::Regex;

use crate::state::{AgentConfig, LoginConfig, State};
use crate::{Error, Result};

pub mod opencode;
mod pty;
use pty::run_on_pty;

/// What a session starts its agent with.
pub(crate) struct Applied {
    /// Variables for the agent: the login's, and its home pointed at the login folder.
    pub env: BTreeMap<String, String>,
    /// The machine's redactor plus this login's values.
    pub redactor: Redactor,
    /// What the files held when the session started, to spot a refresh.
    pub written: Option<Written>,
}

/// A login as written for a session.
pub(crate) struct Written {
    /// The account; `None` for one from a Core before accounts, never sent back.
    id: Option<String>,
    version: u64,
    folder: PathBuf,
    files: BTreeMap<String, Vec<u8>>,
    /// OpenCode's: its sign-ins are exported from its database before looking for a refresh.
    opencode_store: bool,
}

/// A session's login folder: `logins/<session id>`, its own, so two sessions of one agent never
/// share an account's files.
pub(crate) fn folder(state: &Path, session: &str) -> PathBuf {
    state.join("logins").join(session)
}

/// Removes a session's login once it's done with it (after any refresh went back to Core).
pub(crate) fn forget(state: &Path, session: &str) {
    match fs::remove_dir_all(folder(state, session)) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => {
            tracing::warn!(session, error = %e, "couldn't remove the session's login");
        }
        _ => {}
    }
}

/// Removes the logins of sessions the machine no longer runs (`keep`), as a crash leaves them,
/// and those of older versions, kept per agent rather than per session. A login being captured
/// (`.capture-<agent>`) stays.
pub(crate) fn forget_all_but(state: &Path, keep: &[&str]) {
    for entry in fs::read_dir(state.join("logins"))
        .into_iter()
        .flatten()
        .flatten()
    {
        let name = entry.file_name();
        let name = name.to_string_lossy();
        if !name.starts_with(".capture-") && !keep.contains(&name.as_ref()) {
            forget(state, &name);
        }
    }
}

/// Writes the login Core sent with a start (or a switch to another account) into the session's
/// own `folder` ([`folder`]). A start without one clears it; a resumed session with no new login reads
/// back what the last start wrote. Whether the agent may start without one is the caller's call.
pub(crate) fn apply(
    folder: &Path,
    config: &AgentConfig,
    login: Option<&Login>,
    resumed: bool,
    machine: &Redactor,
) -> std::io::Result<Applied> {
    match login {
        // Unchanged since the last start: leave it, since a running session may have just
        // refreshed a file there.
        Some(login) if on_disk(folder) == Some((login.id.clone(), login.version)) => {}
        Some(login) => {
            write(folder, login)?;
            if opencode_store(config) && login.files.contains_key(opencode::CREDENTIALS) {
                // Without it the session runs on OpenCode's free models: said, not fatal.
                if let Err(error) = opencode::import(folder) {
                    tracing::warn!(%error, "couldn't load the OpenCode sign-in into its database");
                }
            }
        }
        None if resumed => {}
        None => match fs::remove_dir_all(folder) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e),
            _ => {}
        },
    }
    let mut redactor = machine.clone();
    let stored = match fs::read(folder.join("login.json")) {
        Ok(bytes) => serde_json::from_slice::<Login>(&bytes).ok(),
        Err(_) => None,
    };
    let Some(login) = stored else {
        return Ok(Applied {
            env: BTreeMap::new(),
            redactor,
            written: None,
        });
    };
    let mut env = login.env.clone();
    for value in env.values() {
        redactor.known("agent_login", value);
    }
    let mut files = BTreeMap::new();
    for path in login.files.keys() {
        let bytes = fs::read(folder.join(path)).unwrap_or_default();
        mask_file(&mut redactor, &bytes);
        files.insert(path.clone(), bytes);
    }
    if let Some(home) = config.login.as_ref().and_then(|l| l.home_env.clone())
        && !files.is_empty()
    {
        env.insert(home, folder.to_string_lossy().into_owned());
    }
    let written = Written {
        id: login.id.map(String::from),
        version: login.version,
        folder: folder.to_path_buf(),
        files,
        opencode_store: opencode_store(config),
    };
    Ok(Applied {
        env,
        redactor,
        written: Some(written),
    })
}

fn opencode_store(config: &AgentConfig) -> bool {
    config.login.as_ref().is_some_and(|l| l.opencode_store)
}

impl Written {
    /// The account it is a copy of.
    pub(crate) fn id(&self) -> Option<&str> {
        self.id.as_deref()
    }
}

/// The files that changed since the session started (the agent refreshed its token), as the
/// login to send back to its account, and the version it came from.
pub(crate) fn refreshed(written: &Written) -> Option<(String, LoginValue, u64)> {
    let id = written.id.clone()?;
    // The folder is the agent's, shared by its sessions: when another account was written there
    // since, these files are that account's, not a refresh of this one.
    let login = fs::read(written.folder.join("login.json")).ok()?;
    let login = serde_json::from_slice::<Login>(&login).ok()?;
    if login.id.as_ref().map(|id| id.as_str()) != Some(id.as_str())
        || login.version != written.version
    {
        return None;
    }
    let mut changed = false;
    let mut files = BTreeMap::new();
    for (path, before) in &written.files {
        let now = fs::read(written.folder.join(path)).ok()?;
        changed |= &now != before;
        files.insert(path.clone(), STANDARD.encode(&now));
    }
    if !changed {
        return None;
    }
    // The env (a token) can't change during a session: only files are refreshed.
    let env = login.env;
    Some((id, LoginValue::Subscription { env, files }, written.version))
}

/// Sends a refreshed login to Core. A 409 means another machine sent a newer one first: the
/// next start brings that.
pub(crate) fn upload(state: &State, written: &Written) {
    if written.opencode_store
        && written.files.contains_key(opencode::CREDENTIALS)
        && let Err(error) = opencode::export(&written.folder)
    {
        tracing::warn!(%error, "couldn't read OpenCode's sign-ins back");
    }
    let Some((id, value, base)) = refreshed(written) else {
        return;
    };
    let result = state
        .credentials()
        .and_then(|credentials| credentials.ok_or(Error::NotJoined))
        .and_then(|credentials| crate::join::refresh_login(&credentials, &id, &value, base));
    match result {
        Ok(version) => tracing::info!(id, version, "sent a refreshed login to Core"),
        Err(error) => tracing::warn!(id, %error, "couldn't send a refreshed login to Core"),
    }
}

/// The account and version written in `folder`.
fn on_disk(folder: &Path) -> Option<(Option<ainkrad_protocol::ids::LoginId>, u64)> {
    let bytes = fs::read(folder.join("login.json")).ok()?;
    serde_json::from_slice::<Login>(&bytes)
        .ok()
        .map(|login| (login.id, login.version))
}

/// Writes beside the folder, then swaps it in, so a session of the same agent that is still
/// running never finds its files missing, and files of an older version don't linger.
fn write(folder: &Path, login: &Login) -> std::io::Result<()> {
    let name = folder.file_name().unwrap_or_default().to_string_lossy();
    let fresh = folder.with_file_name(format!(".{name}.new"));
    let stale = folder.with_file_name(format!(".{name}.old"));
    for leftover in [&fresh, &stale] {
        match fs::remove_dir_all(leftover) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e),
            _ => {}
        }
    }
    fill(&fresh, login)?;
    match fs::rename(folder, &stale) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e),
        _ => {}
    }
    fs::rename(&fresh, folder)?;
    let _ = fs::remove_dir_all(&stale);
    Ok(())
}

fn fill(folder: &Path, login: &Login) -> std::io::Result<()> {
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(folder)?;
    for (path, data) in &login.files {
        // Core checks paths, but a machine trusts nothing that would leave the folder.
        if !is_inside(path) {
            return Err(std::io::Error::other(format!(
                "a login file path leaves its folder: {path}"
            )));
        }
        let bytes = STANDARD.decode(data).map_err(std::io::Error::other)?;
        let file = folder.join(path);
        if let Some(parent) = file.parent() {
            fs::DirBuilder::new()
                .recursive(true)
                .mode(0o700)
                .create(parent)?;
        }
        private(&file, &bytes)?;
    }
    private(&folder.join("login.json"), &serde_json::to_vec(login)?)
}

/// A relative path that stays inside its folder.
fn is_inside(path: &str) -> bool {
    !path.starts_with('/')
        && !path
            .split('/')
            .any(|part| part.is_empty() || part == "." || part == "..")
}

fn private(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    let mut file = fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(path)?;
    file.write_all(bytes)
}

/// Masks the strings a login file holds (tokens in an `auth.json`), long enough to be secrets.
fn mask_file(redactor: &mut Redactor, bytes: &[u8]) {
    fn walk(redactor: &mut Redactor, value: &serde_json::Value) {
        match value {
            serde_json::Value::String(text) if text.len() >= 16 => {
                redactor.known("agent_login", text)
            }
            serde_json::Value::Array(items) => items.iter().for_each(|item| walk(redactor, item)),
            serde_json::Value::Object(map) => map.values().for_each(|item| walk(redactor, item)),
            _ => {}
        }
    }
    if let Ok(json) = serde_json::from_slice::<serde_json::Value>(bytes) {
        walk(redactor, &json);
    }
}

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
/// [`Prompt::Code`] it returns the line to type, or `None` to give up. `extra` goes after the login
/// command's own arguments (OpenCode's provider, `--method` and `--answer`).
pub fn capture_value_on_pty(
    state: &State,
    agent: &str,
    scratch: &Path,
    extra: &[String],
    on: impl FnMut(Prompt) -> Option<String>,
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
    if let Some(home) = &login.home_env {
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
fn finished(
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

/// What a finished login left: the token it printed and the files it wrote.
fn captured(login: &LoginConfig, printed: &str, folder: &Path) -> Result<Captured> {
    let email = EMAIL.find(printed).map(|found| found.as_str().to_owned());
    if login.opencode_store {
        return Ok((opencode::captured(folder)?, email));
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
    for path in &login.files {
        let bytes = fs::read(folder.join(path))
            .map_err(|_| Error::Login(format!("The login finished, but left no {path}.")))?;
        files.insert(path.clone(), STANDARD.encode(bytes));
    }
    if env.is_empty() && files.is_empty() {
        return Err(Error::Login(
            "The login section names no token and no files to keep.".into(),
        ));
    }
    Ok((LoginValue::Subscription { env, files }, email))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_newer_version_replaces_the_folder_without_leftovers() {
        let root = tempfile::tempdir().unwrap();
        let folder = root.path().join("codex");
        let login = |version, files: &[(&str, &str)]| Login {
            id: None,
            version,
            env: BTreeMap::new(),
            files: files
                .iter()
                .map(|(p, d)| ((*p).into(), STANDARD.encode(d)))
                .collect(),
        };
        write(
            &folder,
            &login(1, &[("auth.json", "one"), ("old.json", "x")]),
        )
        .unwrap();
        write(&folder, &login(2, &[("auth.json", "two")])).unwrap();
        assert_eq!(fs::read_to_string(folder.join("auth.json")).unwrap(), "two");
        assert!(!folder.join("old.json").exists());
        assert_eq!(on_disk(&folder), Some((None, 2)));
        assert_eq!(fs::read_dir(root.path()).unwrap().count(), 1);
        assert!(write(&folder, &login(3, &[("../x", "y")])).is_err());
    }

    #[test]
    fn each_session_keeps_its_own_account() {
        let root = tempfile::tempdir().unwrap();
        let account = |id: &str, data: &str| Login {
            id: Some(id.to_owned().into()),
            version: 1,
            env: BTreeMap::new(),
            files: BTreeMap::from([("auth.json".into(), STANDARD.encode(data))]),
        };
        let config = AgentConfig {
            name: "Codex".into(),
            command: vec!["true".into()],
            ask_mode: None,
            login: None,
        };
        let start = |session: &str, login: &Login| {
            let folder = root.path().join(session).join("login");
            let applied = apply(&folder, &config, Some(login), false, &Redactor::new()).unwrap();
            (folder, applied.written.unwrap())
        };
        let (one, first) = start("s1", &account("lgn_1", "first"));
        // A second session of the same agent, on another account, doesn't touch the first's.
        let (two, second) = start("s2", &account("lgn_2", "second"));
        assert_eq!(fs::read_to_string(one.join("auth.json")).unwrap(), "first");

        // Each refresh goes back to its own account.
        fs::write(one.join("auth.json"), "first, refreshed").unwrap();
        fs::write(two.join("auth.json"), "second, refreshed").unwrap();
        assert_eq!(
            refreshed(&first).map(|(id, _, base)| (id, base)),
            Some(("lgn_1".into(), 1))
        );
        assert_eq!(
            refreshed(&second).map(|(id, _, base)| (id, base)),
            Some(("lgn_2".into(), 1))
        );
    }
}
