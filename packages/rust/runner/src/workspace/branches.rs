//! A session's own branches, per repo: which ones it made, pushing one, and naming the one
//! checked out. A session only ever touches its own: never a base, nor another session's branch
//! in the shared clone.

use std::collections::BTreeMap;
use std::path::Path;

use ainkrad_protocol::api::RepoBranches;
use ainkrad_protocol::link::BranchesReply;

use super::trees::config;
use super::{Tree, Workspace, base_key, check_branch, git, run, text};
use crate::{Error, Result};

/// What [`Workspace::push`] pushed: the branch and its last commit's subject.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pushed {
    /// The branch.
    pub branch: String,
    /// The subject of its last commit.
    pub subject: String,
    /// The subjects of the commits no remote branch had before this push, newest first.
    pub commits: Vec<String>,
    /// The repo's pull request template, if it has one.
    pub template: Option<String>,
}

/// Where GitHub looks for a repo's pull request template, first match wins.
const TEMPLATES: [&str; 4] = [
    ".github/pull_request_template.md",
    ".github/PULL_REQUEST_TEMPLATE.md",
    "pull_request_template.md",
    "docs/pull_request_template.md",
];

impl Workspace {
    /// Pushes `branch` of `repo` (the one checked out, when `None`) to `origin`. On the branch
    /// checked out, what is left uncommitted is committed first with `message`; in a detached
    /// worktree, a new `branch` is made first. Only the session's own branches push. `env` holds
    /// the GitHub credential helper.
    pub fn push(
        &self,
        session: &str,
        repo: Option<&str>,
        branch: Option<&str>,
        message: &str,
        env: &BTreeMap<String, String>,
    ) -> Result<Pushed> {
        let tree = self.tree(session, repo)?;
        let work = &tree.path;
        let (current, names) = self.tree_branches(session, &tree)?;
        let Some(branch) = branch.map(str::to_owned).or_else(|| current.clone()) else {
            return Err(Error::NoBranchName);
        };
        check_branch(&branch)?;
        let commit = if names.contains(&branch) {
            current.as_deref() == Some(branch.as_str())
        } else if has_branch(work, &branch)? {
            return Err(if self.bases(session, &tree)?.contains(&branch) {
                Error::BaseBranch(branch)
            } else {
                Error::NoSuchBranch(branch)
            });
        } else if current.is_none() {
            git(work, ["switch", "--quiet", "-c", &branch])?;
            true
        } else {
            return Err(Error::NoSuchBranch(branch));
        };
        if commit {
            git(work, ["add", "-A"])?;
            // Exit 1: something is staged.
            let staged = run(work, ["diff", "--cached", "--quiet"], &[0, 1], env)?;
            if staged.status.code() == Some(1) {
                if has_identity(work, env)? {
                    run(work, ["commit", "-q", "-m", message], &[0], env)?;
                } else {
                    // A fresh machine (or CI) has no git name or email, and git refuses to commit
                    // without one: the commit is signed as Ainkrad instead.
                    let (name, email) = FALLBACK_IDENTITY;
                    let name = format!("user.name={name}");
                    let email = format!("user.email={email}");
                    let args = ["-c", &name, "-c", &email, "commit", "-q", "-m", message];
                    run(work, args, &[0], env)?;
                }
            }
        }
        let tip = format!("refs/heads/{branch}");
        let refspec = format!("{tip}:{tip}");
        // Before the push: the commits no remote branch has yet are the ones this push sends.
        let commits = git(
            work,
            ["log", "-20", "--format=%s", &tip, "--not", "--remotes"],
        )
        .map(|out| {
            text(&out)
                .lines()
                .map(str::to_owned)
                .filter(|l| !l.is_empty())
                .collect()
        })
        .unwrap_or_default();
        run(work, ["push", "-q", "origin", &refspec], &[0], env)?;
        let subject = text(&git(work, ["log", "-1", "--format=%s", &tip])?)
            .trim()
            .to_owned();
        let template = (TEMPLATES.iter())
            .find_map(|path| std::fs::read_to_string(work.join(path)).ok())
            .map(|text| text.chars().take(8 * 1024).collect());
        Ok(Pushed {
            branch,
            subject,
            commits,
            template,
        })
    }

    /// Renames the branch checked out in `repo` to `name`, or makes `name` there when its
    /// worktree is detached. `from` is the branch Core expects checked out: another one is
    /// refused, so a branch the agent just switched to is never renamed by mistake.
    pub fn name_branch(
        &self,
        session: &str,
        repo: Option<&str>,
        name: &str,
        from: Option<&str>,
    ) -> Result<()> {
        let tree = self.tree(session, repo)?;
        let work = &tree.path;
        check_branch(name)?;
        let current = current_branch(work)?;
        if current.as_deref() != from {
            return Err(Error::BranchMoved);
        }
        if current.as_deref() == Some(name) {
            return Ok(());
        }
        if let Some(current) = &current
            && self.bases(session, &tree)?.contains(current)
        {
            return Err(Error::BaseBranch(current.clone()));
        }
        if has_branch(work, name)? {
            return Err(Error::BranchExists(name.to_owned()));
        }
        match current {
            None => git(work, ["switch", "--quiet", "-c", name])?,
            Some(_) => git(work, ["branch", "-m", name])?,
        };
        Ok(())
    }

    /// The session's branches: for a single repo, `current` and `names`; across repos, the
    /// same per repo. None before it has a repo.
    pub fn branches(&self, session: &str) -> Result<BranchesReply> {
        let Ok(trees) = self.trees(session) else {
            return Ok(BranchesReply::default());
        };
        let mut reply = BranchesReply::default();
        for tree in &trees {
            let (current, names) = self.tree_branches(session, tree)?;
            match &tree.name {
                None => (reply.current, reply.names) = (current, names),
                Some(repo) => reply.repos.push(RepoBranches {
                    repo: repo.clone(),
                    current,
                    names,
                }),
            }
        }
        Ok(reply)
    }

    /// The branch checked out in `tree` (`None` while detached) and every branch it was on that
    /// still exists, oldest first; its base branch is never one of them.
    pub(super) fn tree_branches(
        &self,
        session: &str,
        tree: &Tree,
    ) -> Result<(Option<String>, Vec<String>)> {
        let work = &tree.path;
        let current = current_branch(work)?;
        // Exit 128: no reflog yet.
        let log = text(&run(
            work,
            ["reflog", "show", "--format=%gs", "HEAD"],
            &[0, 128],
            &BTreeMap::new(),
        )?);
        // Both sides of a switch: a branch made by `worktree add -b` shows only as the one left.
        let mut visited: Vec<String> = Vec::new();
        for line in log.lines().rev() {
            if let Some(moved) = line.strip_prefix("checkout: moving from ")
                && let Some((from, to)) = moved.split_once(" to ")
            {
                visited.extend([from.to_owned(), to.to_owned()]);
            } else if let Some(renamed) = line.strip_prefix("Branch: renamed refs/heads/")
                && let Some((old, new)) = renamed.split_once(" to refs/heads/")
            {
                visited.retain(|name| name != old);
                visited.push(new.to_owned());
            }
        }
        let mut skip = self.bases(session, tree)?;
        let mut names = Vec::new();
        for name in visited.into_iter().chain(current.clone()) {
            if !skip.contains(&name) && has_branch(work, &name)? {
                skip.push(name.clone());
                names.push(name);
            }
        }
        Ok((current, names))
    }

    /// The branches that are never the session's own in `tree`: origin's default and the one it
    /// started from.
    fn bases(&self, session: &str, tree: &Tree) -> Result<Vec<String>> {
        // Exit 128: origin names no default branch.
        let default = text(&run(
            &tree.path,
            ["rev-parse", "--abbrev-ref", "origin/HEAD"],
            &[0, 128],
            &BTreeMap::new(),
        )?);
        Ok(vec![
            default.trim().trim_start_matches("origin/").to_owned(),
            self.base(session, tree)?,
        ])
    }

    /// The branch `tree` started from, as Core named it (`HEAD` = the default branch).
    pub(super) fn base(&self, session: &str, tree: &Tree) -> Result<String> {
        let work = &tree.path;
        // A worktree from before the base was kept per session has it under its branch.
        let keys = [
            base_key(session, tree.name.as_deref()),
            format!(
                "branch.{}.ainkradbase",
                current_branch(work)?.unwrap_or_default()
            ),
        ];
        for key in keys {
            if let Some(base) = config(work, &key)? {
                return Ok(base);
            }
        }
        Ok("HEAD".to_owned())
    }
}

/// The branch checked out; `None` while detached.
fn current_branch(work: &Path) -> Result<Option<String>> {
    let name = text(&git(work, ["branch", "--show-current"])?)
        .trim()
        .to_owned();
    Ok((!name.is_empty()).then_some(name))
}

/// Whether the shared clone has a branch `name`.
fn has_branch(work: &Path, name: &str) -> Result<bool> {
    let tip = format!("refs/heads/{name}");
    // Exit 1: no such branch.
    let found = run(
        work,
        ["show-ref", "--verify", "--quiet", &tip],
        &[0, 1],
        &BTreeMap::new(),
    )?;
    Ok(found.status.success())
}

/// Who commits when the machine has no git identity of its own.
const FALLBACK_IDENTITY: (&str, &str) = ("Ainkrad", "ainkrad@localhost");

/// Whether git can name the commit's author: the session's env sets one, or git's config has an email.
fn has_identity(work: &Path, env: &BTreeMap<String, String>) -> Result<bool> {
    if env.contains_key("GIT_AUTHOR_EMAIL") || std::env::var_os("GIT_AUTHOR_EMAIL").is_some() {
        return Ok(true);
    }
    // Exit 1: the key isn't set anywhere.
    let found = run(work, ["config", "--get", "user.email"], &[0, 1], env)?;
    Ok(found.status.success() && !found.stdout.trim_ascii().is_empty())
}
