//! A session's diff: what it changed since it branched, per repo.

use std::collections::BTreeMap;

use super::{DIFF_CAP, FileDiff, TOO_LARGE, Tree, Workspace, check_branch, git, run, text};
use crate::Result;

impl Workspace {
    /// What the session changed since it branched from `base`: commits, uncommitted edits and
    /// new files. Patches add up to at most [`DIFF_CAP`]; the list stays whole.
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
        let base = self.base(session, tree)?;
        check_branch(&base)?;
        let from = text(&git(
            work,
            ["merge-base", "HEAD", &format!("origin/{base}")],
        )?)
        .trim()
        .to_owned();
        let listed = git(work, ["diff", "--name-status", "-z", "-M", &from])?;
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
            let patch = text(&git(work, ["diff", "-M", &from, "--", &path])?);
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
