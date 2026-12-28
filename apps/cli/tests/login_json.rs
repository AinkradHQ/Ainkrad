//! `ainkrad login <agent> --json`, as the app drives it: a fake login on a pseudo-terminal prints
//! a URL, asks for a code, reads it and prints a token. The steps arrive as JSON lines and Core
//! gets the login; the token never reaches stdout. Stopped, it leaves no login and no folder.
#![allow(clippy::unwrap_used)]

use std::io::{BufRead, BufReader, Lines, Read, Write};
use std::net::TcpListener;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdout, Command, Stdio};
use std::time::{Duration, Instant};

const TOKEN: &str = "sk-ant-oat01-fake_token_for_tests_0123456789";

/// Answers one request with the account and returns the request.
fn fake_core() -> (String, std::thread::JoinHandle<String>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    let seen = std::thread::spawn(move || {
        let (stream, _) = listener.accept().unwrap();
        let mut reader = BufReader::new(stream);
        let (mut head, mut length) = (String::new(), 0);
        loop {
            let mut line = String::new();
            reader.read_line(&mut line).unwrap();
            if let Some(value) = line.to_ascii_lowercase().strip_prefix("content-length:") {
                length = value.trim().parse().unwrap();
            }
            if line == "\r\n" {
                break;
            }
            head.push_str(&line);
        }
        let mut body = vec![0; length];
        reader.read_exact(&mut body).unwrap();
        let account = r#"{"id":"lgn_1","agent":"claude","label":"me@example.com","priority":1,"state":"ready","limited_until":null,"kind":"subscription","version":7,"updated_at":"2026-12-14T10:00:00Z","updated_by":"dev_1"}"#;
        let reply = format!(
            "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{account}",
            account.len()
        );
        reader.get_mut().write_all(reply.as_bytes()).unwrap();
        format!("{head}{}", String::from_utf8(body).unwrap())
    });
    (url, seen)
}

/// A computer connected to Core at `url`, whose claude login runs `script`.
struct Setup {
    root: tempfile::TempDir,
    cli: PathBuf,
    machine: PathBuf,
}

impl Setup {
    fn new(url: &str, script: &str) -> Self {
        let root = tempfile::tempdir().unwrap();
        let cli = root.path().join("cli.json");
        std::fs::write(
            &cli,
            format!(r#"{{"core_url":"{url}","core_name":"Core","device_id":"dev_1","token":"ak_app_secret"}}"#),
        )
        .unwrap();
        let machine = root.path().join("machine");
        std::fs::create_dir_all(&machine).unwrap();
        std::fs::write(
            machine.join("config.toml"),
            format!(
                "[agents.claude]\nname = \"Claude\"\ncommand = [\"true\"]\n[agents.claude.login]\ncommand = [\"sh\", \"-c\", {script:?}]\ntoken_env = \"CLAUDE_CODE_OAUTH_TOKEN\"\ntoken_pattern = \"sk-ant-oat01-[A-Za-z0-9_-]+\"\n"
            ),
        )
        .unwrap();
        // The browser opener is a stub that records what it was asked to open.
        let bin = root.path().join("bin");
        std::fs::create_dir_all(&bin).unwrap();
        for opener in ["open", "xdg-open"] {
            let stub = bin.join(opener);
            let record = format!(
                "#!/bin/sh\necho \"$1\" > '{}'\n",
                root.path().join("opened.txt").display()
            );
            std::fs::write(&stub, record).unwrap();
            std::fs::set_permissions(&stub, std::fs::Permissions::from_mode(0o755)).unwrap();
        }
        Self { root, cli, machine }
    }

    fn path(&self, name: &str) -> PathBuf {
        self.root.path().join(name)
    }

    /// `ainkrad login claude --json` with `more` arguments, and its stdout as lines.
    fn login(&self, more: &[&str]) -> (Child, Lines<BufReader<ChildStdout>>) {
        let mut login = Command::new(env!("CARGO_BIN_EXE_ainkrad"))
            .args(["login", "claude", "--json"])
            .args(more)
            .env("AINKRAD_CLI_CONFIG", &self.cli)
            .env("AINKRAD_MACHINE_DIR", &self.machine)
            .env(
                "PATH",
                format!("{}:/usr/bin:/bin", self.path("bin").display()),
            )
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap();
        let lines = BufReader::new(login.stdout.take().unwrap()).lines();
        (login, lines)
    }
}

fn next(lines: &mut Lines<BufReader<ChildStdout>>) -> serde_json::Value {
    serde_json::from_str(&lines.next().unwrap().unwrap()).unwrap()
}

/// Prints a URL, asks for a code (`ABC-123`), then prints who logged in and the token.
fn script(pid_file: &Path) -> String {
    format!(
        r#"echo $$ > '{}'; [ -t 0 ] || exit 9; echo 'Open https://login.example/auth?x=1 to log in'; printf 'Paste code here: '; read code; [ "$code" = "ABC-123" ] || exit 8; echo 'Logged in as me@example.com'; echo "Your token: {TOKEN}""#,
        pid_file.display()
    )
}

/// What the stub browser wrote to `path`, within a few seconds: the login starts it and goes on without waiting, so
/// on a busy machine it may not have run yet when the login is done.
fn written(path: &Path) -> String {
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let text = std::fs::read_to_string(path).unwrap_or_default();
        // `echo` writes the whole line at once; an empty file is one still being written.
        if text.ends_with('\n') || Instant::now() >= deadline {
            return text;
        }
        std::thread::sleep(Duration::from_millis(50));
    }
}

/// Whether process `pid` (from `pid_file`) is gone, within a few seconds.
fn gone(pid_file: &Path) -> bool {
    let pid = std::fs::read_to_string(pid_file).unwrap();
    let deadline = Instant::now() + Duration::from_secs(5);
    while Instant::now() < deadline {
        let alive = Command::new("kill")
            .args(["-0", pid.trim()])
            .stderr(Stdio::null())
            .status()
            .unwrap();
        if !alive.success() {
            return true;
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    false
}

#[test]
fn the_app_login_says_each_step_and_stores_the_token_on_core() {
    let (url, core) = fake_core();
    let probe = tempfile::tempdir().unwrap();
    let setup = Setup::new(&url, &script(&probe.path().join("pid")));
    let (mut login, mut lines) = setup.login(&[]);
    let mut stdin = login.stdin.take().unwrap();
    assert_eq!(
        next(&mut lines),
        serde_json::json!({ "step": "open", "url": "https://login.example/auth?x=1" })
    );
    assert_eq!(next(&mut lines), serde_json::json!({ "step": "code" }));
    writeln!(stdin, "ABC-123").unwrap();
    assert_eq!(
        next(&mut lines),
        serde_json::json!({ "step": "done", "version": 7, "id": "lgn_1", "label": "me@example.com" })
    );
    let rest: String = lines.map(Result::unwrap).collect();
    assert!(rest.is_empty(), "{rest}");
    assert!(login.wait().unwrap().success());

    let seen = core.join().unwrap();
    assert!(
        seen.starts_with("POST /api/logins ") && seen.contains("Bearer ak_app_secret"),
        "{seen}"
    );
    let body: String = seen.split_whitespace().collect();
    // Labelled by the email the login printed.
    assert!(
        body.contains(r#""agent":"claude""#) && body.contains(r#""label":"me@example.com""#),
        "{body}"
    );
    assert!(
        body.contains(&format!(r#""CLAUDE_CODE_OAUTH_TOKEN":"{TOKEN}""#)),
        "{body}"
    );
    assert_eq!(
        written(&setup.path("opened.txt")).trim(),
        "https://login.example/auth?x=1"
    );
}

#[test]
fn logging_in_to_an_account_again_replaces_it() {
    let (url, core) = fake_core();
    let probe = tempfile::tempdir().unwrap();
    let setup = Setup::new(&url, &script(&probe.path().join("pid")));
    let (mut login, mut lines) = setup.login(&["--account", "lgn_1"]);
    let mut stdin = login.stdin.take().unwrap();
    next(&mut lines);
    next(&mut lines);
    writeln!(stdin, "ABC-123").unwrap();
    assert_eq!(next(&mut lines)["id"], "lgn_1");
    assert!(login.wait().unwrap().success());
    let seen = core.join().unwrap();
    assert!(seen.starts_with("PUT /api/logins/lgn_1 "), "{seen}");
    let body: String = seen.split_whitespace().collect();
    assert!(
        body.contains(r#""agent":"claude""#) && !body.contains(r#""label""#),
        "{body}"
    );
}

#[test]
fn a_stopped_app_login_stops_the_agent_and_leaves_no_folder() {
    let probe = tempfile::tempdir().unwrap();
    // No Core answers: a stopped login sends nothing.
    let setup = Setup::new("http://127.0.0.1:9", &script(&probe.path().join("pid")));
    let scratch = setup.path(".capture-claude");

    // The app quits: SIGTERM while the login waits for its code.
    let (mut login, mut lines) = setup.login(&[]);
    next(&mut lines);
    assert_eq!(next(&mut lines)["step"], "code");
    assert!(scratch.exists());
    let pid = login.id().to_string();
    assert!(
        Command::new("kill")
            .args(["-TERM", &pid])
            .status()
            .unwrap()
            .success()
    );
    assert_eq!(login.wait().unwrap().code(), Some(143));
    assert!(
        gone(&probe.path().join("pid")),
        "the agent's login still runs"
    );
    assert!(!scratch.exists());

    // The app closes the sheet: stdin closes instead of a code.
    let (mut login, mut lines) = setup.login(&[]);
    next(&mut lines);
    next(&mut lines);
    drop(login.stdin.take());
    assert_eq!(
        next(&mut lines),
        serde_json::json!({ "step": "error", "message": "The login was cancelled." })
    );
    assert!(!login.wait().unwrap().success());
    assert!(
        gone(&probe.path().join("pid")),
        "the agent's login still runs"
    );
    assert!(!scratch.exists());
}

#[test]
fn a_sigterm_with_the_input_closing_at_once_still_exits_143() {
    let probe = tempfile::tempdir().unwrap();
    let setup = Setup::new("http://127.0.0.1:9", &script(&probe.path().join("pid")));
    let scratch = setup.path(".capture-claude");
    // Repeated: the stop and the closing input race each other.
    for _ in 0..5 {
        let (mut login, mut lines) = setup.login(&[]);
        next(&mut lines);
        assert_eq!(next(&mut lines)["step"], "code");
        let pid = login.id().to_string();
        assert!(
            Command::new("kill")
                .args(["-TERM", &pid])
                .status()
                .unwrap()
                .success()
        );
        drop(login.stdin.take());
        assert_eq!(login.wait().unwrap().code(), Some(143));
        assert!(!scratch.exists());
    }
}

#[test]
fn a_failed_app_login_says_why_in_one_error_step() {
    let root = tempfile::tempdir().unwrap();
    let machine = root.path().join("machine");
    std::fs::create_dir_all(&machine).unwrap();
    std::fs::write(
        machine.join("config.toml"),
        "[agents.codex]\nname = \"Codex\"\ncommand = [\"true\"]\n[agents.codex.login]\ncommand = [\"sh\", \"-c\", \"echo nope; exit 1\"]\nhome_env = \"CODEX_HOME\"\nfiles = [\"auth.json\"]\n",
    )
    .unwrap();
    let cli = root.path().join("cli.json");
    // No Core answers: the login fails before any request.
    std::fs::write(
        &cli,
        r#"{"core_url":"http://127.0.0.1:9","core_name":"Core","device_id":"dev_1","token":"ak_app_secret"}"#,
    )
    .unwrap();
    let out = Command::new(env!("CARGO_BIN_EXE_ainkrad"))
        .args(["login", "codex", "--json"])
        .env("AINKRAD_CLI_CONFIG", &cli)
        .env("AINKRAD_MACHINE_DIR", &machine)
        .stdin(Stdio::null())
        .output()
        .unwrap();
    assert!(!out.status.success());
    let step: serde_json::Value = serde_json::from_slice(&out.stdout).unwrap();
    assert_eq!(step["step"], "error");
    assert!(
        step["message"]
            .as_str()
            .unwrap()
            .contains("didn't finish the login"),
        "{step}"
    );
}

#[test]
fn github_with_json_says_where_it_connects() {
    let out = Command::new(env!("CARGO_BIN_EXE_ainkrad"))
        .args(["login", "github", "--json"])
        .env("AINKRAD_CLI_CONFIG", "/nonexistent/cli.json")
        .stdin(Stdio::null())
        .output()
        .unwrap();
    assert!(!out.status.success());
    let step: serde_json::Value = serde_json::from_slice(&out.stdout).unwrap();
    assert_eq!(step["step"], "error");
    assert!(
        step["message"].as_str().unwrap().contains("Logins page"),
        "{step}"
    );
}

/// Claude Code's own browser sign-in: it offers to take a code, then finishes without one, drawing a spinner
/// meanwhile. The login must keep reading while it waits for a code, or the agent blocks on its full screen and
/// never finishes (2026-12-25 walk: the sheet sat at "Paste the code" after the browser said it was done).
#[test]
fn a_login_that_finishes_without_its_code_is_done_while_the_code_still_waits() {
    let (url, core) = fake_core();
    let spinner = r#"i=0; while [ $i -lt 4000 ]; do printf '\r  Finishing sign-in... %s' $i; i=$((i+1)); done"#;
    let script = format!(
        r#"echo 'Open https://login.example/auth?x=1 to log in'; echo 'Paste code here if prompted >'; {spinner}; echo; echo 'Logged in as me@example.com'; echo "{TOKEN}"; echo 'Store this token securely.'"#
    );
    let setup = Setup::new(&url, &script);
    let (mut login, mut lines) = setup.login(&[]);
    // The app keeps stdin open: nobody types a code.
    let _stdin = login.stdin.take().unwrap();
    next(&mut lines);
    assert_eq!(next(&mut lines), serde_json::json!({ "step": "code" }));
    assert_eq!(next(&mut lines)["step"], "done");
    assert!(login.wait().unwrap().success());
    let body: String = core.join().unwrap().split_whitespace().collect();
    assert!(
        body.contains(&format!(r#""CLAUDE_CODE_OAUTH_TOKEN":"{TOKEN}""#)),
        "{body}"
    );
}
