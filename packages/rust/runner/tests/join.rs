//! `join` against a fake Core: one thread answering canned JSON, one request per connection.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::os::unix::fs::PermissionsExt;

use ainkrad_runner::join::{join, leave};
use ainkrad_runner::state::State;
use common::fake_core;

mod common;

const DEVICE: &str = r#"{"id":"dev_01JF8Z0000000000000000000A","name":"box","kind":"runner","platform":"linux-x64","created_at":"2026-12-05T10:00:00Z"}"#;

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

#[test]
fn a_dead_pairing_is_replaced_and_a_live_one_kept() {
    let me = format!(r#"{{"device":{DEVICE},"core":{{"name":"Home","version":"0.0.0","api":1}}}}"#);
    let claimed = |token: &str| format!(r#"{{"token":"{token}","device":{DEVICE}}}"#);
    let refused = r#"{"error":{"code":"unauthenticated","message":"Unknown token."}}"#.to_owned();
    let (url, core) = fake_core(vec![
        (200, claimed("ak_run_old")),
        (200, me.clone()),
        // A second join while Core still knows the machine: kept.
        (200, me.clone()),
        // Core was reset: the saved token is refused, so the join goes ahead.
        (401, refused),
        (200, claimed("ak_run_new")),
        (200, me),
    ]);
    let root = tempfile::tempdir().unwrap();
    let state = State::at(root.path().join("machine"));

    assert!(
        join(&state, &url, "abcd-1234", None)
            .unwrap()
            .replaced
            .is_none()
    );
    let again = join(&state, &url, "abcd-1234", None)
        .unwrap_err()
        .to_string();
    assert!(again.contains("already joined"), "{again}");
    let joined = join(&state, &url, "efgh-5678", None).unwrap();

    assert_eq!(joined.replaced.as_deref(), Some(url.as_str()));
    assert_eq!(state.credentials().unwrap().unwrap().token, "ak_run_new");
    let seen = core.join().unwrap();
    assert!(seen[2].starts_with("GET /api/me") && seen[2].contains("Bearer ak_run_old"));
}
