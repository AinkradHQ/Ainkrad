//! What a session changed (E3-4, 1.1): its diff against the branch its work grew from, on a real origin repo.
#![allow(clippy::unwrap_used)]

use std::fs;

use ainkrad_runner::workspace::{FileDiff, TOO_LARGE, Workspace};

#[path = "support/repo.rs"]
mod repo;

use repo::{git, origin};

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

/// The session's changed paths, in the diff's order.
fn changed(ws: &Workspace, session: &str) -> Vec<String> {
    let files = ws.diff(session, None).unwrap();
    files.into_iter().map(|file| file.path).collect()
}

#[test]
fn work_cut_from_another_branch_is_measured_against_that_branch() {
    let tmp = tempfile::tempdir().unwrap();
    let url = origin(&tmp.path().join("origin"));
    let ws = Workspace::at(tmp.path().join("machine"));
    let work = ws.prepare("ses_1", Some(&url), None, "main").unwrap();
    // The session started on `main`; the agent cuts its branch from `dev`, as from a pull
    // request's branch.
    git(&work, &["checkout", "-qb", "fix/x", "origin/dev"]);
    fs::write(work.join("fix.txt"), "fixed\n").unwrap();
    // Before its first commit too.
    assert_eq!(changed(&ws, "ses_1"), ["fix.txt"]);
    git(&work, &["add", "."]);
    git(&work, &["commit", "-qm", "fix it"]);

    // Against `main` it would hold `dev.txt` too: all of the branch it was cut from.
    assert_eq!(changed(&ws, "ses_1"), ["fix.txt"]);
    let reply = ws.branches("ses_1").unwrap();
    assert_eq!(reply.bases.get("fix/x").map(String::as_str), Some("dev"));
}

#[test]
fn a_branch_cut_from_the_sessions_is_never_its_base() {
    let tmp = tempfile::tempdir().unwrap();
    let url = origin(&tmp.path().join("origin"));
    let ws = Workspace::at(tmp.path().join("machine"));
    let work = ws
        .prepare("ses_1", Some(&url), Some("ainkrad/fix"), "main")
        .unwrap();
    fs::write(work.join("fix.txt"), "fixed\n").unwrap();
    git(&work, &["add", "."]);
    git(&work, &["commit", "-qm", "fix it"]);
    git(&work, &["push", "-q", "origin", "ainkrad/fix"]);
    // Someone builds on the pushed branch: theirs holds all of the session's work.
    let origin = tmp.path().join("origin");
    git(&origin, &["checkout", "-qb", "follow-up", "ainkrad/fix"]);
    fs::write(origin.join("more.txt"), "more\n").unwrap();
    git(&origin, &["add", "."]);
    git(&origin, &["commit", "-qm", "build on it"]);
    git(&origin, &["checkout", "-q", "main"]);
    git(&work, &["fetch", "-q", "origin"]);

    assert_eq!(changed(&ws, "ses_1"), ["fix.txt"]);
    let reply = ws.branches("ses_1").unwrap();
    assert_eq!(
        reply.bases.get("ainkrad/fix").map(String::as_str),
        Some("main")
    );
}

#[test]
fn work_on_a_branch_that_was_there_shows_only_the_sessions_commits() {
    let tmp = tempfile::tempdir().unwrap();
    let url = origin(&tmp.path().join("origin"));
    let ws = Workspace::at(tmp.path().join("machine"));
    let work = ws.prepare("ses_1", Some(&url), None, "main").unwrap();
    // The agent takes up `dev`, a branch of the repo (a pull request's, say), and adds to it.
    git(&work, &["checkout", "-q", "dev"]);
    fs::write(work.join("fix.txt"), "fixed\n").unwrap();
    git(&work, &["add", "."]);
    git(&work, &["commit", "-qm", "fix it"]);
    assert_eq!(changed(&ws, "ses_1"), ["fix.txt"]);
    // Pushed, the repo's branch holds the session's commit: its work is still that commit.
    git(&work, &["push", "-q", "origin", "dev"]);
    assert_eq!(changed(&ws, "ses_1"), ["fix.txt"]);
}

#[test]
fn a_merge_made_in_the_session_is_its_work_and_a_merge_of_its_base_is_not() {
    let tmp = tempfile::tempdir().unwrap();
    let origin_dir = tmp.path().join("origin");
    let url = origin(&origin_dir);
    let ws = Workspace::at(tmp.path().join("machine"));
    let work = ws.prepare("ses_1", Some(&url), None, "main").unwrap();
    git(&work, &["checkout", "-qb", "chore/import"]);
    // It brings another branch's history in, as a monorepo import does, then adds its own.
    git(
        &work,
        &["merge", "-q", "--no-ff", "-m", "import dev", "origin/dev"],
    );
    fs::write(work.join("fix.txt"), "fixed\n").unwrap();
    git(&work, &["add", "."]);
    git(&work, &["commit", "-qm", "fix it"]);
    assert_eq!(changed(&ws, "ses_1"), ["dev.txt", "fix.txt"]);
    // Its base moves on and it merges that in: the base's news isn't the session's change.
    fs::write(origin_dir.join("news.txt"), "news\n").unwrap();
    git(&origin_dir, &["add", "."]);
    git(&origin_dir, &["commit", "-qm", "news"]);
    git(&work, &["fetch", "-q", "origin"]);
    git(
        &work,
        &["merge", "-q", "--no-ff", "-m", "merge main", "origin/main"],
    );
    assert_eq!(changed(&ws, "ses_1"), ["dev.txt", "fix.txt"]);
}

#[cfg(unix)]
#[test]
fn every_patch_stays_with_its_file() {
    let tmp = tempfile::tempdir().unwrap();
    let url = origin(&tmp.path().join("origin"));
    let origin = tmp.path().join("origin");
    fs::write(origin.join("link.txt"), "a plain file\n").unwrap();
    fs::write(origin.join("moved.txt"), "one\ntwo\nthree\nfour\n").unwrap();
    git(&origin, &["add", "."]);
    git(&origin, &["commit", "-qm", "more files"]);
    let ws = Workspace::at(tmp.path().join("machine"));
    let work = ws
        .prepare("ses_1", Some(&url), Some("ainkrad/mix"), "main")
        .unwrap();
    fs::write(work.join("README.md"), "changed\n").unwrap();
    git(&work, &["mv", "moved.txt", "new place.txt"]);
    fs::remove_file(work.join("link.txt")).unwrap();
    std::os::unix::fs::symlink("README.md", work.join("link.txt")).unwrap();
    fs::write(work.join("naïve.txt"), "accent\n").unwrap();
    fs::write(work.join("say \"hi\".txt"), "quoted\n").unwrap();
    git(&work, &["add", "-A"]);

    let files = ws.diff("ses_1", None).unwrap();
    let patch = |path: &str| {
        let file = files.iter().find(|file| file.path == path).unwrap();
        (file.status.as_str(), file.patch.as_str())
    };
    assert_eq!(files.len(), 5);
    assert!(patch("README.md").1.contains("+changed"));
    let (status, moved) = patch("new place.txt");
    assert_eq!(status, "renamed");
    assert!(moved.contains("rename from moved.txt"), "{moved}");
    // A file made a link is two patches in git's answer: both are this file's.
    let link = patch("link.txt").1;
    assert!(link.contains("deleted file mode") && link.contains("new file mode 120000"));
    assert!(patch("naïve.txt").1.contains("+accent"));
    // git quotes this name in the patch's header, so the file is asked for alone.
    assert!(patch("say \"hi\".txt").1.contains("+quoted"));
}
