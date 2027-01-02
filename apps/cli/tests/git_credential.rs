//! E3-12: the real git, asking the real `ainkrad git-credential`, through the config a session
//! gets. github.com gets Core's token, even over a machine-wide helper, and never the machine's
//! own; other hosts keep the machine's own setup.
#![allow(clippy::unwrap_used)]

use std::io::Write;
use std::path::Path;
use std::process::{Command, Stdio};

const TOKEN: &str = "gho_a_test_token_0123456789";

fn fill(home: &Path, env: &std::collections::BTreeMap<String, String>, host: &str) -> String {
    fill_path(home, env, host, "example/demo.git")
}

fn fill_path(
    home: &Path,
    env: &std::collections::BTreeMap<String, String>,
    host: &str,
    path: &str,
) -> String {
    let mut git = Command::new("git")
        .args(["credential", "fill"])
        .env("HOME", home)
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_TERMINAL_PROMPT", "0")
        .envs(env)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    let asked = format!("protocol=https\nhost={host}\npath={path}\n\n");
    git.stdin
        .take()
        .unwrap()
        .write_all(asked.as_bytes())
        .unwrap();
    String::from_utf8(git.wait_with_output().unwrap().stdout).unwrap()
}

#[test]
fn git_gets_the_token_for_github_only() {
    let root = tempfile::tempdir().unwrap();
    let (home, state) = (root.path().join("home"), root.path().join("machine dir's"));
    std::fs::create_dir_all(&home).unwrap();
    // The machine's own helper, like the keychain: answers every host.
    std::fs::write(
        home.join(".gitconfig"),
        "[credential]\n\thelper = \"!f() { echo username=me; echo password=machine-own; }; f\"\n",
    )
    .unwrap();
    // A session's own GitHub folder, as its start writes it.
    let folder = state.join("github/ses_1");
    std::fs::create_dir_all(&folder).unwrap();
    std::fs::write(folder.join("token"), TOKEN).unwrap();
    let env = ainkrad_runner::github::env(Some(&folder), Path::new(env!("CARGO_BIN_EXE_ainkrad")));
    assert!(!env.values().any(|value| value.contains(TOKEN)), "{env:?}");

    let github = fill(&home, &env, "github.com");
    assert!(
        github.contains("username=x-access-token") && github.contains(&format!("password={TOKEN}")),
        "{github}"
    );
    // A repo of another owner gets that owner's token, which needs git to pass the repo's path.
    std::fs::write(folder.join("owners"), "harbor-labs gho_harbor_token\n").unwrap();
    let harbor = fill_path(&home, &env, "github.com", "Harbor-Labs/web.git");
    assert!(harbor.contains("password=gho_harbor_token"), "{harbor}");
    let other = fill(&home, &env, "gitlab.com");
    assert!(
        other.contains("password=machine-own") && !other.contains(TOKEN),
        "{other}"
    );
    // Without Core's GitHub login, github.com gets nothing: never the machine's own.
    let none = ainkrad_runner::github::env(Some(&root.path().join("empty")), Path::new("/x"));
    let bare = fill(&home, &none, "github.com");
    assert!(!bare.contains("machine-own"), "{bare}");
    assert!(fill(&home, &none, "gitlab.com").contains("password=machine-own"));
}
