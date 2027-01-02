//! A session's diff: what it changed since it branched, per repo.

use std::collections::BTreeMap;

use super::branches::{began, current_branch, is_ancestor};
use super::{DIFF_CAP, FileDiff, TOO_LARGE, Tree, Workspace, check_branch, git, run, text};
use crate::Result;

impl Workspace {
    /// What the session changed since it left the branch its work grew from, or since its own
    /// work began when that is later: commits, uncommitted edits and new files. Patches add up
    /// to at most [`DIFF_CAP`]; the list stays whole.
    /// Across repos, every repo's files (each with its `repo`), or `repo`'s alone.
    pub fn diff(&self, session: &str, repo: Option<&str>) -> Result<Vec<FileDiff>> {
        let trees = match repo {
            Some(_) => vec![self.tree(session, repo)?],
            None => self.trees(session)?,
        };
        let mut files = Vec::new();
        for tree in &trees {
            self.tree_diff(session, tree, &mut files)?;
        }
        // Patches that fit are kept in order; one that doesn't is dropped, smaller ones after it
        // may still fit.
        let mut used = 0;
        for file in &mut files {
            if used + file.patch.len() > DIFF_CAP {
                file.patch = TOO_LARGE.into();
            } else {
                used += file.patch.len();
            }
        }
        Ok(files)
    }

    /// One repo's changes since its base, added to `files`.
    fn tree_diff(&self, session: &str, tree: &Tree, files: &mut Vec<FileDiff>) -> Result<()> {
        let work = &tree.path;
        let base = self.grown_from(session, tree, current_branch(work)?.as_deref())?;
        check_branch(&base)?;
        let forked = text(&git(
            work,
            ["merge-base", "HEAD", &format!("origin/{base}")],
        )?)
        .trim()
        .to_owned();
        // Where its own work began, when that is later than where it left the base: it took up a
        // branch that was there, and all of that branch isn't the session's change.
        let from = match began(work, "HEAD")? {
            Some(began) if is_ancestor(work, &forked, &began)? => began,
            _ => forked,
        };
        let listed = git(work, ["diff", "--name-status", "-z", "-M", &from])?;
        // Every patch in one call: a call per file outlasted Core's wait once a branch differed
        // in thousands of files, and Changes then showed nothing (2027-01-01 walk).
        let whole = text(&git(
            work,
            ["-c", "core.quotePath=false", "diff", "-M", &from],
        )?);
        let mut patches = patches(&whole).into_iter();
        let mut fields = listed
            .stdout
            .split(|byte| *byte == 0)
            .map(|field| String::from_utf8_lossy(field).into_owned());
        while let Some(code) = fields.next().filter(|code| !code.is_empty()) {
            let renamed = code.starts_with('R');
            let path = if renamed {
                fields.next();
                fields.next()
            } else {
                fields.next()
            };
            let Some(path) = path else { break };
            let status = match code.chars().next() {
                Some('A') => "added",
                Some('D') => "deleted",
                Some('R') => "renamed",
                _ => "modified",
            };
            // A change of type (a file made a link) comes as two patches: one removes, one adds.
            let parts = if code.starts_with('T') { 2 } else { 1 };
            let patch: String = patches.by_ref().take(parts).collect();
            // git quotes an unusual name in a patch's header: that file is asked for alone.
            let named =
                (patch.lines().next()).is_some_and(|head| head.ends_with(&format!(" b/{path}")));
            let patch = if named {
                patch
            } else {
                text(&git(work, ["diff", "-M", &from, "--", &path])?)
            };
            files.push(FileDiff {
                repo: tree.name.clone(),
                path,
                status: status.into(),
                patch,
            });
        }
        let untracked = git(work, ["ls-files", "--others", "--exclude-standard", "-z"])?;
        for path in untracked
            .stdout
            .split(|byte| *byte == 0)
            .filter(|path| !path.is_empty())
        {
            let path = String::from_utf8_lossy(path).into_owned();
            // `--no-index` exits 1 when the files differ, which they always do here.
            let patch = text(&run(
                work,
                ["diff", "--no-index", "--", "/dev/null", &path],
                &[0, 1],
                &BTreeMap::new(),
            )?);
            files.push(FileDiff {
                repo: tree.name.clone(),
                path,
                status: "added".into(),
                patch,
            });
        }
        Ok(())
    }
}

/// The patches of one `git diff`, a file each, in the order git lists the files.
fn patches(whole: &str) -> Vec<&str> {
    let mut starts: Vec<usize> = whole
        .match_indices("diff --git ")
        .map(|(at, _)| at)
        .filter(|at| *at == 0 || whole.as_bytes()[at - 1] == b'\n')
        .collect();
    starts.push(whole.len());
    starts
        .windows(2)
        .map(|pair| &whole[pair[0]..pair[1]])
        .collect()
}
