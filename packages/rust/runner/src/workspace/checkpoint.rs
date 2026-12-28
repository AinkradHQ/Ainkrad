//! Checkpoints: a snapshot of a session's files before each turn, to rewind to.

use std::collections::BTreeMap;
use std::fs;
use std::path::Path;

use super::{Workspace, git, path_arg, run, text};
use crate::{Error, Result};

impl Workspace {
    /// Snapshots the session's files, committed or not, as a commit that changes nothing: its
    /// branch, index and files stay as they are. A private ref keeps it; it is never pushed.
    /// Across repos, one per repo: `api=<sha>,web=<sha>`.
    pub fn checkpoint(&self, session: &str) -> Result<String> {
        let mut parts = Vec::new();
        for tree in self.trees(session)? {
            let commit = self.snapshot(session, &tree.path)?;
            parts.push(match tree.name {
                Some(name) => format!("{name}={commit}"),
                None => commit,
            });
        }
        if parts.is_empty() {
            return Err(Error::NoRepo);
        }
        Ok(parts.join(","))
    }

    fn snapshot(&self, session: &str, work: &Path) -> Result<String> {
        let index = self.dir.join(format!("checkpoint-{session}.index"));
        let mut env = BTreeMap::from([
            ("GIT_INDEX_FILE".to_owned(), path_arg(&index)),
            ("GIT_AUTHOR_NAME".to_owned(), "Ainkrad".to_owned()),
            (
                "GIT_AUTHOR_EMAIL".to_owned(),
                "checkpoint@ainkrad.invalid".to_owned(),
            ),
        ]);
        env.insert("GIT_COMMITTER_NAME".into(), "Ainkrad".into());
        env.insert(
            "GIT_COMMITTER_EMAIL".into(),
            "checkpoint@ainkrad.invalid".into(),
        );
        let snapshot = (|| {
            run(work, ["read-tree", "HEAD"], &[0], &env)?;
            run(work, ["add", "-A"], &[0], &env)?;
            let tree = text(&run(work, ["write-tree"], &[0], &env)?)
                .trim()
                .to_owned();
            let commit = run(
                work,
                [
                    "commit-tree",
                    &tree,
                    "-p",
                    "HEAD",
                    "-m",
                    "Ainkrad checkpoint",
                ],
                &[0],
                &env,
            )?;
            let commit = text(&commit).trim().to_owned();
            git(
                work,
                [
                    "update-ref",
                    &format!("refs/ainkrad/checkpoints/{commit}"),
                    &commit,
                ],
            )?;
            Ok(commit)
        })();
        let _ = fs::remove_file(&index);
        snapshot
    }

    /// Puts the session's files back as `checkpoint` holds them, in each repo it names. Its
    /// commits stay; what differs shows as uncommitted changes, and files made since are removed
    /// (ignored ones stay).
    pub fn rewind(&self, session: &str, checkpoint: &str) -> Result<()> {
        // Every part is checked before any repo changes, so a bad one leaves them all as they were.
        let mut steps = Vec::new();
        for part in checkpoint.split(',') {
            let (repo, commit) = match part.split_once('=') {
                Some((repo, commit)) => (Some(repo), commit),
                None => (None, part),
            };
            let work = self.tree(session, repo)?.path;
            if commit.len() < 40 || !commit.chars().all(|c| c.is_ascii_hexdigit()) {
                return Err(Error::Git("That isn't a checkpoint.".into()));
            }
            let ours = format!("refs/ainkrad/checkpoints/{commit}");
            git(&work, ["show-ref", "--verify", "--quiet", &ours])?;
            steps.push((work, commit));
        }
        for (work, commit) in steps {
            git(&work, ["read-tree", "--reset", "-u", commit])?;
            git(&work, ["clean", "-fdq"])?;
        }
        Ok(())
    }
}
