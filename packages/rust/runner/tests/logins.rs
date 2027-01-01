//! Agent logins on the machine (E3-11): captured once, written for each session, refreshed
//! copies sent back.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::collections::BTreeMap;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::time::Duration;

use ainkrad_protocol::api::Update;
use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::{Down, GitHub, Login, SessionStart, Up};
use ainkrad_runner::logins::capture;
use ainkrad_runner::session::Sessions;
use ainkrad_runner::state::{AgentConfig, Config, LoginConfig, State};
use common::fake_core;
use tokio::sync::mpsc;
use tokio::time::timeout;

mod common;

const TOKEN: &str = "sk-ant-oat01-fake_token_for_tests_0123456789";

/// A machine joined to `url`, with `config.toml` written from `config`.
fn machine(url: &str, config: &str) -> (tempfile::TempDir, State) {
    let root = tempfile::tempdir().unwrap();
    let state = State::at(root.path().join("machine"));
    std::fs::create_dir_all(state.dir()).unwrap();
    let credentials = format!(
        r#"{{"core_url":"{url}","device_id":"dev_01JF8Z0000000000000000000A","token":"ak_run_secret"}}"#
    );
    std::fs::write(state.dir().join("credentials.json"), credentials).unwrap();
    std::fs::write(state.dir().join("config.toml"), config).unwrap();
    (root, state)
}

#[test]
fn login_keeps_the_printed_token_and_the_files_it_leaves() {
    let added = r#"{"id":"lgn_1","agent":"claude","label":"me@example.com","priority":2,"state":"ready","limited_until":null,"kind":"subscription","version":1,"updated_at":"2026-12-14T10:00:00Z","updated_by":"dev_1"}"#;
    let (url, core) = fake_core(vec![(201, added.to_owned())]);
    // Prints its token among other lines and writes a file in its home, like `codex login`.
    let config = format!(
        r#"[agents.claude]
name = "Claude"
command = ["true"]
[agents.claude.login]
command = ["sh", "-c", "echo 'Open the browser'; echo 'Logged in as me@example.com'; echo 'Your token: {TOKEN}'; mkdir -p \"$CODEX_HOME/sub\"; printf '{{\"t\":1}}' > \"$CODEX_HOME/sub/auth.json\""]
token_env = "CLAUDE_CODE_OAUTH_TOKEN"
token_pattern = "sk-ant-oat01-[A-Za-z0-9_-]+"
home_env = "CODEX_HOME"
files = ["sub/auth.json"]
"#
    );
    let (_root, state) = machine(&url, &config);

    assert_eq!(capture(&state, "claude", None).unwrap().priority, 2);

    let seen = core.join().unwrap();
    assert!(
        seen[0].starts_with("POST /api/runner/logins ") && seen[0].contains("Bearer ak_run_secret")
    );
    let body: String = seen[0].split_whitespace().collect();
    // Labelled by the email it printed.
    assert!(
        body.contains(r#""agent":"claude""#) && body.contains(r#""label":"me@example.com""#),
        "{body}"
    );
    assert!(
        body.contains(&format!(r#""CLAUDE_CODE_OAUTH_TOKEN":"{TOKEN}""#)),
        "{body}"
    );
    assert!(body.contains(r#""sub/auth.json":"eyJ0IjoxfQ==""#), "{body}");
    assert!(!body.contains("base_version"), "{body}");
    // The capture folder held the login: gone afterwards.
    assert_eq!(
        std::fs::read_dir(state.dir().join("logins"))
            .unwrap()
            .count(),
        0
    );
}

#[test]
fn a_login_that_fails_stores_nothing() {
    let config = r#"[agents.codex]
name = "Codex"
command = ["true"]
[agents.codex.login]
command = ["sh", "-c", "echo 'cancelled'; exit 1"]
home_env = "CODEX_HOME"
files = ["auth.json"]
"#;
    // No Core answers: a request would fail the test with "Couldn't talk to Core".
    let (_root, state) = machine("http://127.0.0.1:9", config);
    let error = capture(&state, "codex", None).unwrap_err().to_string();
    assert!(error.contains("didn't finish the login"), "{error}");
    assert!(
        capture(&state, "nope", None)
            .unwrap_err()
            .to_string()
            .contains("[agents.nope.login]")
    );
}

#[test]
fn a_login_file_outside_its_folder_is_refused_before_it_runs() {
    let config = r#"[agents.codex]
name = "Codex"
command = ["true"]
[agents.codex.login]
command = ["true"]
home_env = "CODEX_HOME"
files = ["../../*"]
"#;
    let (_root, state) = machine("http://127.0.0.1:9", config);
    let error = capture(&state, "codex", None).unwrap_err().to_string();
    assert!(error.contains("leaves the login folder"), "{error}");
}

/// A login whose screen stays open once signed in, as Gemini's: its settings are written first,
/// it runs with its variables, takes the pasted code, and ends when its file appears.
#[test]
fn a_login_that_stays_open_ends_when_its_file_appears() {
    // Gemini, made up: checks its seeded settings and variable, asks, writes its file, then waits.
    let script = r#"grep -q oauth-personal "$GEMINI_CLI_HOME/.gemini/settings.json" || exit 9
[ "$NO_BROWSER" = true ] || exit 8
echo "Please visit the following URL: https://accounts.example.com/o/oauth2/auth?x=1"
printf 'Enter the authorization code: '
read -r code
printf '{"refresh_token":"%s"}' "$code" > "$GEMINI_CLI_HOME/.gemini/oauth_creds.json"
echo "Signed in"
sleep 600"#;
    let config = format!(
        r#"[agents.gemini]
name = "A screen that stays open"
command = ["gemini", "--acp"]

[agents.gemini.login]
command = ["sh", "-c", {script:?}]
home_env = "GEMINI_CLI_HOME"
files = [".gemini/oauth_creds.json", ".gemini/settings.json"]
done_when = ".gemini/oauth_creds.json"
env = {{ NO_BROWSER = "true" }}
seed = {{ ".gemini/settings.json" = '{{"security":{{"auth":{{"selectedType":"oauth-personal"}}}}}}' }}
"#
    );
    let (root, state) = machine("http://127.0.0.1:9", &config);
    let scratch = root.path().join(".capture-gemini");
    let started = std::time::Instant::now();
    let asked = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let heard = std::sync::Arc::clone(&asked);
    let (value, _) = ainkrad_runner::logins::capture_value_on_pty(
        &state,
        "gemini",
        &scratch,
        &[],
        move |prompt| {
            heard.lock().unwrap().push(format!("{prompt:?}"));
            matches!(prompt, ainkrad_runner::logins::Prompt::Code)
                .then(|| "4/0made-up-code".to_owned())
        },
    )
    .unwrap();
    assert!(
        started.elapsed() < Duration::from_secs(30),
        "it waited for the screen to close"
    );
    let asked = asked.lock().unwrap().clone();
    assert_eq!(asked.len(), 2, "{asked:?}");
    let ainkrad_protocol::api::LoginValue::Subscription { files, .. } = value else {
        panic!("files expected")
    };
    let read = |path: &str| {
        String::from_utf8(
            base64::Engine::decode(&base64::engine::general_purpose::STANDARD, &files[path])
                .unwrap(),
        )
        .unwrap()
    };
    assert_eq!(
        read(".gemini/oauth_creds.json"),
        r#"{"refresh_token":"4/0made-up-code"}"#
    );
    assert!(read(".gemini/settings.json").contains("oauth-personal"));
    assert!(!scratch.exists(), "the scratch folder stayed");
}

/// Antigravity's Google sign-in: `agy login` takes no folder, so its HOME is the login folder, and
/// it keeps the sign-in in a file there (not the keychain), which is what Core keeps.
#[test]
fn a_login_with_no_folder_of_its_own_runs_with_its_home_there() {
    // agy, made up: checks its HOME and file storage, asks for the code, writes its token file.
    let script = r#"[ "$HOME" = "$AINKRAD_AGENT_HOME" ] || exit 9
[ "$AGY_CLI_FORCE_FILE_TOKEN_STORAGE" = 1 ] || exit 8
echo "Open this URL in a browser to sign in with Google:"
echo "  https://accounts.example.com/o/oauth2/auth?x=1"
printf 'Paste the authorization code (or full callback URL) and press Enter: '
read -r code
mkdir -p "$HOME/.gemini/antigravity-cli"
printf '{"refresh_token":"%s"}' "$code" > "$HOME/.gemini/antigravity-cli/antigravity-oauth-token-unified"
printf 'session' > "$HOME/.gemini/antigravity-cli/antigravity-oauth-token-unified-session"
: > "$HOME/.gemini/antigravity-cli/antigravity-oauth-token-empty"
printf 'not a token' > "$HOME/.gemini/antigravity-cli/settings.json"
echo "Signed in as dana@example.com""#;
    let config = format!(
        r#"[agents.gemini]
name = "Antigravity"
command = ["agy", "acp"]

[agents.gemini.login]
command = ["sh", "-c", {script:?}]
command_home_env = "HOME"
home_env = "AINKRAD_AGENT_HOME"
files = [".gemini/antigravity-cli/antigravity-oauth-token*"]
env = {{ AGY_CLI_FORCE_FILE_TOKEN_STORAGE = "1" }}
token_env = "GEMINI_API_KEY"
"#
    );
    let (root, state) = machine("http://127.0.0.1:9", &config);
    let scratch = root.path().join(".capture-gemini");
    let asked = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let heard = std::sync::Arc::clone(&asked);
    let (value, email) = ainkrad_runner::logins::capture_value_on_pty(
        &state,
        "gemini",
        &scratch,
        &[],
        move |prompt| {
            heard.lock().unwrap().push(format!("{prompt:?}"));
            matches!(prompt, ainkrad_runner::logins::Prompt::Code)
                .then(|| "4/0made-up-code".to_owned())
        },
    )
    .unwrap();
    let asked = asked.lock().unwrap().clone();
    assert_eq!(asked.len(), 2, "{asked:?}");
    assert_eq!(email.as_deref(), Some("dana@example.com"));
    let ainkrad_protocol::api::LoginValue::Subscription { env, files } = value else {
        panic!("files expected")
    };
    // A sign-in, not a key: the key's variable stays unset.
    assert!(env.is_empty());
    // Every token file it wrote, whatever its version names it; nothing else of its folder, and no
    // empty file.
    assert_eq!(
        files.keys().collect::<Vec<_>>(),
        [
            ".gemini/antigravity-cli/antigravity-oauth-token-unified",
            ".gemini/antigravity-cli/antigravity-oauth-token-unified-session",
        ]
    );
    let token = base64::Engine::decode(
        &base64::engine::general_purpose::STANDARD,
        &files[".gemini/antigravity-cli/antigravity-oauth-token-unified"],
    )
    .unwrap();
    assert_eq!(token, br#"{"refresh_token":"4/0made-up-code"}"#);
    assert!(!scratch.exists(), "the scratch folder stayed");
}

#[tokio::test]
async fn a_session_runs_on_its_login_and_sends_back_a_refreshed_copy() {
    let (url, core) = fake_core(vec![(200, r#"{"version":4}"#.to_owned())]);
    let (_root, state) = machine(&url, "");
    let seen_env = state.dir().join("agent-env.txt");
    let fake = env!("CARGO_BIN_EXE_fake-agent");
    let script = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/codex.jsonl");
    // The agent records what it got, then refreshes its auth.json, as Codex does.
    let start_agent = format!(
        "env > '{}'; printf '{{\"token\":\"refreshed-token-0123456789\"}}' > \"$CODEX_HOME/auth.json\"; exec '{fake}' '{script}'",
        seen_env.display()
    );
    let codex = AgentConfig {
        name: "Codex".into(),
        command: vec!["sh".into(), "-c".into(), start_agent],
        ask_mode: None,
        authenticate: None,
        env: Default::default(),
        login: Some(LoginConfig {
            command: vec!["true".into()],
            token_env: None,
            token_pattern: None,
            home_env: Some("CODEX_HOME".into()),
            files: vec!["auth.json".into()],
            ..Default::default()
        }),
    };
    let config = Config {
        max_sessions: 2,
        agents: BTreeMap::from([("codex".into(), codex)]),
    };
    let (up, mut from) = mpsc::channel(1024);
    let mut sessions = Sessions::new(state.dir(), config, "ak_run_secret", up);

    let id = SessionId::generate();
    let login = Login {
        id: Some("lgn_codex".to_owned().into()),
        version: 3,
        env: BTreeMap::from([("CODEX_API_KEY".into(), "codex-key-0123456789abcdef".into())]),
        files: BTreeMap::from([("auth.json".into(), "eyJ0b2tlbiI6Im9sZCJ9".into())]), // {"token":"old"}
    };
    sessions.handle(Down::SessionStart(Box::new(SessionStart {
        session_id: id.clone(),
        agent: "codex".into(),
        repo_url: None,
        repos: Vec::new(),
        focus: None,
        branch: Some("ainkrad/test".into()),
        base: "HEAD".into(),
        prompt: "Go".into(),
        attachments: Vec::new(),
        mode: None,
        model: None,
        env: BTreeMap::new(),
        login: Some(login),
        github: Some(GitHub {
            token: "gho_session_token_0123456789".into(),
            ..Default::default()
        }),
        resume: None,
        branch_prefix: None,
        notes: false,
        brief: None,
    })));
    loop {
        let frame = timeout(Duration::from_secs(10), from.recv())
            .await
            .unwrap()
            .unwrap();
        if let Up::SessionEvents { events, .. } = frame
            && events
                .iter()
                .any(|row| matches!(row.update, Update::TurnEnd { .. }))
        {
            break;
        }
    }

    let folder = state.dir().join("logins").join(id.as_str());
    let env = std::fs::read_to_string(&seen_env).unwrap();
    assert!(
        env.contains("CODEX_API_KEY=codex-key-0123456789abcdef"),
        "{env}"
    );
    assert!(
        env.contains(&format!("CODEX_HOME={}", folder.display())),
        "{env}"
    );
    // Core's GitHub token reaches git through its helper and `gh` through `bin/gh`: never the
    // agent's environment, which every program it starts inherits.
    assert!(!env.contains("gho_session_token_0123456789"), "{env}");
    assert!(
        env.contains("GIT_CONFIG_KEY_1=credential.https://github.com.helper"),
        "{env}"
    );
    assert!(env.contains("git-credential"), "{env}");
    let mode = |path: &Path| std::fs::metadata(path).unwrap().permissions().mode() & 0o777;
    assert_eq!(
        (mode(&folder), mode(&folder.join("auth.json"))),
        (0o700, 0o600)
    );

    // Ending the session sends the refreshed file back, from the version it started on.
    sessions.handle(Down::SessionEnd { session_id: id });
    let seen = tokio::task::spawn_blocking(move || core.join().unwrap());
    let seen = timeout(Duration::from_secs(10), seen)
        .await
        .unwrap()
        .unwrap();
    let body: String = seen[0].split_whitespace().collect();
    assert!(
        seen[0].starts_with("PUT /api/runner/logins/lgn_codex"),
        "{}",
        seen[0]
    );
    assert!(body.contains(r#""base_version":3"#), "{body}");
    // {"token":"refreshed-token-0123456789"}
    assert!(
        body.contains("eyJ0b2tlbiI6InJlZnJlc2hlZC10b2tlbi0wMTIzNDU2Nzg5In0="),
        "{body}"
    ); // Then the session's folder goes, and the account's files with it.
    for _ in 0..50 {
        if !folder.exists() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    assert!(!folder.exists(), "the login stayed on the machine");
}
