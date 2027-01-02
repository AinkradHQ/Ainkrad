//! A real origin repo in a temporary folder, and `git` run in it, for the workspace tests.
#![allow(clippy::unwrap_used, dead_code)]

use std::fs;
use std::path::Path;
use std::process::Command;

pub fn git(dir: &Path, args: &[&str]) -> String {
    let out = Command::new("git")
        .current_dir(dir)
        .args([
            "-c",
            "user.name=Test",
            "-c",
            "user.email=test@example.com",
            "-c",
            "init.defaultBranch=main",
        ])
        .args(args)
        .output()
        .unwrap();
    assert!(
        out.status.success(),
        "git {args:?}: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    String::from_utf8_lossy(&out.stdout).trim().to_owned()
}

/// An origin with `main` (README) and `dev` (README + dev.txt).
pub fn origin(dir: &Path) -> String {
    fs::create_dir_all(dir).unwrap();
    git(dir, &["init", "-q"]);
    fs::write(dir.join("README.md"), "hello\n").unwrap();
    git(dir, &["add", "."]);
    git(dir, &["commit", "-qm", "first"]);
    git(dir, &["checkout", "-qb", "dev"]);
    fs::write(dir.join("dev.txt"), "dev\n").unwrap();
    git(dir, &["add", "."]);
    git(dir, &["commit", "-qm", "dev"]);
    git(dir, &["checkout", "-q", "main"]);
    dir.to_string_lossy().into_owned()
}
