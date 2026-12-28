//! A session's repos on disk. A single-repo session's folder is its worktree (the layout every
//! session had before repos); a session across repos holds one worktree per repo, by name.

use std::collections::BTreeMap;
use std::fs;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};

use super::{Workspace, io, run, text};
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
