//! A project terminal's checkout: on the branch, caught up on every open, and a stalled
//! transfer that gives the git lock back.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::path::Path;
use std::process::Command;
use std::time::{Duration, Instant};

use ainkrad_runner::workspace::Workspace;

fn git(dir: &Path, args: &[&str]) -> String {
    let out = Command::new("git")
        .current_dir(dir)
        .args(["-c", "user.name=t", "-c", "user.email=t@example.com"])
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

/// A bare repo on `main` with one commit, and a clone to push more from.
fn origin(root: &Path) -> (String, std::path::PathBuf) {
    let bare = root.join("origin.git");
    git(
        root,
        &[
            "init",
            "--quiet",
            "--bare",
            "-b",
            "main",
            bare.to_str().unwrap(),
        ],
    );
    let seed = root.join("seed");
    git(
        root,
        &[
            "clone",
            "--quiet",
            bare.to_str().unwrap(),
            seed.to_str().unwrap(),
        ],
    );
    std::fs::write(seed.join("README.md"), "one\n").unwrap();
    git(&seed, &["add", "README.md"]);
    git(&seed, &["commit", "--quiet", "-m", "One"]);
    git(&seed, &["push", "--quiet", "origin", "HEAD:main"]);
    (bare.to_str().unwrap().to_owned(), seed)
}

#[test]
fn it_opens_on_the_branch_and_catches_up_each_time() {
    let root = tempfile::tempdir().unwrap();
    let (url, seed) = origin(root.path());
    let workspace = Workspace::at(root.path().join("machine"));
    let stall = Duration::from_secs(30);

    let work = workspace
        .prepare_project("terminals/prj_1/demo", &url, "HEAD", "trm_1", stall)
        .unwrap();
    assert_eq!(
        git(&work, &["branch", "--show-current"]),
        "main",
        "on the branch, not detached"
    );
    assert_eq!(
        git(&work, &["rev-parse", "--abbrev-ref", "@{u}"]),
        "origin/main"
    );

    std::fs::write(seed.join("README.md"), "two\n").unwrap();
    git(&seed, &["commit", "--quiet", "-am", "Two"]);
    git(&seed, &["push", "--quiet", "origin", "HEAD:main"]);
    let again = workspace
        .prepare_project("terminals/prj_1/demo", &url, "HEAD", "trm_1", stall)
        .unwrap();
    assert_eq!(again, work);
    assert_eq!(
        git(&work, &["log", "-1", "--format=%s"]),
        "Two",
        "fetched and caught up"
    );

    // Local work is never overwritten: an edit stays, and so does the commit it is on.
    std::fs::write(work.join("README.md"), "mine\n").unwrap();
    std::fs::write(seed.join("README.md"), "three\n").unwrap();
    git(&seed, &["commit", "--quiet", "-am", "Three"]);
    git(&seed, &["push", "--quiet", "origin", "HEAD:main"]);
    workspace
        .prepare_project("terminals/prj_1/demo", &url, "HEAD", "trm_1", stall)
        .unwrap();
    assert_eq!(
        std::fs::read_to_string(work.join("README.md")).unwrap(),
        "mine\n"
    );
    assert_eq!(git(&work, &["log", "-1", "--format=%s"]), "Two");
}

#[test]
fn a_stalled_clone_gives_the_git_lock_back() {
    // A server that accepts and never answers.
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let stuck = format!("http://{}/stuck.git", listener.local_addr().unwrap());
    let held = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let holder = std::sync::Arc::clone(&held);
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            holder.lock().unwrap().push(stream);
        }
    });
    let root = tempfile::tempdir().unwrap();
    let (url, _seed) = origin(root.path());
    let workspace = Workspace::at(root.path().join("machine"));

    let started = Instant::now();
    let stalled = workspace.prepare_project(
        "terminals/prj_1/stuck",
        &stuck,
        "HEAD",
        "trm_1",
        Duration::from_secs(1),
    );
    assert!(stalled.is_err());
    // The lock is free again: another checkout goes ahead at once.
    workspace
        .prepare_project(
            "terminals/prj_1/demo",
            &url,
            "HEAD",
            "trm_2",
            Duration::from_secs(30),
        )
        .unwrap();
    assert!(
        started.elapsed() < Duration::from_secs(20),
        "{:?}",
        started.elapsed()
    );
    held.lock().unwrap().clear();
}

#[test]
fn a_checkout_still_opens_once_its_branch_is_gone_from_the_remote() {
    let root = tempfile::tempdir().unwrap();
    let (url, seed) = origin(root.path());
    git(&seed, &["push", "--quiet", "origin", "HEAD:old"]);
    let workspace = Workspace::at(root.path().join("machine"));
    let stall = Duration::from_secs(30);
    let open = || workspace.prepare_project("terminals/prj_1/demo", &url, "old", "trm_1", stall);
    let folder = open().unwrap();
    std::fs::write(folder.join("notes.txt"), "kept\n").unwrap();

    git(&seed, &["push", "--quiet", "origin", "--delete", "old"]);
    assert_eq!(open().unwrap(), folder);
    assert!(folder.join("notes.txt").exists());
    // A first checkout on that branch has nothing to start from, and says so.
    let error = workspace
        .prepare_project("terminals/prj_1/other", &url, "old", "trm_2", stall)
        .unwrap_err()
        .to_string();
    assert!(error.contains("no branch `old`"), "{error}");
}

#[test]
fn an_empty_repo_says_to_create_a_first_commit() {
    let root = tempfile::tempdir().unwrap();
    let bare = root.path().join("empty.git");
    git(
        root.path(),
        &[
            "init",
            "--quiet",
            "--bare",
            "-b",
            "main",
            bare.to_str().unwrap(),
        ],
    );
    let url = bare.to_str().unwrap();
    let workspace = Workspace::at(root.path().join("machine"));
    let stall = Duration::from_secs(30);
    // Whatever branch the project keeps for it: nobody has pushed one yet.
    for base in ["HEAD", "main"] {
        let error = workspace
            .prepare_project("terminals/prj_1/empty", url, base, "trm_1", stall)
            .unwrap_err()
            .to_string();
        assert!(error.contains("has no commits yet"), "{base}: {error}");
    }
}
