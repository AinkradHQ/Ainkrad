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
    let agent = |empty_files: Vec<String>| AgentConfig {
        name: "Antigravity".into(),
        command: vec!["true".into()],
        ask_mode: None,
        authenticate: None,
        env: Default::default(),
        login: Some(LoginConfig {
            home_env: Some("AINKRAD_AGENT_HOME".into()),
            empty_files,
            ..Default::default()
        }),
    };
    let config = agent(vec![empty.into()]);
    let folder = root.path().join("s1");
    apply(&folder, &config, Some(&login), false, &Redactor::new()).unwrap();
    assert_eq!(fs::read(folder.join(empty)).unwrap(), b"");
    let permissions = fs::metadata(folder.join(empty)).unwrap().permissions();
    assert_eq!(
        std::os::unix::fs::PermissionsExt::mode(&permissions) & 0o777,
        0o600
    );
    let outside = agent(vec!["../outside".into()]);
    assert!(
        apply(
            &root.path().join("s2"),
            &outside,
            Some(&login),
            false,
            &Redactor::new()
        )
        .is_err()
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
