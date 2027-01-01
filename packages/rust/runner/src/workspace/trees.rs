//! A session's repos on disk. A single-repo session's folder is its worktree (the layout every
//! session had before repos); a session across repos holds one worktree per repo, by name.

use std::collections::BTreeMap;
use std::fs;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};

use super::branches::has_branch;
use super::{Workspace, git, io, path_arg, run, text};
use crate::{Error, Result};

/// One repo's worktree in a session.
pub(super) struct Tree {
    /// Its name, in a session across repos; `None` for a single-repo session.
    pub(super) name: Option<String>,
    pub(super) path: PathBuf,
}

impl Workspace {
    /// The session's repos, by name: empty when its folder has none, [`Error::NoRepo`] before it
    /// has a folder.
    pub(super) fn trees(&self, session: &str) -> Result<Vec<Tree>> {
        let work = self.worktree(session);
        if work.join(".git").exists() {
            return Ok(vec![Tree {
                name: None,
                path: work,
            }]);
        }
        let entries = match fs::read_dir(&work) {
            Ok(entries) => entries,
            Err(error) if error.kind() == ErrorKind::NotFound => return Err(Error::NoRepo),
            Err(source) => return Err(io(&work, source)),
        };
        let mut trees = Vec::new();
        for entry in entries.flatten() {
            let name = entry.file_name().to_string_lossy().into_owned();
            let path = entry.path();
            // Only the worktrees prepare made keep a base: a repo the agent cloned there is files.
            if path.join(".git").exists()
                && config(&path, &base_key(session, Some(&name)))?.is_some()
            {
                trees.push(Tree {
                    name: Some(name),
                    path,
                });
            }
        }
        trees.sort_by(|a, b| a.name.cmp(&b.name));
        Ok(trees)
    }

    /// The worktree of `repo`. A single-repo session has one, whatever name Core knows it by; a
    /// session across repos needs the name.
    pub(super) fn tree(&self, session: &str, repo: Option<&str>) -> Result<Tree> {
        let mut trees = self.trees(session)?;
        if let [Tree { name: None, .. }] = trees.as_slice() {
            return Ok(trees.remove(0));
        }
        if trees.is_empty() {
            return Err(Error::NoRepo);
        }
        let repo = repo.ok_or(Error::RepoRequired)?;
        trees
            .into_iter()
            .find(|tree| tree.name.as_deref() == Some(repo))
            .ok_or_else(|| Error::NoSuchRepo(repo.to_owned()))
    }
}

/// The repo config key that keeps a session's base: one per repo across repos.
pub(super) fn base_key(session: &str, repo: Option<&str>) -> String {
    match repo {
        None => format!("ainkrad.{session}.base"),
        Some(repo) => format!("ainkrad.{session}.{repo}.base"),
    }
}

/// A git config value seen from the worktree `work`; `None` when it isn't set.
pub(super) fn config(work: &Path, key: &str) -> Result<Option<String>> {
    // Exit 1: not set.
    let found = text(&run(
        work,
        ["config", "--get", key],
        &[0, 1],
        &BTreeMap::new(),
    )?);
    let found = found.trim();
    Ok((!found.is_empty()).then(|| found.to_owned()))
}

/// What a new worktree has checked out.
#[derive(Clone, Copy)]
pub(super) enum Head<'a> {
    /// Nothing: the agent makes its own branches as it works.
    Detached,
    /// A new branch, cut from the base.
    New(&'a str),
    /// A branch origin already has, to go on with.
    Existing(&'a str),
}

/// Adds a worktree of the clone `repo` at `path` with `head` checked out; `start` is its base
/// on origin.
pub(super) fn add_worktree(repo: &Path, path: &Path, head: Head, start: &str) -> Result<()> {
    let path = path_arg(path);
    let path = path.as_str();
    match head {
        Head::Existing(branch) if has_branch(repo, branch)? => {
            // An earlier session left it here, maybe with commits it never pushed: they
            // stay. Core keeps two live sessions off one branch, so `--force` only takes it
            // from the folder of one that is over.
            git(
                repo,
                ["worktree", "add", "--quiet", "--force", path, branch],
            )?;
            // What origin got since then; refused when the two parted, and then it stays as it is.
            let theirs = format!("origin/{branch}");
            let merge = ["merge", "--quiet", "--ff-only", &theirs];
            run(Path::new(path), merge, &[0, 1, 128], &BTreeMap::new())?
        }
        Head::Existing(branch) => git(
            repo,
            [
                "worktree",
                "add",
                "--quiet",
                "--track",
                "-b",
                branch,
                path,
                &format!("origin/{branch}"),
            ],
        )?,
        Head::New(branch) => git(
            repo,
            [
                "worktree",
                "add",
                "--quiet",
                "--no-track",
                "-b",
                branch,
                path,
                start,
            ],
        )?,
        Head::Detached => git(
            repo,
            ["worktree", "add", "--quiet", "--detach", path, start],
        )?,
    };
    Ok(())
}

/// Fails, in words, unless work can start from `origin/<base>` (`HEAD`: the default branch). A
/// repo nobody pushed to has no branch at all, whatever name its project keeps for one: the
/// error names it (`owner/name`, from `url`), since a project has several.
pub(super) fn require_base(repo: &Path, url: &str, base: &str) -> Result<()> {
    let start = format!("origin/{base}^{{commit}}");
    let args = ["rev-parse", "--verify", "--quiet", &start];
    if run(repo, args, &[0, 1], &BTreeMap::new())?.status.success() {
        return Ok(());
    }
    let pushed = git(repo, ["for-each-ref", "--count=1", "refs/remotes/origin"])?;
    Err(Error::Git(if base == "HEAD" || pushed.stdout.is_empty() {
        let path = url.trim_end_matches('/').trim_end_matches(".git");
        let name: Vec<&str> = path.rsplit('/').take(2).collect();
        format!(
            "{} has no commits yet. Create its first commit, then try again.",
            name.into_iter().rev().collect::<Vec<_>>().join("/")
        )
    } else {
        format!("The repo has no branch `{base}`: check the project's default branch.")
    }))
}

/// Fails, in words, unless origin has the branch a session is to go on with.
pub(super) fn require_branch(repo: &Path, branch: &str) -> Result<()> {
    let tip = format!("refs/remotes/origin/{branch}");
    let args = ["show-ref", "--verify", "--quiet", &tip];
    if run(repo, args, &[0, 1], &BTreeMap::new())?.status.success() {
        return Ok(());
    }
    Err(Error::Git(format!(
        "The repo has no branch `{branch}` any more: it was merged or deleted. Start from another one."
    )))
}
