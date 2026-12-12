//! A session's own branches: which ones it made, pushing one, and naming the one checked out.
//! A session only ever touches its own: never the base, nor another session's branch in the
//! shared clone.

use std::collections::BTreeMap;
use std::path::Path;

use super::{Workspace, base_key, check_branch, git, run, text};
use crate::{Error, Result};

/// What [`Workspace::push`] pushed: the branch and its last commit's subject.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pushed {
    /// The branch.
    pub branch: String,
    /// The subject of its last commit.
    pub subject: String,
}

impl Workspace {
    /// Pushes `branch` (the one checked out, when `None`) to `origin`. On the branch checked out,
    /// what is left uncommitted is committed first with `message`; in a detached worktree, a new
    /// `branch` is made first. Only the session's own branches push. `env` holds the GitHub
    /// credential helper.
    pub fn push(
        &self,
        session: &str,
        branch: Option<&str>,
        message: &str,
        env: &BTreeMap<String, String>,
    ) -> Result<Pushed> {
        let work = self.repo_worktree(session)?;
        let (current, names) = self.branches(session)?;
        let Some(branch) = branch.map(str::to_owned).or_else(|| current.clone()) else {
            return Err(Error::NoBranchName);
        };
        check_branch(&branch)?;
        let commit = if names.contains(&branch) {
            current.as_deref() == Some(branch.as_str())
        } else if has_branch(&work, &branch)? {
            return Err(if self.bases(&work, session)?.contains(&branch) {
                Error::BaseBranch(branch)
            } else {
                Error::NoSuchBranch(branch)
            });
        } else if current.is_none() {
            git(&work, ["switch", "--quiet", "-c", &branch])?;
            true
        } else {
            return Err(Error::NoSuchBranch(branch));
        };
        if commit {
            git(&work, ["add", "-A"])?;
            // Exit 1: something is staged.
            let staged = run(&work, ["diff", "--cached", "--quiet"], &[0, 1], env)?;
            if staged.status.code() == Some(1) {
                run(&work, ["commit", "-q", "-m", message], &[0], env)?;
            }
        }
        let tip = format!("refs/heads/{branch}");
        let refspec = format!("{tip}:{tip}");
        run(&work, ["push", "-q", "origin", &refspec], &[0], env)?;
        let subject = text(&git(&work, ["log", "-1", "--format=%s", &tip])?)
            .trim()
            .to_owned();
        Ok(Pushed { branch, subject })
    }

    /// Renames the branch checked out to `name`, or makes `name` there when the worktree is
    /// detached. `from` is the branch Core expects checked out: another one is refused, so a
    /// branch the agent just switched to is never renamed by mistake.
    pub fn name_branch(&self, session: &str, name: &str, from: Option<&str>) -> Result<()> {
        let work = self.repo_worktree(session)?;
        check_branch(name)?;
        let current = current_branch(&work)?;
        if current.as_deref() != from {
            return Err(Error::BranchMoved);
        }
        if current.as_deref() == Some(name) {
            return Ok(());
        }
        if let Some(current) = &current
            && self.bases(&work, session)?.contains(current)
        {
            return Err(Error::BaseBranch(current.clone()));
        }
        if has_branch(&work, name)? {
            return Err(Error::BranchExists(name.to_owned()));
        }
        match current {
            None => git(&work, ["switch", "--quiet", "-c", name])?,
            Some(_) => git(&work, ["branch", "-m", name])?,
        };
        Ok(())
    }

    /// The branch checked out (`None` while detached) and every branch this worktree was on that
    /// still exists, oldest first; the base branch is never one of them.
    pub fn branches(&self, session: &str) -> Result<(Option<String>, Vec<String>)> {
        let Ok(work) = self.repo_worktree(session) else {
            return Ok((None, Vec::new()));
        };
        let current = current_branch(&work)?;
        // Exit 128: no reflog yet.
        let log = text(&run(
            &work,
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
        let mut skip = self.bases(&work, session)?;
        let mut names = Vec::new();
        for name in visited.into_iter().chain(current.clone()) {
            if !skip.contains(&name) && has_branch(&work, &name)? {
                skip.push(name.clone());
                names.push(name);
            }
        }
        Ok((current, names))
    }

    /// The branches that are never the session's own: origin's default and the one it started from.
    fn bases(&self, work: &Path, session: &str) -> Result<Vec<String>> {
        // Exit 128: origin names no default branch.
        let default = text(&run(
            work,
            ["rev-parse", "--abbrev-ref", "origin/HEAD"],
            &[0, 128],
            &BTreeMap::new(),
        )?);
        Ok(vec![
            default.trim().trim_start_matches("origin/").to_owned(),
            self.base(session)?,
        ])
    }

    /// The branch the session started from, as Core named it (`HEAD` = the default branch).
    pub(super) fn base(&self, session: &str) -> Result<String> {
        let work = self.worktree(session);
        // A worktree from before the base was kept per session has it under its branch.
        let keys = [
            base_key(session),
            format!(
                "branch.{}.ainkradbase",
                current_branch(&work)?.unwrap_or_default()
            ),
        ];
        for key in keys {
            // Exit 1: not set.
            let found = text(&run(
                &work,
                ["config", "--get", &key],
                &[0, 1],
                &BTreeMap::new(),
            )?);
            if !found.trim().is_empty() {
                return Ok(found.trim().to_owned());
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
