//! `ainkrad machine clean` against real repos: work that is only in a workspace is never removed.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::Duration;

use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::StartRepo;
use ainkrad_runner::workspace::{Cleaned, Workspace};

fn git(dir: &Path, args: &[&str]) -> String {
    let out = Command::new("git")
        .current_dir(dir)
        .args(["-c", "user.name=Test", "-c", "user.email=test@example.com"])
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

/// A machine folder and an origin with `README.md` and an ignored `target/`.
struct Machine {
    root: tempfile::TempDir,
    workspace: Workspace,
}

impl Machine {
    fn new() -> Self {
        let root = tempfile::tempdir().unwrap();
        let workspace = Workspace::at(root.path().join("machine"));
        let machine = Self { root, workspace };
        machine.origin("origin");
        machine
    }

    fn origin(&self, name: &str) -> String {
        let bare = self.root.path().join(format!("{name}.git"));
        let seed = self.root.path().join(format!("{name}-seed"));
        for (dir, how) in [
            (&bare, vec!["init", "-q", "--bare", "-b", "main"]),
            (&seed, vec!["init", "-q", "-b", "main"]),
        ] {
            fs::create_dir_all(dir).unwrap();
            git(dir, &how);
        }
        fs::write(seed.join("README.md"), "hello\n").unwrap();
        fs::write(seed.join(".gitignore"), "target/\n").unwrap();
        git(&seed, &["add", "."]);
        git(&seed, &["commit", "-qm", "first"]);
        git(&seed, &["push", "-q", &bare.to_string_lossy(), "main"]);
        bare.to_string_lossy().into_owned()
    }

    fn origin_dir(&self) -> PathBuf {
        self.root.path().join("origin.git")
    }

    /// An ended session on the origin (its folder under `sessions/` is gone).
    fn session(&self) -> (String, PathBuf) {
        let id = SessionId::generate().to_string();
        let url = self.origin_dir().to_string_lossy().into_owned();
        let work = self
            .workspace
            .prepare(&id, Some(&url), None, "main")
            .unwrap();
        (id, work)
    }

    fn clean(&self) -> Vec<Cleaned> {
        self.workspace.clean(Duration::ZERO, false, None).unwrap()
    }

    /// Why the only ended session's workspace stays, checking that it does and nothing in it changed.
    fn kept(&self, work: &Path) -> String {
        let before = files(work);
        let cleaned = self.clean();
        assert_eq!(cleaned.len(), 1, "{cleaned:?}");
        assert_eq!(files(work), before);
        cleaned[0].kept.clone().expect("it was removed")
    }

    fn removed(&self, work: &Path) {
        let cleaned = self.clean();
        assert!(
            cleaned
                .iter()
                .any(|one| one.path == work && one.kept.is_none()),
            "{cleaned:?}"
        );
        assert!(!work.exists());
    }
}

/// Every file under `dir` with its bytes, git's own aside.
fn files(dir: &Path) -> Vec<(PathBuf, Vec<u8>)> {
    let mut found = Vec::new();
    for entry in fs::read_dir(dir).unwrap().flatten() {
        let path = entry.path();
        if entry.file_name() == ".git" {
            continue;
        }
        if path.is_dir() {
            found.extend(files(&path));
        } else {
            found.push((path.clone(), fs::read(&path).unwrap()));
        }
    }
    found.sort();
    found
}

fn commit(work: &Path, file: &str) {
    fs::write(work.join(file), format!("{file}\n")).unwrap();
    git(work, &["add", "-A"]);
    git(work, &["commit", "-qm", file]);
}

#[test]
fn a_workspace_with_nothing_of_its_own_goes_with_its_build_output() {
    let machine = Machine::new();
    let (_, work) = machine.session();
    fs::create_dir_all(work.join("target/debug")).unwrap();
    fs::write(work.join("target/debug/app"), "binary").unwrap();
    let said = machine.workspace.clean(Duration::ZERO, true, None).unwrap();
    assert_eq!(said[0].kept, None);
    assert!(
        work.join("target/debug/app").exists(),
        "a dry run removed it"
    );
    machine.removed(&work);
    assert!(machine.clean().is_empty());
}

#[test]
fn a_running_session_is_left_alone() {
    let machine = Machine::new();
    let (id, work) = machine.session();
    fs::create_dir_all(machine.root.path().join("machine/sessions").join(id)).unwrap();
    assert!(machine.clean().is_empty());
    assert!(work.exists());
}

#[test]
fn a_session_that_starts_while_the_clean_waits_is_left_alone() {
    let machine = Machine::new();
    let (id, work) = machine.session();
    // Holding the machine's lock, as a session starting does.
    let lock = fs::File::create(machine.root.path().join("machine/git.lock")).unwrap();
    lock.lock().unwrap();
    let cleaned = std::thread::scope(|scope| {
        let cleaning = scope.spawn(|| machine.clean());
        std::thread::sleep(Duration::from_millis(700));
        fs::create_dir_all(machine.root.path().join("machine/sessions").join(&id)).unwrap();
        lock.unlock().unwrap();
        cleaning.join().unwrap()
    });
    assert_eq!(cleaned.len(), 1, "{cleaned:?}");
    assert_eq!(cleaned[0].kept.as_deref(), Some("it started again"));
    assert!(work.exists());
}

#[test]
fn uncommitted_work_stays_however_it_looks() {
    type Change = fn(&Path);
    let changes: [(Change, &str); 6] = [
        (
            |w| fs::write(w.join("README.md"), "edited\n").unwrap(),
            "1 uncommitted file",
        ),
        (
            |w| fs::write(w.join("new.txt"), "new\n").unwrap(),
            "1 uncommitted file",
        ),
        (
            |w| fs::remove_file(w.join("README.md")).unwrap(),
            "1 uncommitted file",
        ),
        (
            |w| {
                fs::write(w.join("a.txt"), "a\n").unwrap();
                git(w, &["add", "a.txt"]);
            },
            "1 uncommitted file",
        ),
        (
            |w| {
                git(w, &["config", "status.showUntrackedFiles", "no"]);
                fs::create_dir(w.join("deep")).unwrap();
                fs::write(w.join("deep/x"), "x").unwrap();
                fs::write(w.join("deep/y"), "y").unwrap();
            },
            "2 uncommitted files",
        ),
        (
            |w| {
                git(w, &["update-index", "--assume-unchanged", "README.md"]);
                fs::write(w.join("README.md"), "hidden edit\n").unwrap();
            },
            "git was told not to look at some of its files",
        ),
    ];
    for (change, why) in changes {
        let machine = Machine::new();
        let (_, work) = machine.session();
        change(&work);
        assert_eq!(machine.kept(&work), why);
    }
}

#[test]
fn commits_stay_until_their_branch_is_on_the_origin() {
    let machine = Machine::new();
    let (_, work) = machine.session();
    git(&work, &["switch", "-qc", "feat/a"]);
    commit(&work, "a.txt");
    assert_eq!(machine.kept(&work), "1 commit that isn't pushed");
    git(&work, &["push", "-q", "origin", "feat/a"]);
    commit(&work, "b.txt");
    assert_eq!(machine.kept(&work), "1 commit that isn't pushed");
    git(&work, &["push", "-q", "origin", "feat/a"]);
    machine.removed(&work);
}

#[test]
fn every_branch_the_session_was_on_counts() {
    let machine = Machine::new();
    let (_, work) = machine.session();
    git(&work, &["switch", "-qc", "feat/left"]);
    commit(&work, "left.txt");
    commit(&work, "left2.txt");
    git(&work, &["switch", "-q", "--detach", "origin/main"]);
    assert_eq!(machine.kept(&work), "2 commits that aren't pushed");
}

#[test]
fn commits_on_a_detached_head_stay_even_after_a_switch_away() {
    let machine = Machine::new();
    let (_, work) = machine.session();
    commit(&work, "loose.txt");
    assert_eq!(machine.kept(&work), "1 commit that isn't pushed");
    // Now only this worktree's reflog knows the commit.
    git(&work, &["switch", "-qc", "feat/b", "origin/main"]);
    assert_eq!(machine.kept(&work), "1 commit that isn't pushed");
}

#[test]
fn a_branch_gone_from_the_origin_counts_only_if_it_was_merged() {
    let machine = Machine::new();
    let (_, work) = machine.session();
    git(&work, &["switch", "-qc", "feat/a"]);
    commit(&work, "a.txt");
    git(&work, &["push", "-q", "origin", "feat/a"]);
    git(&machine.origin_dir(), &["branch", "-D", "feat/a"]);
    assert_eq!(machine.kept(&work), "1 commit that isn't pushed");
    // Merged there, then deleted.
    git(&work, &["push", "-q", "origin", "feat/a:main"]);
    machine.removed(&work);
}

#[test]
fn a_stash_or_a_half_done_rebase_stays() {
    let machine = Machine::new();
    let (_, work) = machine.session();
    fs::write(work.join("README.md"), "stashed\n").unwrap();
    git(&work, &["stash", "-q"]);
    assert_eq!(machine.kept(&work), "its repo has stashed changes");
    git(&work, &["stash", "drop", "-q"]);
    let merging = git(&work, &["rev-parse", "--git-path", "MERGE_HEAD"]);
    fs::write(work.join(merging), git(&work, &["rev-parse", "HEAD"])).unwrap();
    assert_eq!(
        machine.kept(&work),
        "a rebase, merge or bisect is half done"
    );
}

#[test]
fn what_cant_be_checked_stays() {
    let machine = Machine::new();
    let (_, work) = machine.session();
    let moved = machine.root.path().join("away.git");
    fs::rename(machine.origin_dir(), &moved).unwrap();
    let why = machine.kept(&work);
    assert!(why.starts_with("its origin can't be reached"), "{why}");
    fs::rename(&moved, machine.origin_dir()).unwrap();
    // git itself refuses this one: nothing is forced.
    git(&work, &["worktree", "lock", "."]);
    assert!(machine.kept(&work).contains("couldn't be checked"));
    git(&work, &["worktree", "unlock", "."]);
    fs::write(work.join(".git"), "gitdir: /nowhere\n").unwrap();
    assert!(machine.kept(&work).contains("couldn't be checked"));
}

#[test]
fn a_repo_inside_an_ignored_folder_is_checked_too() {
    let machine = Machine::new();
    let (_, work) = machine.session();
    let inside = work.join("target/checkout");
    fs::create_dir_all(work.join("target")).unwrap();
    let url = machine.origin_dir().to_string_lossy().into_owned();
    git(&work, &["clone", "-q", &url, "target/checkout"]);
    git(&inside, &["switch", "-qc", "mine"]);
    commit(&inside, "mine.txt");
    assert_eq!(
        machine.kept(&work),
        "the repo in `target/checkout`: 1 commit that isn't pushed"
    );
    git(&inside, &["push", "-q", "origin", "mine"]);
    fs::write(inside.join("more.txt"), "more").unwrap();
    assert_eq!(
        machine.kept(&work),
        "the repo in `target/checkout`: 1 uncommitted file"
    );
    fs::remove_file(inside.join("more.txt")).unwrap();
    machine.removed(&work);
}

#[test]
fn across_repos_one_unsaved_repo_keeps_them_all() {
    let machine = Machine::new();
    let id = SessionId::generate();
    let repos: Vec<StartRepo> = ["api", "web"]
        .map(|name| StartRepo {
            name: name.into(),
            url: machine.origin(name),
            base: Some("main".into()),
            start: None,
        })
        .into();
    let start = serde_json::json!({
        "session_id": id, "agent": "claude", "base": "main", "prompt": "", "repos": repos,
    });
    let start = serde_json::from_value(start).unwrap();
    let work = machine.workspace.prepare_start(&start).unwrap();
    fs::write(work.join("web/new.txt"), "new").unwrap();
    assert_eq!(machine.kept(&work), "web: 1 uncommitted file");
    fs::remove_file(work.join("web/new.txt")).unwrap();
    // A note the agent left beside the repos.
    fs::write(work.join("notes.md"), "plan").unwrap();
    assert_eq!(machine.kept(&work), "`notes.md` is in none of its repos");
    fs::remove_file(work.join("notes.md")).unwrap();
    machine.removed(&work);
}

#[test]
fn a_session_without_a_repo_keeps_its_files() {
    let machine = Machine::new();
    let id = SessionId::generate().to_string();
    let work = machine.workspace.prepare(&id, None, None, "main").unwrap();
    fs::write(work.join("draft.md"), "draft").unwrap();
    assert_eq!(machine.kept(&work), "`draft.md` is in none of its repos");
    fs::remove_file(work.join("draft.md")).unwrap();
    machine.removed(&work);
}

#[test]
fn the_daily_clean_waits_until_a_workspace_is_quiet() {
    let machine = Machine::new();
    let (_, work) = machine.session();
    let week = Duration::from_secs(7 * 24 * 3600);
    assert!(
        machine
            .workspace
            .clean(week, false, None)
            .unwrap()
            .is_empty()
    );
    std::thread::sleep(Duration::from_millis(50));
    let cleaned = machine
        .workspace
        .clean(Duration::from_millis(20), false, None)
        .unwrap();
    assert_eq!(cleaned[0].kept, None);
    assert!(!work.exists());
}
