//! A project terminal's checkout: a worktree of the project's repo on its branch (not detached),
//! fetched and fast-forwarded each time a terminal opens there, so it never sits days behind.
//! Clone and fetch give up when the transfer stalls, so a dead server can't hold the git lock
//! (and with it every AI Session start on this machine) for long.

use std::collections::BTreeMap;
use std::path::PathBuf;
use std::time::Duration;

use super::{Workspace, check_branch, git, io, lock, path_arg, run};
use crate::Result;

impl Workspace {
    /// The checkout at `work/<key>` of `url`, on `base` (`HEAD`: the repo's default branch),
    /// made on first use. Each call fetches, and fast-forwards the checkout when it is clean
    /// and behind; local work is left as it is. A transfer that moves no data for `stall`
    /// fails.
    pub fn prepare_project(
        &self,
        key: &str,
        url: &str,
        base: &str,
        stall: Duration,
    ) -> Result<PathBuf> {
        check_branch(base)?;
        let work = self.worktree(key);
        let repo = self.repo(url);
        let exe = std::env::current_exe().unwrap_or_default();
        let mut online: BTreeMap<String, String> = crate::github::env(&self.dir, &exe);
        online.insert("GIT_HTTP_LOW_SPEED_LIMIT".into(), "1".into());
        online.insert(
            "GIT_HTTP_LOW_SPEED_TIME".into(),
            stall.as_secs().max(1).to_string(),
        );
        let _one_at_a_time = lock();
        if repo.exists() {
            git(&repo, ["remote", "set-url", "origin", url])?;
        } else {
            let parent = repo.parent().unwrap_or(&self.dir);
            std::fs::create_dir_all(parent).map_err(|source| io(parent, source))?;
            let target = path_arg(&repo);
            run(
                parent,
                ["clone", "--bare", "--quiet", "--", url, &target],
                &[0],
                &online,
            )?;
        }
        let refspec = "+refs/heads/*:refs/remotes/origin/*";
        run(
            &repo,
            ["fetch", "--quiet", "--prune", "origin", refspec],
            &[0],
            &online,
        )?;
        git(&repo, ["remote", "set-head", "origin", "--auto"])?;
        let branch = if base == "HEAD" {
            let head = git(
                &repo,
                ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"],
            )?;
            let head = String::from_utf8_lossy(&head.stdout).trim().to_owned();
            head.strip_prefix("origin/").unwrap_or(&head).to_owned()
        } else {
            base.to_owned()
        };
        let upstream = format!("origin/{branch}");
        if work.exists() {
            // Clean and behind: catch up. Anything else (local commits, edits) stays.
            let clean = git(&work, ["status", "--porcelain"]).is_ok_and(|o| o.stdout.is_empty());
            if clean {
                let _ = git(&work, ["merge", "--ff-only", "--quiet", &upstream]);
            }
            return Ok(work);
        }
        if let Some(parent) = work.parent() {
            std::fs::create_dir_all(parent).map_err(|source| io(parent, source))?;
        }
        let path = path_arg(&work);
        // On the branch itself, brought up to date; where another worktree has it checked out
        // already, detached at its newest commit instead.
        let on_branch = git(&repo, ["branch", "-f", &branch, &upstream])
            .and_then(|_| git(&repo, ["worktree", "add", "--quiet", &path, &branch]));
        if on_branch.is_ok() {
            // So `git pull` and `git status` in the terminal know where it came from: a bare
            // clone has no fetch refspec, and an upstream needs one.
            if git(&repo, ["config", "--get", "remote.origin.fetch"]).is_err() {
                let _ = git(&repo, ["config", "remote.origin.fetch", refspec]);
            }
            let _ = git(&repo, ["branch", "--set-upstream-to", &upstream, &branch]);
        } else {
            git(
                &repo,
                ["worktree", "add", "--quiet", "--detach", &path, &upstream],
            )?;
        }
        Ok(work)
    }
}
