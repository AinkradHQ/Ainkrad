//! E3-12: the real git, asking the real `ainkrad git-credential`, through the config a session
//! gets. github.com gets Core's token, even over a machine-wide helper; other hosts keep the
//! machine's own setup.
#![allow(clippy::unwrap_used)]

use std::io::Write;
use std::path::Path;
use std::process::{Command, Stdio};

const TOKEN: &str = "gho_a_test_token_0123456789";

fn fill(home: &Path, env: &std::collections::BTreeMap<String, String>, host: &str) -> String {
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
    let asked = format!("protocol=https\nhost={host}\npath=example/demo.git\n\n");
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
    std::fs::create_dir_all(state.join("logins/github")).unwrap();
    std::fs::write(state.join("logins/github/token"), TOKEN).unwrap();
    let env = ainkrad_runner::github::env(&state, Path::new(env!("CARGO_BIN_EXE_ainkrad")));
    assert_eq!(env["GH_TOKEN"], TOKEN);

    let github = fill(&home, &env, "github.com");
    assert!(
        github.contains("username=x-access-token") && github.contains(&format!("password={TOKEN}")),
        "{github}"
    );
    let other = fill(&home, &env, "gitlab.com");
    assert!(
        other.contains("password=machine-own") && !other.contains(TOKEN),
        "{other}"
    );
    // Without a GitHub login nothing is set: github.com uses the machine's own helper too.
    let none = ainkrad_runner::github::env(&root.path().join("empty"), Path::new("/x"));
    assert!(fill(&home, &none, "github.com").contains("password=machine-own"));
}
