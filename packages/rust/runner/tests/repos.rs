//! A session across repos: one worktree per repo in its folder, and every worktree operation per
//! repo, against two real origins in a temporary folder.
#![allow(clippy::unwrap_used)]

use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::{SessionStart, StartRepo};
use ainkrad_runner::Error;
use ainkrad_runner::workspace::Workspace;

fn git(dir: &Path, args: &[&str]) -> String {
    let out = Command::new("git")
        .current_dir(dir)
        .args(["-c", "user.name=Test", "-c", "user.email=test@example.com"])
        .args(["-c", "init.defaultBranch=main"])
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

/// An origin with `main` (`<name>.txt`) and `dev` (plus `dev.txt`).
fn origin(dir: &Path, name: &str) -> String {
    fs::create_dir_all(dir).unwrap();
    git(dir, &["init", "-q"]);
    fs::write(dir.join(format!("{name}.txt")), "hello\n").unwrap();
    git(dir, &["add", "."]);
    git(dir, &["commit", "-qm", "first"]);
    git(dir, &["checkout", "-qb", "dev"]);
    fs::write(dir.join("dev.txt"), "dev\n").unwrap();
    git(dir, &["add", "."]);
    git(dir, &["commit", "-qm", "dev"]);
    git(dir, &["checkout", "-q", "main"]);
    dir.to_string_lossy().into_owned()
}

fn start(id: &str, repos: Vec<StartRepo>) -> SessionStart {
    SessionStart {
        session_id: SessionId::from(id.to_owned()),
        agent: "codex".into(),
        repo_url: None,
        repos,
        focus: None,
        branch: None,
        base: "main".into(),
        prompt: "Go".into(),
        attachments: Vec::new(),
        mode: None,
        model: None,
        env: BTreeMap::new(),
        login: None,
        github: None,
        resume: None,
        branch_prefix: None,
        notes: false,
        brief: None,
    }
}

fn repo(name: &str, url: &str, base: Option<&str>) -> StartRepo {
    StartRepo {
        name: name.into(),
        url: url.into(),
        base: base.map(str::to_owned),
    }
}

/// A workspace with session `ses_1` across `api` (from `dev`) and `web` (from `main`).
struct Fixture {
    tmp: tempfile::TempDir,
    ws: Workspace,
    work: PathBuf,
}

fn fixture() -> Fixture {
    let tmp = tempfile::tempdir().unwrap();
    let api = origin(&tmp.path().join("api"), "api");
    let web = origin(&tmp.path().join("web"), "web");
    let ws = Workspace::at(tmp.path().join("state"));
    let repos = vec![repo("api", &api, Some("dev")), repo("web", &web, None)];
    let work = ws.prepare_start(&start("ses_1", repos)).unwrap();
    Fixture { tmp, ws, work }
}

fn env() -> BTreeMap<String, String> {
    [
        ("GIT_AUTHOR_NAME", "Test"),
        ("GIT_AUTHOR_EMAIL", "test@example.com"),
        ("GIT_COMMITTER_NAME", "Test"),
        ("GIT_COMMITTER_EMAIL", "test@example.com"),
    ]
    .iter()
    .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
    .collect()
}

#[test]
fn each_repo_gets_its_worktree_side_by_side_and_one_repo_keeps_the_old_layout() {
    let Fixture { tmp, ws, work } = fixture();
    assert_eq!(work, ws.worktree("ses_1"));
    assert!(!work.join(".git").exists());
    assert!(work.join("api/dev.txt").exists(), "api starts from dev");
    assert!(work.join("web/web.txt").exists() && !work.join("web/dev.txt").exists());
    // A repo the agent clones into the folder is only files, not one of the session's repos.
    fs::create_dir(work.join("scratch")).unwrap();
    git(&work.join("scratch"), &["init", "-q"]);
    let repos: Vec<String> = ws
        .branches("ses_1")
        .unwrap()
        .repos
        .into_iter()
        .map(|r| r.repo)
        .collect();
    assert_eq!(repos, ["api", "web"]);

    let url = tmp.path().join("web").to_string_lossy().into_owned();
    let one = ws
        .prepare_start(&start("ses_2", vec![repo("web", &url, None)]))
        .unwrap();
    assert!(one.join(".git").exists() && one.join("web.txt").exists());
}

#[test]
fn bad_or_unreachable_repos_leave_no_folder() {
    let Fixture { tmp, ws, .. } = fixture();
    let url = tmp.path().join("web").to_string_lossy().into_owned();
    for names in [["../x", "web"], ["web", "web"], [".git", "web"]] {
        let repos = names.iter().map(|name| repo(name, &url, None)).collect();
        let failed = ws.prepare_start(&start("ses_2", repos));
        assert!(matches!(failed, Err(Error::BadRepoName(_))), "{names:?}");
    }
    let repos = vec![
        repo("web", &url, None),
        repo("gone", "/nowhere/at/all", None),
    ];
    assert!(ws.prepare_start(&start("ses_3", repos)).is_err());
    assert!(!ws.worktree("ses_3").exists());
}

#[test]
fn diff_files_and_revert_name_the_repo() {
    let Fixture {
        tmp: _tmp,
        ws,
        work,
    } = fixture();
    fs::write(work.join("api/dev.txt"), "dev\nmore\n").unwrap();
    fs::write(work.join("web/new.txt"), "new\n").unwrap();

    let all = ws.diff("ses_1", None).unwrap();
    let seen: Vec<(Option<&str>, &str, &str)> = all
        .iter()
        .map(|f| (f.repo.as_deref(), f.path.as_str(), f.status.as_str()))
        .collect();
    assert_eq!(
        seen,
        [
            (Some("api"), "dev.txt", "modified"),
            (Some("web"), "new.txt", "added")
        ]
    );
    let web = ws.diff("ses_1", Some("web")).unwrap();
    assert_eq!(web.len(), 1);
    assert!(matches!(
        ws.diff("ses_1", Some("nope")),
        Err(Error::NoSuchRepo(_))
    ));

    let files = ws.files("ses_1").unwrap();
    assert!(files.contains(&"api/dev.txt".to_owned()) && files.contains(&"web/new.txt".to_owned()));
    assert!(!files.iter().any(|f| f.starts_with("scratch")));

    let patch = &all[0].patch;
    assert!(matches!(
        ws.revert("ses_1", None, patch),
        Err(Error::RepoRequired)
    ));
    assert!(
        ws.revert("ses_1", Some("web"), patch).is_err(),
        "api's patch doesn't fit web"
    );
    ws.revert("ses_1", Some("api"), patch).unwrap();
    assert_eq!(
        fs::read_to_string(work.join("api/dev.txt")).unwrap(),
        "dev\n"
    );
    assert!(work.join("web/new.txt").exists());
}

#[test]
fn a_checkpoint_rewinds_every_repo() {
    let Fixture {
        tmp: _tmp,
        ws,
        work,
    } = fixture();
    fs::write(work.join("web/draft.txt"), "draft\n").unwrap();
    let before = ws.checkpoint("ses_1").unwrap();
    let parts: Vec<&str> = before.split(',').collect();
    assert!(
        parts[0].starts_with("api=") && parts[1].starts_with("web="),
        "{before}"
    );

    fs::write(work.join("api/dev.txt"), "changed\n").unwrap();
    fs::remove_file(work.join("web/draft.txt")).unwrap();
    fs::write(work.join("web/later.txt"), "later\n").unwrap();
    ws.rewind("ses_1", &before).unwrap();
    assert_eq!(
        fs::read_to_string(work.join("api/dev.txt")).unwrap(),
        "dev\n"
    );
    assert!(work.join("web/draft.txt").exists() && !work.join("web/later.txt").exists());

    // One bad part changes no repo.
    fs::write(work.join("api/dev.txt"), "changed\n").unwrap();
    let head = git(&work.join("web"), &["rev-parse", "HEAD"]);
    assert!(
        ws.rewind("ses_1", &format!("{},web={head}", parts[0]))
            .is_err()
    );
    assert_eq!(
        fs::read_to_string(work.join("api/dev.txt")).unwrap(),
        "changed\n"
    );
    let single = parts[0].trim_start_matches("api=");
    assert!(matches!(
        ws.rewind("ses_1", single),
        Err(Error::RepoRequired)
    ));
}

#[test]
fn branches_and_pushes_are_per_repo_and_bases_stay_untouched() {
    let Fixture { tmp, ws, work } = fixture();
    let env = env();
    assert!(matches!(
        ws.push("ses_1", None, Some("fix/a"), "x", &env),
        Err(Error::RepoRequired)
    ));
    assert!(matches!(
        ws.name_branch("ses_1", None, "fix/a", None),
        Err(Error::RepoRequired)
    ));

    git(&work.join("api"), &["switch", "-qc", "feat/api-login"]);
    fs::write(work.join("api/login.txt"), "login\n").unwrap();
    ws.name_branch("ses_1", Some("web"), "feat/web-login", None)
        .unwrap();
    fs::write(work.join("web/login.txt"), "login\n").unwrap();
    let reply = ws.branches("ses_1").unwrap();
    assert!(reply.current.is_none() && reply.names.is_empty());
    let per_repo: Vec<(&str, Option<&str>, Vec<&str>)> = reply
        .repos
        .iter()
        .map(|r| {
            (
                r.repo.as_str(),
                r.current.as_deref(),
                r.names.iter().map(String::as_str).collect(),
            )
        })
        .collect();
    assert_eq!(
        per_repo,
        [
            ("api", Some("feat/api-login"), vec!["feat/api-login"]),
            ("web", Some("feat/web-login"), vec!["feat/web-login"])
        ]
    );

    let api = ws
        .push("ses_1", Some("api"), None, "Add the API login", &env)
        .unwrap();
    let web = ws
        .push("ses_1", Some("web"), None, "Add the web login", &env)
        .unwrap();
    assert_eq!(
        (api.branch.as_str(), web.branch.as_str()),
        ("feat/api-login", "feat/web-login")
    );
    let origin = |name: &str| tmp.path().join(name);
    assert_eq!(
        git(&origin("api"), &["show", "feat/api-login:login.txt"]),
        "login"
    );
    assert_eq!(
        git(&origin("web"), &["show", "feat/web-login:login.txt"]),
        "login"
    );
    assert!(
        ws.push("ses_1", Some("web"), Some("feat/api-login"), "x", &env)
            .is_err()
    );

    // Each repo's base, and origin's default, are never pushed or renamed.
    for (repo, base) in [("api", "dev"), ("api", "main"), ("web", "main")] {
        assert!(
            matches!(
                ws.push("ses_1", Some(repo), Some(base), "x", &env),
                Err(Error::BaseBranch(_))
            ),
            "{repo} {base}"
        );
    }
    git(&work.join("web"), &["switch", "-q", "main"]);
    assert!(matches!(
        ws.name_branch("ses_1", Some("web"), "fix/x", Some("main")),
        Err(Error::BaseBranch(_))
    ));
}
