//! Agent logins on the machine (E3-11). `ainkrad login <agent>` runs the agent's own login once
//! and stores what it leaves on Core. Each session start brings that login back: it is written to
//! `<state>/logins/<agent>/` (0700, files 0600), the agent gets its variables and its home pointed
//! there, and its values are masked in the session's rows. A file the agent refreshed during the
//! session goes back to Core, so every machine gets the new copy.

use std::collections::BTreeMap;
use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use ainkrad_protocol::api::LoginValue;
use ainkrad_protocol::link::Login;
use ainkrad_redact::Redactor;
use base64::Engine;
use base64::engine::general_purpose::STANDARD;

use crate::state::{AgentConfig, State};
use crate::{Error, Result};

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
    agent: String,
    version: u64,
    folder: PathBuf,
    files: BTreeMap<String, Vec<u8>>,
}

/// Writes the login Core sent with a start, or forgets the stored one when it sent none, so the
/// agent falls back to the machine's own login. A resumed session (`login` is `None` then, as a
/// restart has no start) reads back what the last start wrote.
pub(crate) fn apply(
    state: &Path,
    agent: &str,
    config: &AgentConfig,
    login: Option<&Login>,
    resumed: bool,
    machine: &Redactor,
) -> std::io::Result<Applied> {
    let folder = state.join("logins").join(agent);
    if !resumed {
        match login {
            // Unchanged since the last start: leave it, since a running session may have just
            // refreshed a file there.
            Some(login) if version_on_disk(&folder) == Some(login.version) => {}
            Some(login) => write(&folder, login)?,
            None => match fs::remove_dir_all(&folder) {
                Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e),
                _ => {}
            },
        }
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
        agent: agent.to_owned(),
        version: login.version,
        folder,
        files,
    };
    Ok(Applied {
        env,
        redactor,
        written: Some(written),
    })
}

/// The files that changed since the session started (the agent refreshed its token), as the
/// login to send back, and the version it came from.
pub(crate) fn refreshed(written: &Written) -> Option<(String, LoginValue, u64)> {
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
    let login = fs::read(written.folder.join("login.json")).ok()?;
    let env = serde_json::from_slice::<Login>(&login).ok()?.env;
    Some((
        written.agent.clone(),
        LoginValue::Subscription { env, files },
        written.version,
    ))
}

/// Sends a refreshed login to Core. A 409 means another machine sent a newer one first: the
/// next start brings that.
pub(crate) fn upload(state: &State, written: &Written) {
    let Some((agent, value, base)) = refreshed(written) else {
        return;
    };
    let result = state
        .credentials()
        .and_then(|credentials| credentials.ok_or(Error::NotJoined))
        .and_then(|credentials| crate::join::store_login(&credentials, &agent, &value, Some(base)));
    match result {
        Ok(version) => tracing::info!(agent, version, "sent a refreshed login to Core"),
        Err(error) => tracing::warn!(agent, %error, "couldn't send a refreshed login to Core"),
    }
}

fn version_on_disk(folder: &Path) -> Option<u64> {
    let bytes = fs::read(folder.join("login.json")).ok()?;
    serde_json::from_slice::<Login>(&bytes)
        .ok()
        .map(|login| login.version)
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
        if path.starts_with('/')
            || path
                .split('/')
                .any(|part| part.is_empty() || part == "." || part == "..")
        {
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

/// `ainkrad login <agent>` on a joined machine: [`capture_value`], then stored on Core with the
/// machine's token. Returns the version Core gave it.
pub fn capture(state: &State, agent: &str) -> Result<u64> {
    let credentials = state.credentials()?.ok_or(Error::NotJoined)?;
    let scratch = state.dir().join("logins").join(format!(".capture-{agent}"));
    let value = capture_value(state, agent, &scratch)?;
    crate::join::store_login(&credentials, agent, &value, None)
}

/// Runs the agent's login command (from `config.toml`, or the default config when this computer
/// isn't a machine) with its home in the empty folder `scratch`, so this computer's own login is
/// never touched. Shows its output and returns what it leaves. `scratch` is always removed.
pub fn capture_value(state: &State, agent: &str, scratch: &Path) -> Result<LoginValue> {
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
    let (program, args) = login
        .command
        .split_first()
        .ok_or_else(|| Error::Login(format!("[agents.{agent}.login] has an empty command.")))?;
    let _ = fs::remove_dir_all(scratch);
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(scratch)
        .map_err(|source| Error::Io {
            path: scratch.to_owned(),
            source,
        })?;
    let value = run_capture(&login, program, args, scratch);
    let _ = fs::remove_dir_all(scratch);
    value
}

fn run_capture(
    login: &crate::state::LoginConfig,
    program: &str,
    args: &[String],
    folder: &Path,
) -> Result<LoginValue> {
    let mut command = Command::new(program);
    command
        .args(args)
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
    if !status.success() {
        return Err(Error::Login(format!(
            "`{program}` didn't finish the login ({status})."
        )));
    }
    let mut env = BTreeMap::new();
    if let (Some(name), Some(pattern)) = (&login.token_env, &login.token_pattern) {
        let pattern = regex::Regex::new(pattern)
            .map_err(|e| Error::Login(format!("token_pattern isn't a pattern: {e}")))?;
        let token = pattern
            .find(&printed)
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
    Ok(LoginValue::Subscription { env, files })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_newer_version_replaces_the_folder_without_leftovers() {
        let root = tempfile::tempdir().unwrap();
        let folder = root.path().join("codex");
        let login = |version, files: &[(&str, &str)]| Login {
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
        assert_eq!(version_on_disk(&folder), Some(2));
        assert_eq!(fs::read_dir(root.path()).unwrap().count(), 1);
        assert!(write(&folder, &login(3, &[("../x", "y")])).is_err());
    }
}
