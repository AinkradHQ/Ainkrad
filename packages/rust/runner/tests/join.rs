//! `join` against a fake Core: one thread answering canned JSON, one request per connection.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::os::unix::fs::PermissionsExt;
use std::thread;

use ainkrad_runner::join::{join, leave};
use ainkrad_runner::state::State;

const DEVICE: &str = r#"{"id":"dev_01JF8Z0000000000000000000A","name":"box","kind":"runner","platform":"linux-x64","created_at":"2026-12-05T10:00:00Z"}"#;

/// Serves `answers` in order, as (status, body), and returns Core's address and the requests seen.
fn fake_core(answers: Vec<(u16, String)>) -> (String, thread::JoinHandle<Vec<String>>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    let handle = thread::spawn(move || {
        let mut seen = Vec::new();
        for (status, body) in answers {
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
            let mut body_in = vec![0; length];
            reader.read_exact(&mut body_in).unwrap();
            seen.push(format!("{head}{}", String::from_utf8(body_in).unwrap()));
            let reply = format!(
                "HTTP/1.1 {status} X\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{body}",
                body.len()
            );
            reader.get_mut().write_all(reply.as_bytes()).unwrap();
        }
        seen
    });
    (url, handle)
}

#[test]
fn join_saves_the_token_privately_and_writes_the_default_config() {
    let (url, core) = fake_core(vec![
        (
            200,
            format!(r#"{{"token":"ak_run_secret","device":{DEVICE}}}"#),
        ),
        (
            200,
            format!(r#"{{"device":{DEVICE},"core":{{"name":"Home","version":"0.0.0","api":1}}}}"#),
        ),
    ]);
    let root = tempfile::tempdir().unwrap();
    let state = State::at(root.path().join("machine"));

    let joined = join(&state, &format!("{url}/"), "abcd-1234", Some("box".into())).unwrap();

    assert_eq!(joined.core_name, "Home");
    assert!(joined.config_written);
    let credentials = state.credentials().unwrap().unwrap();
    assert_eq!(
        (credentials.core_url.as_str(), credentials.token.as_str()),
        (url.as_str(), "ak_run_secret")
    );
    let mode = std::fs::metadata(state.dir().join("credentials.json"))
        .unwrap()
        .permissions()
        .mode();
    assert_eq!(mode & 0o777, 0o600);

    let seen = core.join().unwrap();
    assert!(seen[0].starts_with("POST /api/pair/claim"));
    let claim: String = seen[0].split_whitespace().collect();
    assert!(
        claim.contains(r#""kind":"runner""#) && claim.contains(r#""name":"box""#),
        "{claim}"
    );
    assert!(seen[1].starts_with("GET /api/me") && seen[1].contains("Bearer ak_run_secret"));

    let again = join(&state, &url, "abcd-1234", None)
        .unwrap_err()
        .to_string();
    assert!(again.contains("already joined"), "{again}");
}

#[test]
fn a_refused_code_shows_cores_message_and_saves_nothing() {
    let (url, _core) = fake_core(vec![(
        422,
        r#"{"error":{"code":"invalid","message":"This code doesn't work."}}"#.to_owned(),
    )]);
    let root = tempfile::tempdir().unwrap();
    let state = State::at(root.path().join("machine"));

    let error = join(&state, &url, "nope", None).unwrap_err().to_string();

    assert_eq!(error, "Core said: This code doesn't work.");
    assert!(!state.dir().exists());
}

#[test]
fn an_unreachable_core_is_named() {
    let root = tempfile::tempdir().unwrap();
    let error = join(&State::at(root.path()), "http://127.0.0.1:9", "x", None)
        .unwrap_err()
        .to_string();
    assert!(
        error.starts_with("Couldn't talk to Core at http://127.0.0.1:9"),
        "{error}"
    );
}

/// A machine joined to `url`, without talking to it.
fn joined(url: &str) -> (tempfile::TempDir, State) {
    let root = tempfile::tempdir().unwrap();
    let state = State::at(root.path().join("machine"));
    let credentials = format!(
        r#"{{"core_url":"{url}","device_id":"dev_01JF8Z0000000000000000000A","token":"ak_run_secret"}}"#
    );
    std::fs::create_dir_all(state.dir().join("work/ses_1")).unwrap();
    std::fs::write(state.dir().join("credentials.json"), credentials).unwrap();
    (root, state)
}

#[test]
fn leave_has_core_forget_the_machine_and_deletes_its_folder() {
    // 204, then a Core that already removed it (401): both end with the folder gone.
    for status in [204, 401] {
        let body = match status {
            204 => String::new(),
            _ => r#"{"error":{"code":"unauthenticated","message":"Sign in again."}}"#.to_owned(),
        };
        let (url, core) = fake_core(vec![(status, body)]);
        let (_root, state) = joined(&url);

        assert_eq!(leave(&state).unwrap(), url);

        assert!(!state.dir().exists());
        let seen = core.join().unwrap();
        assert!(seen[0].starts_with("DELETE /api/me") && seen[0].contains("Bearer ak_run_secret"));
    }
}

#[test]
fn leave_keeps_the_token_while_core_is_unreachable() {
    let (_root, state) = joined("http://127.0.0.1:9");
    let error = leave(&state).unwrap_err().to_string();
    assert!(error.starts_with("Couldn't talk to Core"), "{error}");
    assert!(state.credentials().unwrap().is_some());
}
