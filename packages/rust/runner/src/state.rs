//! The machine's state folder: `~/.ainkrad/machine/`, or `AINKRAD_MACHINE_DIR`. On a Linux
//! server the service runs as its own user, so it is that user's home.
//!
//! ```text
//! credentials.json   which Core, and this machine's token      0600
//! config.toml        agents and limits; the owner may edit it
//! ```
//!
//! The folder is 0700 and secrets are 0600. Files are written to a temporary name and then
//! renamed, so a crash never leaves half a file.

use std::collections::BTreeMap;
use std::fmt;
use std::fs::{self, DirBuilder, OpenOptions};
use std::io::Write;
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};

use ainkrad_protocol::ids::DeviceId;
use serde::{Deserialize, Serialize};

use crate::{Error, Result};

/// The agents and limits written at join. Comments stay, so the owner can read what to change.
pub const DEFAULT_CONFIG: &str = r#"# Ainkrad machine settings. Edit, then restart the machine service.

# AI sessions that may run at once; more are refused with "machine busy".
max_sessions = 4

# The agents this machine offers. Each runs as an ACP server over stdio.
[agents.claude]
name = "Claude Code"
command = ["npx", "-y", "@agentclientprotocol/claude-agent-acp@0.114"]
# The adapter starts in "auto"; this mode asks before edits and commands.
ask_mode = "default"

# How `ainkrad login <agent>` logs in once for every machine: Core keeps what this leaves.
[agents.claude.login]
command = ["claude", "setup-token"]
token_env = "CLAUDE_CODE_OAUTH_TOKEN"
token_pattern = "sk-ant-oat01-[A-Za-z0-9_-]+"

[agents.codex]
name = "Codex"
command = ["npx", "-y", "@agentclientprotocol/codex-acp@2.13"]

[agents.codex.login]
command = ["codex", "login", "--device-auth"]
home_env = "CODEX_HOME"
files = ["auth.json"]

[agents.opencode]
name = "OpenCode"
command = ["opencode", "acp"]

# OpenCode keeps its sign-ins in its own database: an export of them is the login, loaded into
# each session's database and read back after it (`opencode_store`). Provider keys, added in the
# app, are variables.
[agents.opencode.login]
command = ["opencode", "auth", "login", "--standalone"]
# Its free model needs no login.
optional = true
home_env = "XDG_DATA_HOME"
opencode_store = true

# Google's Antigravity CLI (Gemini CLI no longer serves personal accounts). Its data goes in the
# session's own folder, never the machine's ~/.gemini. Its sign-in is kept in a file there, not the
# system keychain, so Core can carry it to every machine.
[agents.gemini]
name = "Antigravity"
command = ["agy", "acp", "--gemini-dir", "${AINKRAD_AGENT_HOME}/.gemini"]
authenticate = "gemini-api-key"
env = { AGY_CLI_FORCE_FILE_TOKEN_STORAGE = "1" }

# A Google sign-in (the code its page shows is pasted back), or a Gemini API key added in the app.
# `agy login` takes no folder: its HOME is the login folder.
[agents.gemini.login]
command = ["agy", "login", "--no-browser"]
command_home_env = "HOME"
# Its token file's name changes between versions (`-unified`, `-unified-session`): all of them.
files = [".gemini/antigravity-cli/antigravity-oauth-token*"]
# Left empty by its login, yet a session is refused without it.
empty_files = [".gemini/antigravity-cli/antigravity-oauth-token-unified-session"]
env = { AGY_CLI_FORCE_FILE_TOKEN_STORAGE = "1" }
token_env = "GEMINI_API_KEY"
home_env = "AINKRAD_AGENT_HOME"
"#;

/// The state folder.
#[derive(Debug, Clone)]
pub struct State {
    dir: PathBuf,
}

impl State {
    /// `AINKRAD_MACHINE_DIR`, else `~/.ainkrad/machine`.
    pub fn locate() -> Result<Self> {
        if let Some(dir) = std::env::var_os("AINKRAD_MACHINE_DIR").filter(|d| !d.is_empty()) {
            return Ok(Self::at(dir));
        }
        let home = std::env::var_os("HOME")
            .filter(|h| !h.is_empty())
            .ok_or(Error::NoHome)?;
        Ok(Self::at(Path::new(&home).join(".ainkrad").join("machine")))
    }

    /// The state folder at `dir`.
    pub fn at(dir: impl Into<PathBuf>) -> Self {
        Self { dir: dir.into() }
    }

    /// Where it is.
    pub fn dir(&self) -> &Path {
        &self.dir
    }

    fn credentials_path(&self) -> PathBuf {
        self.dir.join("credentials.json")
    }

    /// The config file's path.
    pub fn config_path(&self) -> PathBuf {
        self.dir.join("config.toml")
    }

    /// The saved credentials, or `None` before join.
    pub fn credentials(&self) -> Result<Option<Credentials>> {
        let path = self.credentials_path();
        let Some(text) = read_if_present(&path)? else {
            return Ok(None);
        };
        serde_json::from_str(&text)
            .map(Some)
            .map_err(|e| Error::BadFile {
                path,
                message: e.to_string(),
            })
    }

    /// Saves the credentials, readable by this user only.
    pub fn save_credentials(&self, credentials: &Credentials) -> Result<()> {
        let json = serde_json::to_vec_pretty(credentials).map_err(|e| Error::BadFile {
            path: self.credentials_path(),
            message: e.to_string(),
        })?;
        self.write(&self.credentials_path(), &json)
    }

    /// Writes [`DEFAULT_CONFIG`] unless a config is already there, which is kept as the owner
    /// left it. Returns whether it wrote one.
    pub fn ensure_config(&self) -> Result<bool> {
        let path = self.config_path();
        if path.exists() {
            return Ok(false);
        }
        self.write(&path, DEFAULT_CONFIG.as_bytes())?;
        Ok(true)
    }

    /// The config, or the defaults if there is no file. A known agent's settings the file lacks
    /// (one written by an older version) come from the defaults; what the owner set wins.
    pub fn config(&self) -> Result<Config> {
        let path = self.config_path();
        let text = read_if_present(&path)?.unwrap_or_else(|| DEFAULT_CONFIG.to_owned());
        let bad = |e: toml::de::Error| Error::BadFile {
            path: path.clone(),
            message: e.message().to_owned(),
        };
        let mut table: toml::Table = toml::from_str(&text).map_err(bad)?;
        let defaults: toml::Table = toml::from_str(DEFAULT_CONFIG).map_err(bad)?;
        if let (Some(toml::Value::Table(agents)), Some(toml::Value::Table(known))) =
            (table.get_mut("agents"), defaults.get("agents"))
        {
            for (id, agent) in agents.iter_mut() {
                if let (toml::Value::Table(agent), Some(toml::Value::Table(default))) =
                    (agent, known.get(id))
                {
                    if is_retired(id, agent) {
                        *agent = default.clone();
                    }
                    fill_missing(agent, default);
                }
            }
        }
        toml::Value::Table(table).try_into().map_err(bad)
    }

    /// Keeps `slots` as `max_sessions` in `config.toml`, leaving the rest as the owner wrote it.
    pub fn set_max_sessions(&self, slots: usize) -> Result<()> {
        let path = self.config_path();
        let text = read_if_present(&path)?.unwrap_or_else(|| DEFAULT_CONFIG.to_owned());
        let line = format!("max_sessions = {slots}");
        let mut lines: Vec<&str> = text.lines().collect();
        // Only a top-level key counts: the part before the first [table].
        let top = (lines.iter())
            .position(|l| l.trim_start().starts_with('['))
            .unwrap_or(lines.len());
        let key = |l: &&str| {
            (l.trim_start().strip_prefix("max_sessions"))
                .is_some_and(|rest| rest.trim_start().starts_with('='))
        };
        match lines[..top].iter().position(key) {
            Some(at) => lines[at] = &line,
            None => lines.insert(0, &line),
        }
        let written = lines.join("\n") + "\n";
        toml::from_str::<Config>(&written).map_err(|e| Error::BadFile {
            path: path.clone(),
            message: e.message().to_owned(),
        })?;
        self.write(&path, written.as_bytes())
    }

    /// Writes `bytes` to `path` in the folder: 0600, through a temporary file and a rename.
    fn write(&self, path: &Path, bytes: &[u8]) -> Result<()> {
        let io = |path: &Path| {
            let path = path.to_owned();
            move |source| Error::Io { path, source }
        };
        DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(&self.dir)
            .map_err(io(&self.dir))?;
        // An existing folder keeps its mode through `create`; tighten it.
        fs::set_permissions(&self.dir, fs::Permissions::from_mode(0o700)).map_err(io(&self.dir))?;

        let temporary = path.with_extension("tmp");
        let mut file = OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(&temporary)
            .map_err(io(&temporary))?;
        file.write_all(bytes)
            .and_then(|()| file.sync_all())
            .map_err(io(&temporary))?;
        fs::rename(&temporary, path).map_err(io(path))
    }
}

fn read_if_present(path: &Path) -> Result<Option<String>> {
    match fs::read_to_string(path) {
        Ok(text) => Ok(Some(text)),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(source) => Err(Error::Io {
            path: path.to_owned(),
            source,
        }),
    }
}

/// Which Core this machine belongs to, and its token.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct Credentials {
    /// Core's address, without a trailing `/`.
    pub core_url: String,
    /// This machine's device id.
    pub device_id: DeviceId,
    /// `ak_run_…`.
    pub token: String,
    /// SHA-256 of a self-signed Core's certificate, pinned at join.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fingerprint: Option<String>,
}

/// Never prints the token.
impl fmt::Debug for Credentials {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Credentials")
            .field("core_url", &self.core_url)
            .field("device_id", &self.device_id)
            .field("token", &"…")
            .field("fingerprint", &self.fingerprint)
            .finish()
    }
}

/// `config.toml`. Unknown keys are ignored, so a newer file still loads.
#[derive(Debug, Clone, PartialEq, Deserialize)]
pub struct Config {
    /// AI sessions that may run at once.
    #[serde(default = "default_max_sessions")]
    pub max_sessions: usize,
    /// Agents by id, like `claude`.
    #[serde(default)]
    pub agents: BTreeMap<String, AgentConfig>,
}

fn default_max_sessions() -> usize {
    4
}

/// One agent.
#[derive(Debug, Clone, PartialEq, Deserialize)]
pub struct AgentConfig {
    /// Shown to people.
    pub name: String,
    /// The program and its arguments; it speaks ACP over stdio.
    pub command: Vec<String>,
    /// The mode set right after a session opens, so the agent asks before acting.
    pub ask_mode: Option<String>,
    /// The ACP sign-in method chosen right after `initialize`, when the agent offers it and the
    /// session holds the login's key (`token_env`): agy waits for one even with its API key set.
    pub authenticate: Option<String>,
    /// Variables every session of it runs with.
    #[serde(default)]
    pub env: BTreeMap<String, String>,
    /// How `ainkrad login <agent>` captures its login, and where a session puts it.
    #[serde(default)]
    pub login: Option<LoginConfig>,
}

impl AgentConfig {
    /// A session needs one of Core's accounts for it: it has a login, and the login isn't optional.
    pub fn needs_login(&self) -> bool {
        self.login.as_ref().is_some_and(|login| !login.optional)
    }
}

/// An agent as an older default wrote it, untouched (its name and command as shipped): the current
/// default replaces it. Gemini CLI no longer serves personal accounts; Antigravity took its place.
fn is_retired(id: &str, agent: &toml::Table) -> bool {
    let command: Option<Vec<&str>> = agent
        .get("command")
        .and_then(toml::Value::as_array)
        .map(|args| args.iter().filter_map(toml::Value::as_str).collect());
    id == "gemini"
        && agent.get("name").and_then(toml::Value::as_str) == Some("Gemini CLI")
        && command.as_deref() == Some(&["gemini", "--acp"][..])
}

/// Adds the keys of `defaults` that `table` lacks, table by table; what `table` has stays.
fn fill_missing(table: &mut toml::Table, defaults: &toml::Table) {
    for (key, default) in defaults {
        match (table.get_mut(key), default) {
            (Some(toml::Value::Table(own)), toml::Value::Table(default)) => {
                fill_missing(own, default)
            }
            (Some(_), _) => {}
            (None, _) => {
                table.insert(key.clone(), default.clone());
            }
        }
    }
}

/// An agent's own login command and what it leaves behind.
#[derive(Debug, Clone, Default, PartialEq, Deserialize)]
pub struct LoginConfig {
    /// Runs the agent's login (opens a browser, prints a code). Empty for an agent that only
    /// takes an API key, added in the app.
    #[serde(default)]
    pub command: Vec<String>,
    /// It also runs without one (a free model): a session starts without an account.
    #[serde(default)]
    pub optional: bool,
    /// A token it prints, kept as this variable.
    pub token_env: Option<String>,
    /// What the printed token looks like.
    pub token_pattern: Option<String>,
    /// The variable pointing the agent at its login folder.
    pub home_env: Option<String>,
    /// Also set to the login folder, for the login command only: a login that takes no folder of
    /// its own (agy's: its HOME), while its sessions keep the machine's.
    pub command_home_env: Option<String>,
    /// Files it writes there, kept by path; a trailing `*` keeps every file of its folder whose
    /// name starts so.
    #[serde(default)]
    pub files: Vec<String>,
    /// Empty files a session needs beside the login, made when missing: Core keeps no empty file.
    #[serde(default)]
    pub empty_files: Vec<String>,
    /// Variables the login command runs with.
    #[serde(default)]
    pub env: BTreeMap<String, String>,
    /// Files written in the login folder before the command runs, by path: settings it reads.
    #[serde(default)]
    pub seed: BTreeMap<String, String>,
    /// For a login whose screen stays open once signed in: it is done when this file appears.
    pub done_when: Option<String>,
    /// OpenCode's: the sign-ins live in its database, kept as an export of them
    /// ([`crate::logins::opencode`]) in place of `files`.
    #[serde(default)]
    pub opencode_store: bool,
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mode(path: &Path) -> u32 {
        fs::metadata(path).unwrap().permissions().mode() & 0o777
    }

    /// A config from an older version gets a known agent's new login settings; the owner's own
    /// choices and agents stay as written.
    #[test]
    fn an_older_config_gets_new_defaults_for_known_agents() {
        let root = tempfile::tempdir().unwrap();
        let state = State::at(root.path().join("machine"));
        fs::create_dir_all(state.dir()).unwrap();
        let old = r#"
[agents.opencode]
name = "OpenCode"
command = ["opencode", "acp"]
[agents.opencode.login]
command = ["opencode", "auth", "login"]
[agents.gemini]
name = "My Gemini"
command = ["gemini", "--acp"]
[agents.mine]
name = "Mine"
command = ["mine"]
"#;
        fs::write(state.config_path(), old).unwrap();
        let config = state.config().unwrap();
        assert!(
            !config.agents["opencode"].needs_login(),
            "free models need no account"
        );
        let gemini = &config.agents["gemini"];
        assert_eq!(gemini.name, "My Gemini");
        assert_eq!(
            gemini.login.as_ref().unwrap().token_env.as_deref(),
            Some("GEMINI_API_KEY")
        );
        assert!(config.agents["mine"].login.is_none());
        assert!(
            !config.agents.contains_key("claude"),
            "a removed agent stays removed"
        );
    }

    #[test]
    fn a_stock_gemini_cli_becomes_antigravity() {
        let root = tempfile::tempdir().unwrap();
        let state = State::at(root.path().join("machine"));
        fs::create_dir_all(state.dir()).unwrap();
        let old = r#"[agents.gemini]
name = "Gemini CLI"
command = ["gemini", "--acp"]
[agents.gemini.login]
command = ["gemini"]
home_env = "GEMINI_CLI_HOME"
files = [".gemini/oauth_creds.json"]
"#;
        fs::write(state.config_path(), old).unwrap();
        let gemini = &state.config().unwrap().agents["gemini"];
        assert_eq!(gemini.name, "Antigravity");
        assert_eq!(gemini.command[0], "agy");
        let login = gemini.login.as_ref().unwrap();
        assert_eq!(login.command, ["agy", "login", "--no-browser"]);
        assert_eq!(
            login.files,
            [".gemini/antigravity-cli/antigravity-oauth-token*"]
        );
    }

    #[test]
    fn credentials_are_private_and_round_trip() {
        let root = tempfile::tempdir().unwrap();
        let state = State::at(root.path().join("machine"));
        assert_eq!(state.credentials().unwrap(), None);

        let credentials = Credentials {
            core_url: "https://core.example".into(),
            device_id: DeviceId::generate(),
            token: "ak_run_secret".into(),
            fingerprint: None,
        };
        state.save_credentials(&credentials).unwrap();

        assert_eq!(state.credentials().unwrap(), Some(credentials.clone()));
        assert_eq!(mode(state.dir()), 0o700);
        assert_eq!(mode(&state.dir().join("credentials.json")), 0o600);
        assert!(!format!("{credentials:?}").contains("secret"));
    }

    #[test]
    fn a_loose_folder_is_tightened() {
        let root = tempfile::tempdir().unwrap();
        fs::set_permissions(root.path(), fs::Permissions::from_mode(0o755)).unwrap();
        State::at(root.path()).ensure_config().unwrap();
        assert_eq!(mode(root.path()), 0o700);
    }

    #[test]
    fn the_default_config_is_written_once_and_parses() {
        let root = tempfile::tempdir().unwrap();
        let state = State::at(root.path());
        assert!(state.ensure_config().unwrap());

        let config = state.config().unwrap();
        assert_eq!(config.max_sessions, 4);
        assert_eq!(
            config.agents.keys().collect::<Vec<_>>(),
            ["claude", "codex", "gemini", "opencode"]
        );
        assert_eq!(config.agents["claude"].ask_mode.as_deref(), Some("default"));

        fs::write(state.config_path(), "max_sessions = 1\n").unwrap();
        assert!(!state.ensure_config().unwrap(), "an edited config is kept");
        assert_eq!(state.config().unwrap().max_sessions, 1);
    }

    #[test]
    fn slots_are_kept_in_the_config_with_its_comments() {
        let root = tempfile::tempdir().unwrap();
        let state = State::at(root.path());
        state.ensure_config().unwrap();
        state.set_max_sessions(7).unwrap();
        let text = fs::read_to_string(state.config_path()).unwrap();
        assert!(
            text.contains("# AI sessions that may run at once"),
            "{text}"
        );
        assert_eq!(text.matches("max_sessions").count(), 1, "{text}");
        assert_eq!(state.config().unwrap().max_sessions, 7);
        assert_eq!(state.config().unwrap().agents.len(), 4);

        // A config without the key gets it at the top, outside every table.
        fs::write(
            state.config_path(),
            "[agents.x]\nname = \"X\"\ncommand = [\"x\"]\n",
        )
        .unwrap();
        state.set_max_sessions(2).unwrap();
        assert_eq!(state.config().unwrap().max_sessions, 2);
        assert_eq!(mode(&state.config_path()), 0o600);
    }

    #[test]
    fn a_damaged_file_says_which() {
        let root = tempfile::tempdir().unwrap();
        let state = State::at(root.path());
        fs::write(root.path().join("credentials.json"), "{").unwrap();
        let error = state.credentials().unwrap_err().to_string();
        assert!(error.contains("credentials.json is damaged"), "{error}");
    }
}
