//! Worktrees (E3-4) against a real origin repo in a temporary folder.
#![allow(clippy::unwrap_used)]

use std::fs;
use std::path::Path;
use std::process::Command;

use ainkrad_runner::Error;
use ainkrad_runner::workspace::{FileDiff, TOO_LARGE, Workspace};

fn git(dir: &Path, args: &[&str]) -> String {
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

/// A single-repo session's branch checked out and its branches.
fn branches(ws: &Workspace, session: &str) -> (Option<String>, Vec<String>) {
    let reply = ws.branches(session).unwrap();
    assert!(reply.repos.is_empty());
    (reply.current, reply.names)
}

/// An origin with `main` (README) and `dev` (README + dev.txt).
fn origin(dir: &Path) -> String {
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

#[test]
fn a_session_gets_its_own_branch_and_later_ones_see_new_commits() {
    let tmp = tempfile::tempdir().unwrap();
    let url = origin(&tmp.path().join("origin"));
    let workspace = Workspace::at(tmp.path().join("machine"));

    let work = workspace
        .prepare("ses_1", Some(&url), Some("ainkrad/fix-it"), "HEAD")
        .unwrap();
    assert_eq!(
        fs::read_to_string(work.join("README.md")).unwrap(),
        "hello\n"
    );
    assert!(
        !work.join("dev.txt").exists(),
        "HEAD is the default branch, main"
    );
    assert_eq!(git(&work, &["branch", "--show-current"]), "ainkrad/fix-it");
    assert!(tmp.path().join("machine/repos").read_dir().unwrap().count() == 1);

    // A start sent twice keeps the worktree as it is.
    fs::write(work.join("notes.txt"), "mine\n").unwrap();
    assert_eq!(
        workspace
            .prepare("ses_1", Some(&url), Some("ainkrad/fix-it"), "HEAD")
            .unwrap(),
        work
    );
    assert!(work.join("notes.txt").exists());

    // The next session of the repo fetches first, and can start from another branch.
    fs::write(tmp.path().join("origin/README.md"), "hello again\n").unwrap();
    git(&tmp.path().join("origin"), &["commit", "-qam", "second"]);
    let second = workspace
        .prepare("ses_2", Some(&url), Some("ainkrad/second"), "HEAD")
        .unwrap();
    assert_eq!(
        fs::read_to_string(second.join("README.md")).unwrap(),
        "hello again\n"
    );
    let third = workspace
        .prepare("ses_3", Some(&url), Some("ainkrad/third"), "dev")
        .unwrap();
    assert!(third.join("dev.txt").exists());
    // A base the repo doesn't have says so, not "invalid reference: origin/master".
    let error = workspace
        .prepare("ses_4", Some(&url), Some("ainkrad/fourth"), "master")
        .unwrap_err()
        .to_string();
    assert!(
        error.contains("The repo has no branch `master`: check the project's default branch."),
        "{error}"
    );
    assert!(!workspace.worktree("ses_4").exists());
}

#[test]
fn without_a_repo_a_session_gets_an_empty_folder() {
    let tmp = tempfile::tempdir().unwrap();
    let work = Workspace::at(tmp.path())
        .prepare("ses_1", None, Some("ainkrad/x"), "HEAD")
        .unwrap();
    assert_eq!(fs::read_dir(&work).unwrap().count(), 0);
    assert_eq!(
        Workspace::at(tmp.path()).diff("ses_1", None).unwrap(),
        vec![]
    );
}

#[test]
fn bad_names_and_unreachable_repos_say_so() {
    let tmp = tempfile::tempdir().unwrap();
    let url = origin(&tmp.path().join("origin"));
    let workspace = Workspace::at(tmp.path().join("machine"));
    for branch in ["-x", "a..b", "a b"] {
        let error = workspace
            .prepare("ses_1", Some(&url), Some(branch), "HEAD")
            .unwrap_err()
            .to_string();
        assert!(error.contains("isn't a branch name"), "{error}");
    }
    let error = workspace
        .prepare("ses_2", Some("/nowhere/at/all"), Some("ainkrad/x"), "HEAD")
        .unwrap_err()
        .to_string();
    assert!(error.starts_with("git clone failed:"), "{error}");
    assert!(!workspace.worktree("ses_2").exists());
}

#[test]
fn the_diff_has_commits_edits_and_new_files() {
    let tmp = tempfile::tempdir().unwrap();
    let url = origin(&tmp.path().join("origin"));
    let workspace = Workspace::at(tmp.path().join("machine"));
    let work = workspace
        .prepare("ses_1", Some(&url), Some("ainkrad/fix-it"), "HEAD")
        .unwrap();
    assert_eq!(workspace.diff("ses_1", None).unwrap(), vec![]);

    fs::write(work.join("committed.txt"), "one\n").unwrap();
    git(&work, &["add", "committed.txt"]);
    git(&work, &["commit", "-qm", "add a file"]);
    fs::write(work.join("README.md"), "changed\n").unwrap();
    fs::write(work.join("new.txt"), "brand new\n").unwrap();
    // Origin moving on doesn't put its commits in the session's diff.
    fs::write(tmp.path().join("origin/other.txt"), "x\n").unwrap();
    git(&tmp.path().join("origin"), &["add", "."]);
    git(&tmp.path().join("origin"), &["commit", "-qm", "elsewhere"]);
    workspace
        .prepare("ses_2", Some(&url), Some("ainkrad/second"), "HEAD")
        .unwrap();

    let files = workspace.diff("ses_1", None).unwrap();
    let summary: Vec<(&str, &str)> = files
        .iter()
        .map(|f| (f.path.as_str(), f.status.as_str()))
        .collect();
    assert_eq!(
        summary,
        [
            ("README.md", "modified"),
            ("committed.txt", "added"),
            ("new.txt", "added")
        ]
    );
    assert!(files[0].patch.contains("-hello\n+changed"));
    assert!(files[2].patch.contains("+brand new"));
}

#[test]
fn a_huge_diff_keeps_the_list_and_drops_only_patches_that_dont_fit() {
    let tmp = tempfile::tempdir().unwrap();
    let url = origin(&tmp.path().join("origin"));
    let workspace = Workspace::at(tmp.path().join("machine"));
    let work = workspace
        .prepare("ses_1", Some(&url), Some("ainkrad/big"), "HEAD")
        .unwrap();
    let line = "x".repeat(99) + "\n";
    fs::write(work.join("a-big.txt"), line.repeat(15_000)).unwrap();
    fs::write(work.join("b-big.txt"), line.repeat(15_000)).unwrap();
    fs::write(work.join("c-small.txt"), "small\n").unwrap();
    let files = workspace.diff("ses_1", None).unwrap();
    assert_eq!(files.len(), 3);
    let shown: Vec<bool> = files
        .iter()
        .map(|f: &FileDiff| f.patch != TOO_LARGE)
        .collect();
    assert_eq!(shown, [true, false, true]);
}

#[test]
fn a_push_commits_what_is_left_and_sends_the_branch() {
    let tmp = tempfile::tempdir().unwrap();
    let url = origin(&tmp.path().join("origin"));
    let ws = Workspace::at(tmp.path().join("state"));
    let work = ws
        .prepare("ses_1", Some(&url), Some("ainkrad/fix"), "main")
        .unwrap();
    fs::write(work.join("fix.txt"), "fixed\n").unwrap();
    let who = [
        ("GIT_AUTHOR_NAME", "Test"),
        ("GIT_AUTHOR_EMAIL", "test@example.com"),
        ("GIT_COMMITTER_NAME", "Test"),
        ("GIT_COMMITTER_EMAIL", "test@example.com"),
    ];
    let env = who
        .iter()
        .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
        .collect();
    let pushed = ws.push("ses_1", None, None, "Fix it", &env).unwrap();
    assert_eq!(
        (pushed.branch.as_str(), pushed.subject.as_str()),
        ("ainkrad/fix", "Fix it")
    );
    let origin = tmp.path().join("origin");
    assert_eq!(
        git(&origin, &["log", "-1", "--format=%s", "ainkrad/fix"]),
        "Fix it"
    );
    assert_eq!(git(&origin, &["show", "ainkrad/fix:fix.txt"]), "fixed");
    // Nothing new: it pushes again without an empty commit.
    ws.push("ses_1", None, None, "Again", &env).unwrap();
    assert_eq!(
        git(&origin, &["log", "-1", "--format=%s", "ainkrad/fix"]),
        "Fix it"
    );
}

#[test]
fn a_machine_without_a_git_identity_commits_as_ainkrad() {
    let tmp = tempfile::tempdir().unwrap();
    let url = origin(&tmp.path().join("origin"));
    let ws = Workspace::at(tmp.path().join("state"));
    let work = ws
        .prepare("ses_1", Some(&url), Some("ainkrad/fix"), "main")
        .unwrap();
    fs::write(work.join("fix.txt"), "fixed\n").unwrap();
    // A machine as CI leaves it: no name or email anywhere, and git told not to guess one.
    let global = tmp.path().join("gitconfig");
    fs::write(&global, "[user]\n\tuseConfigOnly = true\n").unwrap();
    let env = [
        ("GIT_CONFIG_GLOBAL", global.to_str().unwrap()),
        ("GIT_CONFIG_NOSYSTEM", "1"),
    ]
    .iter()
    .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
    .collect();
    ws.push("ses_1", None, None, "Fix it", &env).unwrap();
    let origin = tmp.path().join("origin");
    assert_eq!(
        git(&origin, &["log", "-1", "--format=%an <%ae>", "ainkrad/fix"]),
        "Ainkrad <ainkrad@localhost>"
    );
}

#[test]
fn the_agent_makes_its_branches_and_each_one_pushes() {
    let tmp = tempfile::tempdir().unwrap();
    let url = origin(&tmp.path().join("origin"));
    let origin = tmp.path().join("origin");
    let ws = Workspace::at(tmp.path().join("state"));
    let env = [
        ("GIT_AUTHOR_NAME", "Test"),
        ("GIT_AUTHOR_EMAIL", "test@example.com"),
        ("GIT_COMMITTER_NAME", "Test"),
        ("GIT_COMMITTER_EMAIL", "test@example.com"),
    ]
    .iter()
    .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
    .collect();

    // It starts detached at the base, with no branch of its own.
    let work = ws.prepare("ses_1", Some(&url), None, "HEAD").unwrap();
    assert_eq!(branches(&ws, "ses_1"), (None, vec![]));
    assert!(matches!(
        ws.push("ses_1", None, None, "x", &env),
        Err(Error::NoBranchName)
    ));

    // Like a developer: one branch per change, each from the base.
    git(&work, &["switch", "-qc", "feat/greeting"]);
    fs::write(work.join("hello.txt"), "hi\n").unwrap();
    git(&work, &["add", "."]);
    git(&work, &["commit", "-qm", "feat: add a greeting"]);
    git(&work, &["switch", "-qc", "fix/readme", "origin/main"]);
    fs::write(work.join("README.md"), "hello, fixed\n").unwrap();
    assert_eq!(
        branches(&ws, "ses_1"),
        (
            Some("fix/readme".into()),
            vec!["feat/greeting".into(), "fix/readme".into()]
        )
    );

    // The branch checked out gets what is left committed; another one pushes as it is.
    let pushed = ws
        .push("ses_1", None, None, "Fix the readme", &env)
        .unwrap();
    assert_eq!(
        (pushed.branch.as_str(), pushed.subject.as_str()),
        ("fix/readme", "Fix the readme")
    );
    let pushed = ws
        .push("ses_1", None, Some("feat/greeting"), "unused", &env)
        .unwrap();
    assert_eq!(pushed.subject, "feat: add a greeting");
    assert_eq!(git(&origin, &["show", "feat/greeting:hello.txt"]), "hi");
    assert_eq!(
        git(&origin, &["show", "fix/readme:README.md"]),
        "hello, fixed"
    );
    assert!(matches!(
        ws.push("ses_1", None, Some("feat/nope"), "x", &env),
        Err(Error::NoSuchBranch(_))
    ));
    // The bare clone holds every branch of the repo: only the session's own push.
    assert!(matches!(
        ws.push("ses_1", None, Some("main"), "x", &env),
        Err(Error::BaseBranch(_))
    ));
    assert!(matches!(
        ws.push("ses_1", None, Some("dev"), "x", &env),
        Err(Error::NoSuchBranch(_))
    ));

    // Renamed before its pull request: the old name leaves the list.
    // Core's view of the branch checked out must match the machine's.
    assert!(matches!(
        ws.name_branch("ses_1", None, "fix/x", Some("feat/greeting")),
        Err(Error::BranchMoved)
    ));
    ws.name_branch("ses_1", None, "fix/readme-wording", Some("fix/readme"))
        .unwrap();
    assert!(matches!(
        ws.name_branch("ses_1", None, "feat/greeting", Some("fix/readme-wording")),
        Err(Error::BranchExists(_))
    ));
    assert_eq!(
        branches(&ws, "ses_1").1,
        vec!["feat/greeting".to_owned(), "fix/readme-wording".to_owned()]
    );

    // Changes made without a branch get the one named at push time.
    let other = ws.prepare("ses_2", Some(&url), None, "HEAD").unwrap();
    fs::write(other.join("notes.txt"), "notes\n").unwrap();
    let pushed = ws
        .push("ses_2", None, Some("docs/notes"), "Add notes", &env)
        .unwrap();
    assert_eq!(pushed.branch, "docs/notes");
    assert_eq!(git(&origin, &["show", "docs/notes:notes.txt"]), "notes");
    assert_eq!(
        branches(&ws, "ses_2"),
        (Some("docs/notes".into()), vec!["docs/notes".into()])
    );
}

#[test]
fn branches_left_or_renamed_stay_listed() {
    let tmp = tempfile::tempdir().unwrap();
    let url = origin(&tmp.path().join("origin"));
    let ws = Workspace::at(tmp.path().join("state"));
    let work = ws.prepare("ses_1", Some(&url), None, "HEAD").unwrap();
    git(&work, &["switch", "-qc", "feat/x"]);
    ws.name_branch("ses_1", None, "feat/renamed", Some("feat/x"))
        .unwrap();
    git(&work, &["switch", "-qc", "fix/y"]);
    assert_eq!(
        branches(&ws, "ses_1").1,
        vec!["feat/renamed".to_owned(), "fix/y".to_owned()]
    );
    // A session started on its own branch keeps it after switching away.
    let other = ws
        .prepare("ses_2", Some(&url), Some("feat/given"), "HEAD")
        .unwrap();
    git(&other, &["switch", "-qc", "fix/z"]);
    assert_eq!(
        branches(&ws, "ses_2").1,
        vec!["feat/given".to_owned(), "fix/z".to_owned()]
    );
}

#[test]
fn one_hunk_is_taken_back_and_the_rest_stays() {
    let tmp = tempfile::tempdir().unwrap();
    let url = origin(&tmp.path().join("origin"));
    let ws = Workspace::at(tmp.path().join("state"));
    let work = ws
        .prepare("ses_1", Some(&url), Some("ainkrad/fix"), "main")
        .unwrap();
    let lines: Vec<String> = (1..=30).map(|n| n.to_string()).collect();
    fs::write(work.join("n.txt"), lines.join("\n") + "\n").unwrap();
    git(&work, &["add", "."]);
    git(&work, &["commit", "-qm", "numbers"]);
    let mut changed = lines.clone();
    changed[1] = "two".into();
    changed[27] = "twenty-eight".into();
    fs::write(work.join("n.txt"), changed.join("\n") + "\n").unwrap();
    let patch = git(&work, &["diff", "-U1", "--", "n.txt"]);
    // Header plus the first hunk only.
    let second = patch.match_indices("\n@@").nth(1).unwrap().0;
    ws.revert("ses_1", None, &format!("{}\n", &patch[..second]))
        .unwrap();
    let now = fs::read_to_string(work.join("n.txt")).unwrap();
    assert!(now.contains("\n2\n") && now.contains("twenty-eight"));
    assert!(ws.revert("ses_1", None, "not a patch").is_err());

    // A new file, with the patch's last newline trimmed on the way: the file goes.
    fs::write(work.join("new.md"), "rerun ok\n").unwrap();
    let out = std::process::Command::new("git")
        .args(["diff", "--no-index", "--", "/dev/null", "new.md"])
        .current_dir(&work)
        .output()
        .unwrap();
    let added = String::from_utf8(out.stdout).unwrap();
    ws.revert("ses_1", None, added.trim_end()).unwrap();
    assert!(!work.join("new.md").exists());
}

#[test]
fn files_lists_tracked_and_new_but_not_ignored() {
    let tmp = tempfile::tempdir().unwrap();
    let url = origin(&tmp.path().join("origin"));
    let ws = Workspace::at(tmp.path().join("state"));
    let work = ws
        .prepare("ses_1", Some(&url), Some("ainkrad/f"), "main")
        .unwrap();
    fs::write(work.join(".gitignore"), "secret.env\n").unwrap();
    fs::write(work.join("secret.env"), "x").unwrap();
    fs::write(work.join("new.rs"), "x").unwrap();
    let files = ws.files("ses_1").unwrap();
    assert!(files.contains(&"README.md".to_owned()) && files.contains(&"new.rs".to_owned()));
    assert!(!files.contains(&"secret.env".to_owned()));
}

#[test]
fn a_checkpoint_puts_the_files_back_and_keeps_the_commits() {
    let tmp = tempfile::tempdir().unwrap();
    let url = origin(&tmp.path().join("origin"));
    let ws = Workspace::at(tmp.path().join("state"));
    let work = ws
        .prepare("ses_1", Some(&url), Some("ainkrad/c"), "main")
        .unwrap();
    fs::write(work.join("draft.txt"), "draft\n").unwrap();
    let before = ws.checkpoint("ses_1").unwrap();
    // The snapshot changes nothing: the file is still new, the branch where it was.
    assert_eq!(git(&work, &["status", "--porcelain"]), "?? draft.txt");
    fs::write(work.join("README.md"), "changed\n").unwrap();
    fs::remove_file(work.join("draft.txt")).unwrap();
    fs::write(work.join("later.txt"), "later\n").unwrap();
    git(&work, &["add", "."]);
    git(&work, &["commit", "-qm", "agent work"]);
    ws.rewind("ses_1", &before).unwrap();
    assert_eq!(
        fs::read_to_string(work.join("README.md")).unwrap(),
        "hello\n"
    );
    assert_eq!(
        fs::read_to_string(work.join("draft.txt")).unwrap(),
        "draft\n"
    );
    assert!(!work.join("later.txt").exists());
    assert_eq!(git(&work, &["log", "-1", "--format=%s"]), "agent work");
    // Only its own checkpoints: any other commit is refused.
    let head = git(&work, &["rev-parse", "HEAD"]);
    assert!(ws.rewind("ses_1", &head).is_err());
}

#[test]
fn an_empty_repo_says_to_push_a_first_commit() {
    let tmp = tempfile::tempdir().unwrap();
    let bare = tmp.path().join("empty.git");
    git(
        tmp.path(),
        &["init", "--quiet", "--bare", bare.to_str().unwrap()],
    );
    let workspace = Workspace::at(tmp.path().join("machine"));
    // Whatever branch the project keeps for it: nobody has pushed one yet.
    for base in ["HEAD", "main"] {
        let error = workspace
            .prepare("ses_1", bare.to_str(), Some("ainkrad/x"), base)
            .unwrap_err()
            .to_string();
        assert!(error.contains("push a first commit"), "{base}: {error}");
    }
    assert!(!workspace.worktree("ses_1").exists());
}
