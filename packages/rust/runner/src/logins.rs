//! Agent logins on the machine (E3-11). `ainkrad login <agent>` runs the agent's own login once
//! and stores what it leaves on Core. Each session start brings that login back: it is written to
//! the session's own `<state>/logins/<session>/` (0700, files 0600) and removed when it ends, the
//! agent gets its variables and its home pointed there, and its values are masked in the session's
//! rows. A file the agent refreshed during the
//! session goes back to Core, so every machine gets the new copy.

use std::collections::BTreeMap;
use std::fs;
use std::io::Write;
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

use ainkrad_protocol::api::LoginValue;
use ainkrad_protocol::link::Login;
use ainkrad_redact::Redactor;
use base64::Engine;
use base64::engine::general_purpose::STANDARD;

use crate::Error;
use crate::state::{AgentConfig, State};

mod capture;
pub mod opencode;
mod pty;

pub use capture::{Captured, Prompt, capture, capture_value, capture_value_on_pty};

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
    /// OpenCode's program, when its sign-in was loaded into its database: exported from there
    /// again before looking for a refresh. None when the load failed, so an empty database never
    /// overwrites Core's sign-in.
    opencode: Option<String>,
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
    let store = opencode_program(config);
    match login {
        // Unchanged since the last start: leave it, since a running session may have just
        // refreshed a file there.
        Some(login) if on_disk(folder) == Some((login.id.clone(), login.version)) => {}
        Some(login) => {
            write(folder, login)?;
            if let Some(program) = &store
                && login.files.contains_key(opencode::CREDENTIALS)
                && let Err(error) = opencode::import(program, folder)
            {
                // The session runs on OpenCode's free models, and nothing goes back to Core;
                // the login is written (and loaded) again at the next start.
                tracing::warn!(%error, "couldn't load the OpenCode sign-in into its database");
                let _ = fs::remove_file(folder.join("login.json"));
            }
        }
        None if resumed => {}
        None => match fs::remove_dir_all(folder) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e),
            _ => {}
        },
    }
    // The agent's sign-in home (OpenCode's data, CODEX_HOME…) is always this session's own, even with only a key or
    // no login: the machine's own holds sign-ins Core doesn't own, and they'd go first.
    let home = config.login.as_ref().and_then(|l| l.home_env.clone());
    if home.is_some() {
        fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(folder)?;
    }
    let home = home.map(|name| (name, folder.to_string_lossy().into_owned()));
    let mut redactor = machine.clone();
    let stored = match fs::read(folder.join("login.json")) {
        Ok(bytes) => serde_json::from_slice::<Login>(&bytes).ok(),
        Err(_) => None,
    };
    let Some(login) = stored else {
        return Ok(Applied {
            env: home.into_iter().collect(),
            redactor,
            written: None,
        });
    };
    // Empty files the agent needs beside its login, which Core doesn't keep: made if missing.
    for path in config.login.iter().flat_map(|l| &l.empty_files) {
        let file = folder.join(path);
        if is_inside(path) && !file.exists() {
            if let Some(parent) = file.parent() {
                fs::DirBuilder::new()
                    .recursive(true)
                    .mode(0o700)
                    .create(parent)?;
            }
            private(&file, b"")?;
        }
    }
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
    env.extend(home);
    let written = Written {
        id: login.id.map(String::from),
        version: login.version,
        folder: folder.to_path_buf(),
        opencode: store.filter(|_| files.contains_key(opencode::CREDENTIALS)),
        files,
    };
    Ok(Applied {
        env,
        redactor,
        written: Some(written),
    })
}

/// The program OpenCode's sign-ins are loaded and read back with: its login command's.
fn opencode_program(config: &AgentConfig) -> Option<String> {
    let login = config.login.as_ref().filter(|l| l.opencode_store)?;
    Some(
        login
            .command
            .first()
            .cloned()
            .unwrap_or_else(|| "opencode".into()),
    )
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
    if let Some(program) = &written.opencode {
        match opencode::export(program, &written.folder) {
            Ok(true) => {}
            Ok(false) => {
                tracing::warn!("OpenCode holds no sign-in after the session: Core's is kept");
                return;
            }
            Err(error) => {
                tracing::warn!(%error, "couldn't read OpenCode's sign-ins back");
                return;
            }
        }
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::state::LoginConfig;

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
    fn a_session_gets_the_empty_files_its_agent_needs() {
        let root = tempfile::tempdir().unwrap();
        let token = ".gemini/antigravity-cli/antigravity-oauth-token-unified";
        let empty = ".gemini/antigravity-cli/antigravity-oauth-token-unified-session";
        let login = Login {
            id: Some("lgn_1".to_owned().into()),
            version: 1,
            env: BTreeMap::new(),
            files: BTreeMap::from([(token.into(), STANDARD.encode("made-up"))]),
        };
        let config = AgentConfig {
            name: "Antigravity".into(),
            command: vec!["true".into()],
            ask_mode: None,
            authenticate: None,
            env: Default::default(),
            login: Some(LoginConfig {
                home_env: Some("AINKRAD_AGENT_HOME".into()),
                empty_files: vec![empty.into(), "../outside".into()],
                ..Default::default()
            }),
        };
        let folder = root.path().join("s1");
        apply(&folder, &config, Some(&login), false, &Redactor::new()).unwrap();
        assert_eq!(fs::read(folder.join(empty)).unwrap(), b"");
        let permissions = fs::metadata(folder.join(empty)).unwrap().permissions();
        assert_eq!(
            std::os::unix::fs::PermissionsExt::mode(&permissions) & 0o777,
            0o600
        );
        assert!(!root.path().join("outside").exists());
        // One the agent wrote since is kept.
        fs::write(folder.join(empty), "written").unwrap();
        apply(&folder, &config, Some(&login), true, &Redactor::new()).unwrap();
        assert_eq!(fs::read_to_string(folder.join(empty)).unwrap(), "written");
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
            authenticate: None,
            env: Default::default(),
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

    /// An OpenCode sign-in that doesn't load (its server never answers) leaves the session on the
    /// free models and sends nothing back: an empty database must never replace Core's sign-in.
    #[test]
    fn an_opencode_sign_in_that_does_not_load_is_never_sent_back() {
        use std::os::unix::fs::PermissionsExt;
        let root = tempfile::tempdir().unwrap();
        let fake = root.path().join("opencode");
        // Says it listens where nothing does, then waits like a server.
        fs::write(
            &fake,
            "#!/bin/sh\necho '{\"url\":\"http://127.0.0.1:9\"}'\nexec sleep 30\n",
        )
        .unwrap();
        fs::set_permissions(&fake, fs::Permissions::from_mode(0o700)).unwrap();
        let config = AgentConfig {
            name: "OpenCode".into(),
            command: vec!["true".into()],
            ask_mode: None,
            authenticate: None,
            env: Default::default(),
            login: Some(LoginConfig {
                command: vec![
                    fake.to_string_lossy().into_owned(),
                    "auth".into(),
                    "login".into(),
                ],
                home_env: Some("XDG_DATA_HOME".into()),
                opencode_store: true,
                ..Default::default()
            }),
        };
        let login = Login {
            id: Some("lgn_1".to_owned().into()),
            version: 1,
            env: BTreeMap::new(),
            files: BTreeMap::from([(opencode::CREDENTIALS.into(), STANDARD.encode("[]"))]),
        };
        let folder = root.path().join("s1");
        let applied = apply(&folder, &config, Some(&login), false, &Redactor::new()).unwrap();
        // Its own empty home, never the machine's sign-ins.
        let home = folder.to_string_lossy().into_owned();
        assert!(applied.written.is_none());
        assert_eq!(
            applied.env,
            BTreeMap::from([("XDG_DATA_HOME".into(), home)])
        );
        // The next start writes it again, and tries again.
        assert!(on_disk(&folder).is_none());
    }

    /// A key-only login, or none, still runs in the session's own sign-in home: with the machine's, OpenCode used its
    /// own stored OpenRouter key over Core's (2026-12-24, "User not found").
    #[test]
    fn the_agent_never_reads_the_machines_own_sign_ins() {
        use std::os::unix::fs::PermissionsExt;
        let root = tempfile::tempdir().unwrap();
        let config = AgentConfig {
            name: "OpenCode".into(),
            command: vec!["true".into()],
            ask_mode: None,
            authenticate: None,
            env: Default::default(),
            login: Some(LoginConfig {
                home_env: Some("XDG_DATA_HOME".into()),
                optional: true,
                ..Default::default()
            }),
        };
        let key = Login {
            id: Some("lgn_1".to_owned().into()),
            version: 1,
            env: BTreeMap::from([("OPENROUTER_API_KEY".into(), "or-made-up".into())]),
            files: BTreeMap::new(),
        };
        for (session, login) in [("key", Some(&key)), ("none", None)] {
            let folder = root.path().join(session);
            let applied = apply(&folder, &config, login, false, &Redactor::new()).unwrap();
            assert_eq!(
                applied.env.get("XDG_DATA_HOME").map(String::as_str),
                Some(folder.to_str().unwrap())
            );
            assert_eq!(
                fs::metadata(&folder).unwrap().permissions().mode() & 0o777,
                0o700
            );
        }
    }
}
