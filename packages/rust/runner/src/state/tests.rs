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
[agents.claude]
name = "Claude Code"
command = ["npx", "-y", "@agentclientprotocol/claude-agent-acp@0.100"]
[agents.claude.login]
command = ["claude", "setup-token"]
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
    // Pointed at another agent (Gemini CLI, not Antigravity): it gets none of the defaults.
    let gemini = &config.agents["gemini"];
    assert_eq!(gemini.name, "My Gemini");
    assert!(gemini.login.is_none() && gemini.env.is_empty());
    assert!(config.agents["mine"].login.is_none());
    // Written before `opens_browser` was: Claude's login still opens its own page.
    let claude = config.agents["claude"].login.as_ref().unwrap();
    assert!(claude.opens_browser);
    assert!(
        !config.agents.contains_key("codex"),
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

#[test]
fn a_small_machine_starts_with_one_slot() {
    let one: Config = toml::from_str(&default_config(true)).unwrap();
    assert_eq!(one.max_sessions, 1);
    let four: Config = toml::from_str(&default_config(false)).unwrap();
    assert_eq!(four.max_sessions, 4);
}
